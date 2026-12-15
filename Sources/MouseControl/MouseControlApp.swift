import SwiftUI
import ApplicationServices

@main
struct MouseControlApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuView()
        } label: {
            MenuBarLabel()
        }
        .menuBarExtraStyle(.window)
    }
}

/// Menu bar icon, with the mouse battery percentage next to it when known.
struct MenuBarLabel: View {
    @ObservedObject var battery = BatteryMonitor.shared
    @ObservedObject var s = Settings.shared

    var body: some View {
        if s.showBatteryInMenuBar, let r = battery.reading {
            HStack(spacing: 3) {
                Image(systemName: (r.percent <= 15 && !r.charging) ? "battery.25" : "computermouse")
                Text(r.charging ? "\(r.percent)% ⚡︎" : "\(r.percent)%")
            }
        } else {
            Image(systemName: "computermouse")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var pollTimer: Timer?
    private var prompted = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        PointerAcceleration.shared.captureOriginal()
        PointerAcceleration.shared.apply()
        startEngineWhenAllowed()
        Task { @MainActor in Updater.shared.startAutomaticChecks() }
        Task { @MainActor in BatteryMonitor.shared.start() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        ScrollEngine.shared.stop()
        PointerAcceleration.shared.restore()
    }

    /// The event tap can only be created once the user grants Accessibility; keep retrying quietly.
    private func startEngineWhenAllowed() {
        if ScrollEngine.shared.start() { return }
        if !prompted {
            prompted = true
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
            _ = CGRequestListenEventAccess()
        }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] t in
            if ScrollEngine.shared.start() { t.invalidate(); self?.pollTimer = nil }
        }
    }
}
