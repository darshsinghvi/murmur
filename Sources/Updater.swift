import Cocoa

/// Keeps Murmur current from the project's GitHub releases.
///
/// Checks shortly after launch and every 6 hours. When a newer release has a Murmur.zip,
/// it waits until no dictation is in progress, swaps the app bundle in place and relaunches.
/// The app's designated requirement is identifier-based, so Microphone and Accessibility
/// permissions carry over to the new build.
final class Updater {
    static let repo = "darshsinghvi/murmur"
    private static let justUpdatedKey = "murmur.justUpdatedTo"

    /// True while recording or typing; the swap waits for this to turn false.
    var isBusy: () -> Bool = { false }
    /// Messages for the user, called on the main thread.
    var onStatus: ((String) -> Void)?
    var enabled = true

    private var timer: Timer?
    private var working = false

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    func start() {
        if let v = UserDefaults.standard.string(forKey: Self.justUpdatedKey) {
            UserDefaults.standard.removeObject(forKey: Self.justUpdatedKey)
            onStatus?("Murmur updated to \(v)")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.check(manual: false) }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            self?.check(manual: false)
        }
    }

    func check(manual: Bool) {
        guard manual || enabled else { return }
        Task { @MainActor in await self.run(manual: manual) }
    }

    private struct Release: Decodable {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        let tag_name: String
        let assets: [Asset]
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.trimmingCharacters(in: CharacterSet(charactersIn: "vV")).split(separator: ".").map { Int($0) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    @MainActor private func run(manual: Bool) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
            req.setValue("Murmur-updater", forHTTPHeaderField: "User-Agent")
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, _) = try await URLSession.shared.data(for: req)
            let rel = try JSONDecoder().decode(Release.self, from: data)
            let version = rel.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            guard Self.isNewer(version, than: currentVersion),
                  let asset = rel.assets.first(where: { $0.name == "Murmur.zip" }) else {
                if manual { onStatus?("Murmur \(currentVersion) is up to date") }
                return
            }
            if manual { onStatus?("Downloading Murmur \(version)…") }
            let newApp = try await Self.download(asset.browser_download_url)
            // Never swap mid-dictation.
            while isBusy() { try await Task.sleep(for: .seconds(3)) }
            try Self.install(newApp)
            UserDefaults.standard.set(version, forKey: Self.justUpdatedKey)
            Self.relaunch()
        } catch {
            NSLog("Murmur update failed: \(error)")
            if manual { onStatus?("Update failed: \(error.localizedDescription)") }
        }
    }

    private static var appURL: URL { URL(fileURLWithPath: Bundle.main.bundlePath) }

    private static func fail(_ msg: String) -> NSError {
        NSError(domain: "Murmur.Update", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
    }

    /// Downloads and unpacks the zip next to the installed app, and checks it before use.
    private static func download(_ url: URL) async throws -> URL {
        let (zip, _) = try await URLSession.shared.download(from: url)
        let dir = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                              appropriateFor: appURL, create: true)
        try await shell("/usr/bin/ditto", "-x", "-k", zip.path, dir.path)
        try? FileManager.default.removeItem(at: zip)
        let app = dir.appendingPathComponent("Murmur.app")
        guard let info = Bundle(url: app)?.infoDictionary,
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else {
            throw fail("Downloaded file is not Murmur")
        }
        try await shell("/usr/bin/codesign", "--verify", "--strict", app.path)
        _ = try? await shell("/usr/bin/xattr", "-dr", "com.apple.quarantine", app.path)
        return app
    }

    private static func install(_ newApp: URL) throws {
        guard FileManager.default.isWritableFile(atPath: appURL.deletingLastPathComponent().path) else {
            throw fail("No permission to replace \(appURL.path)")
        }
        _ = try FileManager.default.replaceItemAt(appURL, withItemAt: newApp)
    }

    private static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", appURL.path]
        try? p.run()
        NSApp.terminate(nil)
    }

    @discardableResult
    private static func shell(_ tool: String, _ args: String...) async throws -> Int32 {
        try await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            if p.terminationStatus != 0 {
                throw fail("\((tool as NSString).lastPathComponent) failed (\(p.terminationStatus))")
            }
            return p.terminationStatus
        }.value
    }
}
