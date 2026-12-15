import Cocoa
import Security

/// Checks GitHub Releases for a newer version, downloads it, verifies it is signed with the
/// same certificate as the running app, swaps the app bundle, and relaunches.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    static let repo = "misko92/mouse-control"
    static let assetName = "MouseControl.zip"

    enum State: Equatable {
        case idle, checking, upToDate, available(String), installing, failed(String)
    }

    @Published var state: State = .idle
    private var downloadURL: URL?
    private var timer: Timer?

    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    func startAutomaticChecks() {
        Task { await check(silent: true) }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            Task { @MainActor in await Updater.shared.check(silent: true) }
        }
    }

    func check(silent: Bool = false) async {
        if case .installing = state { return }
        if !silent { state = .checking }
        do {
            var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Updater.repo)/releases/latest")!)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                if !silent { state = .failed("No releases found yet.") }
                return
            }
            struct Asset: Decodable { let name: String; let browser_download_url: URL }
            struct Release: Decodable { let tag_name: String; let assets: [Asset] }
            let rel = try JSONDecoder().decode(Release.self, from: data)
            let latest = rel.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            if Updater.isNewer(latest, than: currentVersion),
               let asset = rel.assets.first(where: { $0.name == Updater.assetName }) {
                downloadURL = asset.browser_download_url
                state = .available(latest)
            } else if !silent || state == .checking {
                state = .upToDate
            }
        } catch {
            if !silent { state = .failed("Couldn't reach GitHub.") }
        }
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    func install() async {
        guard let url = downloadURL else { return }
        state = .installing
        do {
            let fm = FileManager.default
            let work = fm.temporaryDirectory.appendingPathComponent("MouseControlUpdate-\(UUID().uuidString)")
            try fm.createDirectory(at: work, withIntermediateDirectories: true)

            let (tmpZip, _) = try await URLSession.shared.download(from: url)
            let zip = work.appendingPathComponent("update.zip")
            try fm.moveItem(at: tmpZip, to: zip)

            try Updater.run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])
            let newApp = work.appendingPathComponent("MouseControl.app")
            guard fm.fileExists(atPath: newApp.path) else { throw UpdateError("Download didn't contain the app.") }
            guard Updater.signedLikeMe(newApp) else { throw UpdateError("Update isn't signed by the same developer — not installed.") }

            // Swap the bundle after we quit, then relaunch.
            let target = Bundle.main.bundleURL.path
            let pid = ProcessInfo.processInfo.processIdentifier
            let script = """
            while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
            rm -rf "\(target)" && /usr/bin/ditto "\(newApp.path)" "\(target)" && open "\(target)"
            rm -rf "\(work.path)"
            """
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", script]
            try p.run()
            NSApp.terminate(nil)
        } catch {
            state = .failed((error as? UpdateError)?.message ?? "Update failed: \(error.localizedDescription)")
        }
    }

    /// True if `app` satisfies the running app's designated requirement (same bundle ID + same certificate).
    private static func signedLikeMe(_ app: URL) -> Bool {
        var me: SecCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me = me else { return false }
        var myStatic: SecStaticCode?
        guard SecCodeCopyStaticCode(me, [], &myStatic) == errSecSuccess, let myStatic = myStatic else { return false }
        var req: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(myStatic, [], &req) == errSecSuccess, let req = req else { return false }
        var other: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &other) == errSecSuccess, let other = other else { return false }
        return SecStaticCodeCheckValidity(other, SecCSFlags(), req) == errSecSuccess
    }

    private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 { throw UpdateError("Couldn't unpack the update.") }
    }

    struct UpdateError: Error { let message: String; init(_ m: String) { message = m } }
}
