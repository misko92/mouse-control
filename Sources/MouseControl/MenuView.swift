import SwiftUI
import ServiceManagement

struct MenuView: View {
    @ObservedObject var s = Settings.shared
    @ObservedObject var updater = Updater.shared
    @ObservedObject var battery = BatteryMonitor.shared
    @State private var launchAtLogin = (SMAppService.mainApp.status == .enabled)
    @State private var trusted = AXIsProcessTrusted()

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Toggle("Enabled", isOn: $s.enabled).toggleStyle(.switch).font(.headline)

            if !trusted {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Accessibility access needed").font(.callout).bold()
                    Text("Allow Mouse Control in System Settings → Privacy & Security → Accessibility (and Input Monitoring if prompted). It starts working as soon as you do.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Open Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                }
                .padding(8)
                .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
            }

            Divider()
            header("Scrolling")
            Toggle("Reverse mouse wheel direction", isOn: $s.reverseMouse)
            Toggle("Reverse trackpad direction", isOn: $s.reverseTrackpad)
            Toggle("Smooth scrolling", isOn: $s.smoothScrolling)
            Group {
                labeledSlider("Speed", value: $s.scrollSpeed, range: 0.3...4, format: "%.1fx")
                labeledSlider("Glide", value: $s.smoothness, range: 0.04...0.4, format: "%.2fs")
                Toggle("Faster spin travels further", isOn: $s.scrollAcceleration)
            }
            .disabled(!s.smoothScrolling)
            Toggle("Shift + scroll = horizontal", isOn: $s.shiftHorizontal)

            Divider()
            header("Side buttons")
            buttonRow("Back button", action: $s.backAction, shortcut: $s.backShortcut)
            buttonRow("Forward button", action: $s.forwardAction, shortcut: $s.forwardShortcut)
            Toggle("Hold side button + scroll = horizontal", isOn: $s.sideButtonHorizontal)
            Toggle("Hold side button + move = gestures", isOn: $s.gesturesEnabled)
            if s.gesturesEnabled {
                Text("Up: Mission Control · Down: App Exposé · Left/Right: switch desktops")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Flip left/right desktop direction", isOn: $s.invertGestureX)
                    .font(.callout)
            }

            Divider()
            header("Mouse battery")
            batterySection

            Divider()
            header("Pointer")
            Picker("Acceleration", selection: $s.pointerMode) {
                ForEach(PointerMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
            if s.pointerMode == .custom {
                labeledSlider("Strength", value: $s.pointerAcceleration, range: 0.05...3, format: "%.2f")
            }

            Divider()
            updateSection
            Toggle("Launch at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { on in
                    do {
                        if on { try SMAppService.mainApp.register() }
                        else { try SMAppService.mainApp.unregister() }
                    } catch {
                        launchAtLogin = (SMAppService.mainApp.status == .enabled)
                    }
                }
            Button("Quit Mouse Control") { NSApp.terminate(nil) }
        }
        .padding(14)
        .frame(width: 320)
        .onAppear { trusted = AXIsProcessTrusted() }
    }

    @ViewBuilder
    private var batterySection: some View {
        switch battery.status {
        case .ok(let r):
            HStack(spacing: 6) {
                Image(systemName: r.charging ? "battery.100.bolt"
                      : r.percent > 85 ? "battery.100" : r.percent > 60 ? "battery.75"
                      : r.percent > 35 ? "battery.50" : r.percent > 15 ? "battery.25" : "battery.0")
                Text("\(r.name): \(r.approximate ? "about " : "")\(r.percent)%\(r.charging ? ", charging" : "")")
            }
        case .searching:
            Text("Looking for a Logitech mouse…").foregroundStyle(.secondary)
        case .needsPermission:
            Text("Reading the battery needs Input Monitoring. Turn on MouseControl there, then quit and reopen it.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Open Input Monitoring") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
            }
        case .notFound:
            Text("No Logitech mouse found (it may be asleep).").foregroundStyle(.secondary)
        case .unsupported:
            Text("This mouse didn't report a battery level.").foregroundStyle(.secondary)
        }
        Toggle("Show battery in menu bar", isOn: $s.showBatteryInMenuBar)
    }

    @ViewBuilder
    private var updateSection: some View {
        HStack {
            Text("Version \(updater.currentVersion)").foregroundStyle(.secondary)
            Spacer()
            switch updater.state {
            case .available(let v):
                Button("Update to \(v)") { Task { await updater.install() } }
                    .buttonStyle(.borderedProminent)
            case .checking:
                ProgressView().controlSize(.small)
            case .installing:
                Text("Installing…").foregroundStyle(.secondary)
            default:
                Button("Check for Updates") { Task { await updater.check() } }
            }
        }
        switch updater.state {
        case .upToDate:
            Text("You're up to date.").font(.caption).foregroundStyle(.secondary)
        case .failed(let msg):
            Text(msg).font(.caption).foregroundStyle(.orange)
        default:
            EmptyView()
        }
    }

    private func header(_ t: String) -> some View {
        Text(t).font(.subheadline).bold()
    }

    @ViewBuilder
    private func buttonRow(_ title: String, action: Binding<ButtonAction>, shortcut: Binding<Shortcut?>) -> some View {
        Picker(title, selection: action) {
            ForEach(ButtonAction.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.menu)
        if action.wrappedValue == .shortcut {
            HStack {
                Spacer().frame(width: 16)
                ShortcutRecorder(shortcut: shortcut)
            }
        }
    }

    private func labeledSlider(_ title: String, value: Binding<Double>,
                               range: ClosedRange<Double>, format: String) -> some View {
        HStack {
            Text(title).frame(width: 60, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: format, value.wrappedValue))
                .monospacedDigit().frame(width: 48, alignment: .trailing)
        }
    }
}

/// Click, then press a key combination to record it. Esc cancels.
struct ShortcutRecorder: View {
    @Binding var shortcut: Shortcut?
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button(recording ? "Press a shortcut… (Esc to cancel)" : "Shortcut: \(shortcut?.label ?? "click to record")") {
            recording ? stop() : start()
        }
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode != 53 { shortcut = Shortcut(event: e) }   // 53 = Esc
            stop()
            return nil
        }
    }

    private func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        recording = false
    }
}

extension Shortcut {
    init(event e: NSEvent) {
        let m = e.modifierFlags
        var flags: CGEventFlags = []
        var label = ""
        if m.contains(.control) { flags.insert(.maskControl);   label += "⌃" }
        if m.contains(.option)  { flags.insert(.maskAlternate); label += "⌥" }
        if m.contains(.shift)   { flags.insert(.maskShift);     label += "⇧" }
        if m.contains(.command) { flags.insert(.maskCommand);   label += "⌘" }
        let named: [UInt16: String] = [
            36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 117: "⌦",
            123: "←", 124: "→", 125: "↓", 126: "↑",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
            98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"]
        label += named[e.keyCode] ?? (e.charactersIgnoringModifiers?.uppercased() ?? "Key \(e.keyCode)")
        self.init(keyCode: e.keyCode, flags: flags.rawValue, label: label)
    }
}
