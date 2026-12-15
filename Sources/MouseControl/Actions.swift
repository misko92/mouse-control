import Cocoa

/// Performs button / gesture actions by posting keystrokes, clicks, or Dock notifications.
enum Actions {
    private typealias DockFn = @convention(c) (CFString, Int32) -> Int32

    /// Private but long-stable Dock API (also used by Mac Mouse Fix). Looked up at runtime so a
    /// missing symbol just falls back to keyboard shortcuts instead of breaking the app.
    private static let dockSend: DockFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CoreDockSendNotification") else { return nil }
        return unsafeBitCast(sym, to: DockFn.self)
    }()

    private static let source = CGEventSource(stateID: .hidSystemState)

    @discardableResult
    private static func dock(_ name: String) -> Bool {
        guard let f = dockSend else { return false }
        _ = f(name as CFString, 0)
        return true
    }

    // Virtual key codes
    private static let kLeftBracket: CGKeyCode = 33, kRightBracket: CGKeyCode = 30
    private static let kLeft: CGKeyCode = 123, kRight: CGKeyCode = 124
    private static let kDown: CGKeyCode = 125, kUp: CGKeyCode = 126
    private static let arrowFlags: CGEventFlags = [.maskControl, .maskSecondaryFn, .maskNumericPad]

    static func perform(_ action: ButtonAction, button: Int64, shortcut: Shortcut?) {
        switch action {
        case .none:
            break
        case .passThrough:
            click(button: button)
        case .middleClick:
            click(button: 2)
        case .back:
            key(kLeftBracket, .maskCommand)
        case .forward:
            key(kRightBracket, .maskCommand)
        case .missionControl:
            if !dock("com.apple.expose.awake") { key(kUp, arrowFlags) }
        case .appExpose:
            if !dock("com.apple.expose.front.awake") { key(kDown, arrowFlags) }
        case .showDesktop:
            dock("com.apple.showdesktop.awake")
        case .launchpad:
            dock("com.apple.launchpad.toggle")
        case .spaceLeft:
            key(kLeft, arrowFlags)
        case .spaceRight:
            key(kRight, arrowFlags)
        case .shortcut:
            if let s = shortcut { key(CGKeyCode(s.keyCode), CGEventFlags(rawValue: s.flags)) }
        }
    }

    static func key(_ code: CGKeyCode, _ flags: CGEventFlags) {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: syntheticMarker)
            e.post(tap: .cghidEventTap)
        }
    }

    static func click(button: Int64) {
        let loc = CGEvent(source: nil)?.location ?? .zero
        guard let b = CGMouseButton(rawValue: UInt32(button)) else { return }
        for type in [CGEventType.otherMouseDown, .otherMouseUp] {
            guard let e = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: loc, mouseButton: b) else { continue }
            e.setIntegerValueField(.mouseEventButtonNumber, value: button)
            e.setIntegerValueField(.eventSourceUserData, value: syntheticMarker)
            e.post(tap: .cghidEventTap)
        }
    }
}
