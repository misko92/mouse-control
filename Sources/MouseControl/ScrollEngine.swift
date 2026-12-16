import Cocoa
import ApplicationServices

/// Marks events we synthesize so our own tap ignores them.
let syntheticMarker: Int64 = 0x4D415547

private func tapCallback(proxy: CGEventTapProxy,
                         type: CGEventType,
                         event: CGEvent,
                         refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
    let engine = Unmanaged<ScrollEngine>.fromOpaque(refcon).takeUnretainedValue()
    return engine.handle(type: type, event: event)
}

/// One event tap for scroll wheel + extra mouse buttons.
/// - Mouse wheels: reversal, smooth eased scrolling, horizontal scrolling with Shift or a held side button.
/// - Trackpads / Magic Mouse (continuous events): optional reversal only.
/// - Side buttons (3 = back, 4 = forward): click actions, hold-and-drag gestures.
final class ScrollEngine {
    static let shared = ScrollEngine()

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var timer: DispatchSourceTimer?
    private let eventSource = CGEventSource(stateID: .hidSystemState)

    // Smooth-scroll state (main thread only)
    private var remainingY = 0.0, remainingX = 0.0
    private var carryY = 0.0, carryX = 0.0
    private var lastTick: CFTimeInterval = 0
    private var lastInput: CFTimeInterval = 0
    private var gapAverage = 0.1           // running average of time between wheel events
    private var streak = 0.0
    private var lastFlags: CGEventFlags = []
    private let pixelsPerNotch = 36.0

    // Side-button state
    private var heldButton: Int64?
    private var buttonUsed = false         // held button was used for a gesture or horizontal scroll
    private var gestureX = 0.0, gestureY = 0.0
    private let gestureThreshold = 60.0

    var isRunning: Bool { tap != nil }

    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        let types: [CGEventType] = [.scrollWheel, .otherMouseDown, .otherMouseUp, .otherMouseDragged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                        place: .headInsertEventTap,
                                        options: .defaultTap,
                                        eventsOfInterest: mask,
                                        callback: tapCallback,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            return false
        }
        tap = t
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return true
    }

    func stop() {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false) }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        tap = nil; source = nil
        stopTimer()
        remainingX = 0; remainingY = 0; carryX = 0; carryY = 0
        heldButton = nil
    }

    // MARK: - Dispatch

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return pass
        }
        if event.getIntegerValueField(.eventSourceUserData) == syntheticMarker { return pass }

        let s = Settings.shared
        guard s.enabled else { return pass }

        switch type {
        case .scrollWheel:       return handleScroll(event, s)
        case .otherMouseDown:    return handleButtonDown(event, s)
        case .otherMouseDragged: handleDrag(event, s); return pass
        case .otherMouseUp:      return handleButtonUp(event, s)
        default:                 return pass
        }
    }

    // MARK: - Side buttons

    private func action(for button: Int64, _ s: Settings) -> ButtonAction? {
        switch button {
        case 3: return s.backAction
        case 4: return s.forwardAction
        default: return nil
        }
    }

    private func handleButtonDown(_ e: CGEvent, _ s: Settings) -> Unmanaged<CGEvent>? {
        let b = e.getIntegerValueField(.mouseEventButtonNumber)
        guard let a = action(for: b, s) else { return Unmanaged.passUnretained(e) }
        // Nothing to do for this button: leave it completely alone.
        if a == .passThrough && !s.gesturesEnabled && !s.sideButtonHorizontal {
            return Unmanaged.passUnretained(e)
        }
        heldButton = b
        buttonUsed = false
        gestureX = 0; gestureY = 0
        return nil   // decide on release: click action, or nothing if it was used for a gesture/scroll
    }

    private func handleDrag(_ e: CGEvent, _ s: Settings) {
        guard let held = heldButton, !buttonUsed, s.gesturesEnabled,
              e.getIntegerValueField(.mouseEventButtonNumber) == held else { return }
        gestureX += Double(e.getIntegerValueField(.mouseEventDeltaX))
        gestureY += Double(e.getIntegerValueField(.mouseEventDeltaY))
        guard hypot(gestureX, gestureY) >= gestureThreshold else { return }

        buttonUsed = true
        let gesture: ButtonAction
        if abs(gestureX) > abs(gestureY) {
            // Default feels like a trackpad: drag left reveals the desktop on the right.
            let draggedRight = gestureX > 0
            let goRight = s.invertGestureX ? draggedRight : !draggedRight
            gesture = goRight ? .spaceRight : .spaceLeft
        } else {
            gesture = gestureY < 0 ? .missionControl : .appExpose
        }
        DispatchQueue.main.async { Actions.perform(gesture, button: held, shortcut: nil) }
    }

    private func handleButtonUp(_ e: CGEvent, _ s: Settings) -> Unmanaged<CGEvent>? {
        let b = e.getIntegerValueField(.mouseEventButtonNumber)
        guard let held = heldButton, held == b else { return Unmanaged.passUnretained(e) }
        heldButton = nil
        if !buttonUsed, let a = action(for: b, s) {
            let shortcut = (b == 3) ? s.backShortcut : s.forwardShortcut
            DispatchQueue.main.async { Actions.perform(a, button: b, shortcut: shortcut) }
        }
        return nil
    }

    // MARK: - Scrolling

    private func handleScroll(_ event: CGEvent, _ s: Settings) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        if isContinuous {
            if s.reverseTrackpad { negateDeltas(event) }
            return pass
        }

        var horizontal = false
        var flags = event.flags
        if heldButton != nil && s.sideButtonHorizontal {
            horizontal = true
            buttonUsed = true
        }
        if s.shiftHorizontal && flags.contains(.maskShift) {
            horizontal = true
            flags.remove(.maskShift)   // so apps don't convert it a second time
        }

        if s.smoothScrolling {
            var dy = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            var dx = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
            if dy == 0 && dx == 0 { return pass }
            if s.reverseMouse { dy = -dy; dx = -dx }
            if horizontal && dx == 0 { dx = dy; dy = 0 }
            lastFlags = flags
            enqueue(dy: dy, dx: dx, settings: s)
            return nil
        }

        if s.reverseMouse { negateDeltas(event) }
        if horizontal {
            moveToHorizontal(event)
            event.flags = flags
        }
        return pass
    }

    /// Writes all six scroll delta fields. Order matters: setting the line delta makes macOS
    /// recompute the fixed-point and pixel deltas, so those must be written after it.
    private func setDeltas(_ e: CGEvent, line: (Int64, Int64), fixed: (Double, Double), point: (Int64, Int64)) {
        e.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: line.0)
        e.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: line.1)
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: fixed.0)
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: fixed.1)
        e.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: point.0)
        e.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: point.1)
    }

    private func readDeltas(_ e: CGEvent) -> (line: (Int64, Int64), fixed: (Double, Double), point: (Int64, Int64)) {
        ((e.getIntegerValueField(.scrollWheelEventDeltaAxis1), e.getIntegerValueField(.scrollWheelEventDeltaAxis2)),
         (e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1), e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)),
         (e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), e.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)))
    }

    private func negateDeltas(_ e: CGEvent) {
        let d = readDeltas(e)   // read everything before writing anything
        setDeltas(e, line: (-d.line.0, -d.line.1), fixed: (-d.fixed.0, -d.fixed.1), point: (-d.point.0, -d.point.1))
    }

    private func moveToHorizontal(_ e: CGEvent) {
        let d = readDeltas(e)
        guard d.line.1 == 0 && d.fixed.1 == 0 && d.point.1 == 0 else { return }   // already horizontal
        setDeltas(e, line: (0, d.line.0), fixed: (0, d.fixed.0), point: (0, d.point.0))
    }

    // MARK: - Smooth scrolling

    private func enqueue(dy: Double, dx: Double, settings s: Settings) {
        let now = CACurrentMediaTime()
        let gap = now - lastInput
        lastInput = now
        gapAverage = gap < 0.5 ? gapAverage * 0.7 + gap * 0.3 : 0.1

        // A free-spinning MagSpeed-style wheel floods events a few ms apart.
        // Don't stack the spin boost on top of that, and tone each event down.
        let freeSpin = gapAverage < 0.014

        var mult = 1.0
        if s.scrollAcceleration && !freeSpin {
            streak = gap < 0.12 ? min(streak + 1, 8) : 0
            mult = 1.0 + streak * 0.2          // max 2.6x
        } else {
            streak = 0
        }
        var scale = pixelsPerNotch * s.scrollSpeed * mult
        if freeSpin { scale *= 0.6 }

        let addY = dy * scale, addX = dx * scale
        // Reversing direction cancels any glide still in progress.
        if remainingY * addY < 0 { remainingY = 0; carryY = 0 }
        if remainingX * addX < 0 { remainingX = 0; carryX = 0 }
        remainingY += addY
        remainingX += addX
        startTimerIfNeeded()
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        lastTick = CACurrentMediaTime()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: .milliseconds(8))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(max(now - lastTick, 0.001), 0.05)
        lastTick = now

        let tau = max(Settings.shared.smoothness, 0.02)
        let k = 1 - exp(-dt / tau)

        let stepY = remainingY * k, stepX = remainingX * k
        remainingY -= stepY; remainingX -= stepX
        carryY += stepY; carryX += stepX

        if abs(remainingY) < 0.5 { carryY += remainingY; remainingY = 0 }
        if abs(remainingX) < 0.5 { carryX += remainingX; remainingX = 0 }

        let outY = carryY.rounded(.towardZero)
        let outX = carryX.rounded(.towardZero)
        carryY -= outY; carryX -= outX

        if outY != 0 || outX != 0 { post(dy: Int32(outY), dx: Int32(outX)) }

        if remainingY == 0 && remainingX == 0 && abs(carryY) < 1 && abs(carryX) < 1 {
            carryX = 0; carryY = 0
            stopTimer()
        }
    }

    private func post(dy: Int32, dx: Int32) {
        guard let e = CGEvent(scrollWheelEvent2Source: eventSource, units: .pixel,
                              wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
        e.setIntegerValueField(.eventSourceUserData, value: syntheticMarker)
        if let loc = CGEvent(source: nil)?.location { e.location = loc }
        e.flags = lastFlags
        e.post(tap: .cghidEventTap)
    }
}
