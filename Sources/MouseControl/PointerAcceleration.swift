import Foundation
import IOKit
import IOKit.hidsystem

/// Controls the system mouse acceleration curve through IOHIDSystem (the same mechanism
/// the Mouse pane in System Settings uses). The original value is restored on quit.
final class PointerAcceleration {
    static let shared = PointerAcceleration()

    private let key = "HIDMouseAcceleration" as CFString   // kIOHIDMouseAccelerationType
    private var original: Double?

    private func withConnection<T>(_ body: (io_connect_t) -> T?) -> T? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connect: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect) == KERN_SUCCESS else {
            return nil
        }
        defer { IOServiceClose(connect) }
        return body(connect)
    }

    private func current() -> Double? {
        withConnection { c in
            var v: Double = 0
            return IOHIDGetAccelerationWithKey(c, key, &v) == KERN_SUCCESS ? v : nil
        }
    }

    private func set(_ value: Double) {
        _ = withConnection { c in IOHIDSetAccelerationWithKey(c, key, value) }
    }

    /// Call once at launch, before applying anything, so we know what to restore.
    func captureOriginal() {
        if original == nil { original = current() }
    }

    func apply() {
        captureOriginal()
        let s = Settings.shared
        switch s.pointerMode {
        case .system: restore()
        case .flat:   set(-1)                       // -1 disables the acceleration curve
        case .custom: set(s.pointerAcceleration)    // roughly 0 (barely) ... 3 (aggressive)
        }
    }

    func restore() {
        if let o = original { set(o) }
    }
}
