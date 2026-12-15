import Foundation
import IOKit
import IOKit.hid

// Reads the battery level of Logitech mice over HID++ 2.0 (the protocol Logi Options+ uses).
// Works for mice connected directly over Bluetooth and through a Unifying / Bolt receiver.

private func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined(separator: " ") }

private func hidInputCallback(context: UnsafeMutableRawPointer?, result: IOReturn, sender: UnsafeMutableRawPointer?,
                              type: IOHIDReportType, reportID: UInt32,
                              report: UnsafeMutablePointer<UInt8>, length: CFIndex) {
    // Ordinary mouse-movement reports arrive here too: drop them as cheaply as possible.
    guard let context = context, length >= 4 else { return }
    if reportID != 0 && reportID != 0x10 && reportID != 0x11 { return }
    var bytes = [UInt8](UnsafeBufferPointer(start: report, count: length))
    if reportID != 0 && bytes[0] != UInt8(reportID) { bytes.insert(UInt8(reportID), at: 0) }
    guard bytes[0] == 0x10 || bytes[0] == 0x11 else { return }
    let link = Unmanaged<HIDLink>.fromOpaque(context).takeUnretainedValue()
    MainActor.assumeIsolated { link.receive(bytes) }
}

private func hidMatched(context: UnsafeMutableRawPointer?, result: IOReturn,
                        sender: UnsafeMutableRawPointer?, device: IOHIDDevice) {
    MainActor.assumeIsolated { BatteryMonitor.shared.added(device) }
}

private func hidRemoved(context: UnsafeMutableRawPointer?, result: IOReturn,
                        sender: UnsafeMutableRawPointer?, device: IOHIDDevice) {
    MainActor.assumeIsolated { BatteryMonitor.shared.removed(device) }
}

/// One HID++ capable interface (a Bluetooth mouse, or a USB receiver).
@MainActor
final class HIDLink {
    let device: IOHIDDevice
    let product: String
    let direct: Bool              // true: the mouse itself (Bluetooth). false: receiver with paired devices.
    var isOpen = false
    var batteryFeature: (dev: UInt8, index: UInt8)?
    var onBatteryEvent: (() -> Void)?

    private let bufferSize: Int
    private let buffer: UnsafeMutablePointer<UInt8>
    private var waiting: (id: Int, dev: UInt8, feat: UInt8, fn: UInt8, cont: CheckedContinuation<[UInt8]?, Never>)?
    private var counter = 0
    private static let softwareID: UInt8 = 0x0B
    private static let io = DispatchQueue(label: "com.lewis.MouseControl.hidpp")

    var indices: [UInt8] { direct ? [0xFF] : [1, 2, 3, 4, 5, 6, 0xFF] }

    init(device: IOHIDDevice, vendorPage: Int) {
        self.device = device
        product = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "Logitech device"
        direct = (vendorPage == 0xFF43)
        let maxIn = IOHIDDeviceGetProperty(device, kIOHIDMaxInputReportSizeKey as CFString) as? Int ?? 64
        bufferSize = max(64, maxIn)
        buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
    }

    /// The vendor-defined usage page of a HID++ interface, if this device has one.
    static func vendorPage(of device: IOHIDDevice) -> Int? {
        let pairs = IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Any]] ?? []
        let pages = pairs.compactMap { $0[kIOHIDDeviceUsagePageKey] as? Int }
        if pages.contains(0xFF43) { return 0xFF43 }
        if pages.contains(0xFF00) { return 0xFF00 }
        return nil
    }

    @discardableResult
    func open() -> Bool {
        if isOpen { return true }
        let r = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard r == KERN_SUCCESS else {
            BatteryMonitor.shared.log("open \(product) failed: \(String(format: "0x%08x", UInt32(bitPattern: r)))")
            return false
        }
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDDeviceRegisterInputReportCallback(device, buffer, bufferSize, hidInputCallback,
                                               Unmanaged.passUnretained(self).toOpaque())
        isOpen = true
        return true
    }

    func close() {
        if isOpen { IOHIDDeviceRegisterInputReportCallback(device, buffer, bufferSize, nil, nil) }
        isOpen = false
        if let w = waiting { finish(id: w.id, nil) }
    }

    /// Sends one HID++ 2.0 request and waits (up to 0.6 s) for the matching reply's parameters.
    func request(dev: UInt8, feature: UInt8, function: UInt8, params: [UInt8] = []) async -> [UInt8]? {
        guard isOpen, waiting == nil else { return nil }
        counter += 1
        let id = counter
        let fnByte = (function << 4) | HIDLink.softwareID
        var r = [UInt8](repeating: 0, count: 20)
        r[0] = 0x11; r[1] = dev; r[2] = feature; r[3] = fnByte
        for (i, p) in params.prefix(16).enumerated() { r[4 + i] = p }
        let report = r
        let device = self.device
        let reply: [UInt8]? = await withCheckedContinuation { cont in
            waiting = (id: id, dev: dev, feat: feature, fn: fnByte, cont: cont)
            // SetReport can block briefly on Bluetooth, so keep it off the main thread
            // (the main thread is also handling live mouse events).
            HIDLink.io.async {
                let res = report.withUnsafeBufferPointer {
                    IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0x11, $0.baseAddress!, report.count)
                }
                if res != KERN_SUCCESS {
                    Task { @MainActor in
                        BatteryMonitor.shared.log("  send failed: \(String(format: "0x%08x", UInt32(bitPattern: res)))")
                        self.finish(id: id, nil)
                    }
                }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 600_000_000)
                self.finish(id: id, nil)
            }
        }
        BatteryMonitor.shared.log("  tx \(hex(Array(report.prefix(7)))) -> \(reply.map { hex(Array($0.prefix(8))) } ?? "no reply")")
        return reply
    }

    private func finish(id: Int, _ value: [UInt8]?) {
        guard let w = waiting, w.id == id else { return }
        waiting = nil
        w.cont.resume(returning: value)
    }

    func receive(_ b: [UInt8]) {
        guard b.count >= 5 else { return }
        if let w = waiting, direct || b[1] == w.dev {
            if b[0] == 0x11 && b[2] == w.feat && b[3] == w.fn { finish(id: w.id, Array(b[4...])); return }
            if b[2] == 0xFF && b[3] == w.feat && b[4] == w.fn { finish(id: w.id, nil); return }   // HID++ 2.0 error
            if b[2] == 0x8F && b[3] == w.feat && b[4] == w.fn { finish(id: w.id, nil); return }   // HID++ 1.0 error
        }
        // Unsolicited battery broadcast (level changed, charger plugged in...)
        if let bf = batteryFeature, b[2] == bf.index, (b[3] & 0x0F) == 0, direct || b[1] == bf.dev {
            onBatteryEvent?()
        }
    }
}

@MainActor
final class BatteryMonitor: ObservableObject {
    static let shared = BatteryMonitor()

    struct Reading: Equatable {
        var name: String
        var percent: Int
        var charging: Bool
        var approximate: Bool
        var isMouse: Bool
    }
    enum Status: Equatable { case searching, ok(Reading), notFound, needsPermission, unsupported }

    @Published var status: Status = .searching
    var reading: Reading? { if case .ok(let r) = status { return r } else { return nil } }

    private var manager: IOHIDManager?
    private var links: [ObjectIdentifier: HIDLink] = [:]
    private var timer: Timer?
    private var busy = false
    private var pendingRefresh = false
    private var lastSuccess = Date.distantPast
    private var askedPermission = false
    private var logLines: [String] = []
    private let logPath = "/tmp/MouseControl-battery.log"

    func log(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"
        logLines.append("\(f.string(from: Date())) \(s)")
        if logLines.count > 300 { logLines.removeFirst(logLines.count - 300) }
        try? logLines.joined(separator: "\n").appending("\n").write(toFile: logPath, atomically: true, encoding: .utf8)
    }

    func start() {
        guard manager == nil else { return }
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(m, [kIOHIDVendorIDKey: 0x046D] as CFDictionary)
        IOHIDManagerRegisterDeviceMatchingCallback(m, hidMatched, nil)
        IOHIDManagerRegisterDeviceRemovalCallback(m, hidRemoved, nil)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let r = IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
        manager = m
        log("start: manager open \(String(format: "0x%08x", UInt32(bitPattern: r))), input monitoring granted: \(accessGranted)")

        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            Task { @MainActor in BatteryMonitor.shared.periodic() }
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if self.links.isEmpty && self.status == .searching {
                self.log("no Logitech HID++ device found")
                self.status = .notFound
            }
        }
    }

    private var accessGranted: Bool { IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted }

    private func periodic() {
        // Re-read every 5 minutes when things work; retry every 15 s when they don't.
        if case .ok = status, Date().timeIntervalSince(lastSuccess) < 300 { return }
        refresh()
    }

    func added(_ device: IOHIDDevice) {
        let key = ObjectIdentifier(device)
        let product = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "?"
        let pid = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? 0
        let transport = IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String ?? "?"
        guard links[key] == nil else { return }
        guard let page = HIDLink.vendorPage(of: device) else {
            log("skip \(product) pid \(String(format: "%04x", pid)) (\(transport)): no HID++ interface")
            return
        }
        let link = HIDLink(device: device, vendorPage: page)
        link.onBatteryEvent = { BatteryMonitor.shared.refresh() }
        links[key] = link
        let ok = link.open()
        log("found \(product) pid \(String(format: "%04x", pid)) (\(transport)) page \(String(format: "%04x", page)) open: \(ok)")
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            self.refresh()
        }
    }

    func removed(_ device: IOHIDDevice) {
        guard let link = links.removeValue(forKey: ObjectIdentifier(device)) else { return }
        link.close()
        log("removed \(link.product)")
        if links.isEmpty { status = .notFound } else { refresh() }
    }

    func refresh() {
        if busy { pendingRefresh = true; return }
        busy = true
        Task { @MainActor in
            var readings: [Reading] = []
            var anyReply = false
            var anyClosed = false
            for link in Array(self.links.values) {
                guard link.open() else { anyClosed = true; continue }
                self.log("probe \(link.product)")
                for idx in link.indices {
                    let (r, replied) = await self.probe(link, idx)
                    anyReply = anyReply || replied
                    if let r = r { readings.append(r) }
                    if link.direct { break }
                }
            }
            if let best = readings.first(where: { $0.isMouse }) ?? readings.first {
                self.log("battery: \(best.name) \(best.percent)% charging=\(best.charging) approx=\(best.approximate)")
                self.status = .ok(best)
                self.lastSuccess = Date()
            } else if anyClosed && !self.accessGranted {
                if !self.askedPermission {
                    self.askedPermission = true
                    _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
                }
                self.log("needs Input Monitoring permission")
                self.status = .needsPermission
            } else if self.links.isEmpty {
                self.status = .notFound
            } else if case .ok = self.status {
                // Mouse is probably asleep: keep showing the last known level.
            } else {
                self.status = anyReply ? .unsupported : .notFound
            }
            self.busy = false
            if self.pendingRefresh { self.pendingRefresh = false; self.refresh() }
        }
    }

    /// Returns a reading if this device index answers and exposes a battery feature.
    private func probe(_ link: HIDLink, _ idx: UInt8) async -> (Reading?, replied: Bool) {
        func featureIndex(_ id: UInt16) async -> UInt8?? {
            guard let r = await link.request(dev: idx, feature: 0x00, function: 0,
                                             params: [UInt8(id >> 8), UInt8(id & 0xFF)]),
                  let i = r.first else { return nil }             // no reply at all
            return .some(i == 0 ? nil : i)                         // replied; nil = feature not present
        }

        // 0x1004 Unified Battery (newer mice, incl. MX Anywhere 3)
        guard let unified = await featureIndex(0x1004) else { return (nil, false) }
        var percent: Int?
        var charging = false
        var approximate = false

        if let fi = unified, let s = await link.request(dev: idx, feature: fi, function: 1), s.count >= 3 {
            link.batteryFeature = (dev: idx, index: fi)
            let soc = Int(s[0])
            if soc >= 1 && soc <= 100 {
                percent = soc
            } else {
                approximate = true
                let level = s[1]
                percent = level & 8 != 0 ? 90 : level & 4 != 0 ? 50 : level & 2 != 0 ? 20 : level & 1 != 0 ? 5 : nil
            }
            charging = (1...3).contains(s[2])
        } else if let legacy = await featureIndex(0x1000), let fi = legacy,
                  let s = await link.request(dev: idx, feature: fi, function: 0), s.count >= 3 {
            // 0x1000 Battery Level Status (older mice, e.g. MX Master 3)
            link.batteryFeature = (dev: idx, index: fi)
            if s[0] >= 1 && s[0] <= 100 { percent = Int(s[0]) }
            charging = (1...4).contains(s[2])
        }
        guard let pct = percent else { return (nil, true) }

        // 0x0005 Device Name & Type
        var name = link.direct ? link.product : "Logitech mouse"
        var isMouse = link.direct
        if let nf = await featureIndex(0x0005), let fi = nf {
            if let t = await link.request(dev: idx, feature: fi, function: 2), let kind = t.first {
                isMouse = (kind == 3 || kind == 5)   // mouse or trackball
            }
            if let c = await link.request(dev: idx, feature: fi, function: 0), let count = c.first, count > 0 {
                var chars: [UInt8] = []
                while chars.count < Int(count) {
                    guard let part = await link.request(dev: idx, feature: fi, function: 1, params: [UInt8(chars.count)]),
                          !part.isEmpty else { break }
                    chars.append(contentsOf: part.prefix(Int(count) - chars.count))
                }
                if let s = String(bytes: chars.filter { $0 != 0 }, encoding: .utf8), !s.isEmpty { name = s }
            }
        }
        return (Reading(name: name, percent: pct, charging: charging, approximate: approximate, isMouse: isMouse), true)
    }
}
