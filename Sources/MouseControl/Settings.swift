import Foundation
import Combine

enum PointerMode: String, CaseIterable, Identifiable {
    case system = "System default"
    case flat = "Flat (no acceleration)"
    case custom = "Custom"
    var id: String { rawValue }
}

/// What a side button does when clicked (or what a gesture triggers).
enum ButtonAction: String, CaseIterable, Identifiable {
    case passThrough = "Default (unchanged)"
    case back = "Back"
    case forward = "Forward"
    case missionControl = "Mission Control"
    case appExpose = "App Exposé"
    case showDesktop = "Show Desktop"
    case launchpad = "Launchpad"
    case spaceLeft = "Desktop to the left"
    case spaceRight = "Desktop to the right"
    case middleClick = "Middle click"
    case shortcut = "Keyboard shortcut…"
    case none = "Do nothing"
    var id: String { rawValue }
}

struct Shortcut: Codable, Equatable {
    var keyCode: UInt16
    var flags: UInt64      // CGEventFlags raw value
    var label: String
}

/// All user-facing settings, persisted in UserDefaults.
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    // Scrolling
    @Published var enabled: Bool            { didSet { d.set(enabled, forKey: "enabled") } }
    @Published var reverseMouse: Bool       { didSet { d.set(reverseMouse, forKey: "reverseMouse") } }
    @Published var reverseTrackpad: Bool    { didSet { d.set(reverseTrackpad, forKey: "reverseTrackpad") } }
    @Published var smoothScrolling: Bool    { didSet { d.set(smoothScrolling, forKey: "smoothScrolling") } }
    @Published var scrollSpeed: Double      { didSet { d.set(scrollSpeed, forKey: "scrollSpeed") } }
    @Published var smoothness: Double       { didSet { d.set(smoothness, forKey: "smoothness") } }
    @Published var scrollAcceleration: Bool { didSet { d.set(scrollAcceleration, forKey: "scrollAcceleration") } }
    @Published var shiftHorizontal: Bool    { didSet { d.set(shiftHorizontal, forKey: "shiftHorizontal") } }

    // Buttons
    @Published var backAction: ButtonAction    { didSet { d.set(backAction.rawValue, forKey: "backAction") } }
    @Published var forwardAction: ButtonAction { didSet { d.set(forwardAction.rawValue, forKey: "forwardAction") } }
    @Published var backShortcut: Shortcut?     { didSet { Settings.save(backShortcut, "backShortcut", d) } }
    @Published var forwardShortcut: Shortcut?  { didSet { Settings.save(forwardShortcut, "forwardShortcut", d) } }
    @Published var gesturesEnabled: Bool       { didSet { d.set(gesturesEnabled, forKey: "gesturesEnabled") } }
    @Published var invertGestureX: Bool        { didSet { d.set(invertGestureX, forKey: "invertGestureX") } }
    @Published var sideButtonHorizontal: Bool  { didSet { d.set(sideButtonHorizontal, forKey: "sideButtonHorizontal") } }

    // Battery
    @Published var showBatteryInMenuBar: Bool  { didSet { d.set(showBatteryInMenuBar, forKey: "showBatteryInMenuBar") } }

    // Pointer
    @Published var pointerMode: PointerMode {
        didSet { d.set(pointerMode.rawValue, forKey: "pointerMode"); PointerAcceleration.shared.apply() }
    }
    @Published var pointerAcceleration: Double {
        didSet { d.set(pointerAcceleration, forKey: "pointerAcceleration"); PointerAcceleration.shared.apply() }
    }

    private static func save(_ s: Shortcut?, _ key: String, _ d: UserDefaults) {
        if let s = s, let data = try? JSONEncoder().encode(s) { d.set(data, forKey: key) }
        else { d.removeObject(forKey: key) }
    }
    private static func load(_ key: String, _ d: UserDefaults) -> Shortcut? {
        guard let data = d.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Shortcut.self, from: data)
    }

    private init() {
        // One-time copy of settings saved under the old "Mouse Augment" name.
        if !d.bool(forKey: "migratedFromMouseAugment"),
           let old = UserDefaults(suiteName: "com.lewis.MouseAugment") {
            for k in ["enabled", "reverseMouse", "reverseTrackpad", "smoothScrolling", "scrollSpeed",
                      "smoothness", "scrollAcceleration", "pointerMode", "pointerAcceleration"] {
                if let v = old.object(forKey: k) { d.set(v, forKey: k) }
            }
            d.set(true, forKey: "migratedFromMouseAugment")
        }
        d.register(defaults: [
            "enabled": true,
            "reverseMouse": true,
            "reverseTrackpad": false,
            "smoothScrolling": true,
            "scrollSpeed": 1.0,
            "smoothness": 0.12,
            "scrollAcceleration": true,
            "shiftHorizontal": true,
            "backAction": ButtonAction.back.rawValue,
            "forwardAction": ButtonAction.forward.rawValue,
            "gesturesEnabled": true,
            "invertGestureX": false,
            "sideButtonHorizontal": true,
            "showBatteryInMenuBar": true,
            "pointerMode": PointerMode.system.rawValue,
            "pointerAcceleration": 0.5,
        ])
        enabled = d.bool(forKey: "enabled")
        reverseMouse = d.bool(forKey: "reverseMouse")
        reverseTrackpad = d.bool(forKey: "reverseTrackpad")
        smoothScrolling = d.bool(forKey: "smoothScrolling")
        scrollSpeed = d.double(forKey: "scrollSpeed")
        smoothness = d.double(forKey: "smoothness")
        scrollAcceleration = d.bool(forKey: "scrollAcceleration")
        shiftHorizontal = d.bool(forKey: "shiftHorizontal")
        backAction = ButtonAction(rawValue: d.string(forKey: "backAction") ?? "") ?? .back
        forwardAction = ButtonAction(rawValue: d.string(forKey: "forwardAction") ?? "") ?? .forward
        backShortcut = Settings.load("backShortcut", d)
        forwardShortcut = Settings.load("forwardShortcut", d)
        gesturesEnabled = d.bool(forKey: "gesturesEnabled")
        invertGestureX = d.bool(forKey: "invertGestureX")
        sideButtonHorizontal = d.bool(forKey: "sideButtonHorizontal")
        showBatteryInMenuBar = d.bool(forKey: "showBatteryInMenuBar")
        pointerMode = PointerMode(rawValue: d.string(forKey: "pointerMode") ?? "") ?? .system
        pointerAcceleration = d.double(forKey: "pointerAcceleration")
    }
}
