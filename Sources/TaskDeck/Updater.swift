import Foundation
import AppKit
import CryptoKit
import Security

/// What a release says about itself: the `TaskDeck.json` published beside its dmg
/// (`scripts/make-dmg.sh`).
struct ReleaseInfo: Codable, Equatable {
    var version: String
    var build: Int
    /// The data version (`SyncSchema.current`) the release saves.
    var schema: Int
    var minimumSystem: String?
    /// The dmg's file name, beside this file.
    var dmg: String
    var sha256: String
}

/// This build's version, from its Info.plist (stamped by `build.sh`).
enum AppVersion {
    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0" }
    static var build: Int { Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0 }
    /// Built from source on this Mac rather than downloaded from a release. A binary with no
    /// Info.plist (`swift run`) counts as local too.
    static var isLocal: Bool { Bundle.main.object(forInfoDictionaryKey: "TDLocalBuild") as? Bool ?? true }

    static var label: String { isLocal ? "\(current) (built on this Mac)" : "\(current) (\(build))" }

    /// Whether `version` and `build` come after `current` and `currentBuild`: numbers compared
    /// part by part (1.10 is after 1.9), the build number only when the versions are the same.
    static func isNewer(_ version: String, build: Int, than current: String, build currentBuild: Int) -> Bool {
        let (a, b) = (parts(version), parts(current))
        return a == b ? build > currentBuild : b.lexicographicallyPrecedes(a)
    }

    static func parts(_ version: String) -> [Int] {
        var out = version.split(separator: ".").map { Int($0) ?? 0 }
        while out.count < 3 { out.append(0) }
        return out
    }
}

/// Where updates come from: the latest GitHub Release of the repository.
enum UpdateFeed {
    static let repository = "gmenoiaa/taskdeck"
    static let infoName = "TaskDeck.json"

    /// A `TaskDeck.json` to read instead of GitHub's, with its dmg beside it, to try an update
    /// without publishing a release. Only from the environment, which a downloaded file cannot set.
    static var override: URL? {
        ProcessInfo.processInfo.environment["TASKDECK_UPDATE_FEED"].flatMap { value in
            value.hasPrefix("/") ? URL(fileURLWithPath: value) : URL(string: value)
        }
    }

    static func latest() async throws -> (info: ReleaseInfo, dmg: URL) {
        if let feed = override {
            let info = try decode(try await fetch(feed))
            return (info, feed.deletingLastPathComponent().appendingPathComponent(info.dmg))
        }
        struct Release: Decodable {
            struct Asset: Decodable {
                let name: String
                let browser_download_url: URL
            }
            let assets: [Asset]
        }
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw ToolFailure.failed("No release has been published yet.") }
        guard status == 200 else { throw ToolFailure.failed("GitHub answered \(status) when asked for the latest release.") }
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard let infoAsset = release.assets.first(where: { $0.name == infoName }) else {
            throw ToolFailure.failed("The latest release has no \(infoName).")
        }
        let info = try decode(try await fetch(infoAsset.browser_download_url))
        guard let dmg = release.assets.first(where: { $0.name == info.dmg }) else {
            throw ToolFailure.failed("The latest release has no \(info.dmg).")
        }
        return (info, dmg.browser_download_url)
    }

    private static func fetch(_ url: URL) async throws -> Data {
        if url.isFileURL { return try Data(contentsOf: url) }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ToolFailure.failed("Could not download \(url.lastPathComponent).") }
        return data
    }

    /// The file name is checked because it becomes part of a path.
    static func decode(_ data: Data) throws -> ReleaseInfo {
        let info = try JSONDecoder().decode(ReleaseInfo.self, from: data)
        guard info.dmg.hasSuffix(".dmg"), !info.dmg.contains("/"), !info.dmg.hasPrefix("."),
              info.sha256.count == 64, info.sha256.allSatisfy(\.isHexDigit) else {
            throw ToolFailure.failed("The release's \(infoName) is not one TaskDeck can use.")
        }
        return info
    }
}

/// Checks the app a dmg holds before it replaces this one.
enum UpdateCheck {
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The new app must be signed by the same certificate as this one: this app's own designated
    /// requirement (bundle id and certificate) must hold for it. A download from anyone else, or a
    /// changed one, fails here, even though the releases are public.
    static func signature(of app: URL) throws {
        var me: SecCode?
        var mine: SecStaticCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &mine) == errSecSuccess, let mine,
              SecCodeCopyDesignatedRequirement(mine, [], &requirement) == errSecSuccess, let requirement else {
            throw ToolFailure.failed("Could not read this app's own signature.")
        }
        var text: CFString?
        SecRequirementCopyString(requirement, [], &text)
        // An ad-hoc signature's requirement names this exact build, which no other build meets.
        guard let text, (text as String).contains("anchor apple generic") else {
            throw ToolFailure.failed("This copy of TaskDeck is not signed with a certificate, so it cannot tell a real update from another app. Install the new version from the dmg by hand.")
        }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw ToolFailure.failed("Could not read the new app's signature.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
            throw ToolFailure.failed("The downloaded app is not signed like this one, so it was not installed.")
        }
    }

    /// The app in the dmg is the release its `TaskDeck.json` describes.
    static func matches(_ app: URL, _ info: ReleaseInfo) throws {
        guard let bundle = Bundle(url: app),
              bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
              bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == info.version,
              bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String == String(info.build) else {
            throw ToolFailure.failed("The downloaded app is not the version the release describes.")
        }
    }
}

/// Where an update stands, for the settings, the menu and the menu bar.
enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate(Date)
    case downloading(ReleaseInfo)
    /// Downloaded, checked and waiting next to the installed app.
    case ready(ReleaseInfo)
    case installing
    case failed(String)
}

/// Settings of this Mac only: an always-on Mac may install by itself while a laptop asks.
enum UpdatePrefs {
    static var checkAutomatically: Bool {
        get { UserDefaults.standard.object(forKey: "updateCheck") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "updateCheck") }
    }
    static var installAutomatically: Bool {
        get { UserDefaults.standard.bool(forKey: "updateInstall") }
        set { UserDefaults.standard.set(newValue, forKey: "updateInstall") }
    }
}

extension AppStore {
    static let updateEvery: Duration = .seconds(6 * 3600)

    /// A check a minute after launch, then every six hours. Not for a build from source, which
    /// "Check for Updates…" still checks when asked.
    func startUpdateChecks() {
        updateLoop?.cancel()
        updateLoop = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(60))
            while !Task.isCancelled {
                if UpdatePrefs.checkAutomatically, !AppVersion.isLocal || UpdateFeed.override != nil {
                    await self?.checkForUpdate(userAsked: false)
                }
                try? await Task.sleep(for: Self.updateEvery)
            }
        }
    }

    /// Whether a timer runs on this Mac: installing stops it, so installing by itself waits.
    var timerRunsHere: Bool { tasks.contains { $0.entries.contains { $0.end == nil && $0.isLocal } } }

    /// Finds, downloads and checks a newer release. When asked from the menu, says how it went.
    func checkForUpdate(userAsked: Bool) async {
        switch update {
        case .checking, .downloading, .installing: return
        default: break
        }
        if case .ready(let info) = update, updateStaged != nil {
            if userAsked { askToInstall(info) }
            else if UpdatePrefs.installAutomatically, !timerRunsHere { installUpdate() }
            return
        }
        update = .checking
        do {
            let (info, dmg) = try await UpdateFeed.latest()
            // Never an older build, nor one that saves an older data version than this one.
            guard AppVersion.isNewer(info.version, build: info.build, than: AppVersion.current, build: AppVersion.build),
                  info.schema >= SyncSchema.current else {
                update = .upToDate(Date())
                if userAsked { tell("TaskDeck \(AppVersion.current) is the latest version.") }
                return
            }
            if let minimum = info.minimumSystem {
                let p = AppVersion.parts(minimum)
                guard ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: p[0], minorVersion: p[1], patchVersion: p[2])) else {
                    update = .failed("TaskDeck \(info.version) needs macOS \(minimum) or later.")
                    if userAsked { tell("TaskDeck \(info.version) needs macOS \(minimum) or later.") }
                    return
                }
            }
            update = .downloading(info)
            updateStaged = try await stage(info, from: dmg)
            update = .ready(info)
            if userAsked { askToInstall(info) }
            else if UpdatePrefs.installAutomatically, !timerRunsHere { installUpdate() }
        } catch {
            update = .failed(error.localizedDescription)
            if userAsked { tell("Could not check for updates", error.localizedDescription) }
        }
    }

    /// Downloads the dmg, checks it, and copies its app next to the installed one, on the same
    /// disk, so installing is a rename.
    private func stage(_ info: ReleaseInfo, from dmg: URL) async throws -> URL {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            throw ToolFailure.failed("Only an installed TaskDeck.app can update itself.")
        }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("TaskDeck-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let file = work.appendingPathComponent("TaskDeck.dmg")
        if dmg.isFileURL {
            try fm.copyItem(at: dmg, to: file)
        } else {
            let (downloaded, response) = try await URLSession.shared.download(from: dmg)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ToolFailure.failed("Could not download \(info.dmg).") }
            try fm.moveItem(at: downloaded, to: file)
        }
        let hash = try await Task.detached { try UpdateCheck.sha256(of: file) }.value
        guard hash == info.sha256.lowercased() else { throw ToolFailure.failed("The download is not the file the release describes, so it was not installed.") }

        let staging = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(".TaskDeck-update", isDirectory: true)
        try? fm.removeItem(at: staging)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            throw ToolFailure.failed("Could not write to \(staging.deletingLastPathComponent().path), where TaskDeck is installed.")
        }
        let app = staging.appendingPathComponent("TaskDeck.app", isDirectory: true)

        let mount = work.appendingPathComponent("mount", isDirectory: true)
        let attach = try await Shell.run("/usr/bin/hdiutil", ["attach", file.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path], timeout: 120)
        guard attach.status == 0 else { try? fm.removeItem(at: staging); throw ToolFailure.failed(Shell.message(attach, tool: "hdiutil")) }
        let copy = try? await Shell.run("/usr/bin/ditto", [mount.appendingPathComponent("TaskDeck.app").path, app.path], timeout: 120)
        // Before the work folder is removed, which must not reach into the mounted disk.
        _ = try? await Shell.run("/usr/bin/hdiutil", ["detach", mount.path, "-force"], timeout: 60)
        guard let copy, copy.status == 0 else {
            try? fm.removeItem(at: staging)
            throw ToolFailure.failed(copy.map { Shell.message($0, tool: "ditto") } ?? "Could not copy the app out of the dmg.")
        }
        do {
            try UpdateCheck.matches(app, info)
            try UpdateCheck.signature(of: app)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        return app
    }

    private func askToInstall(_ info: ReleaseInfo) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "TaskDeck \(info.version) is ready to install"
        alert.informativeText = "You have \(AppVersion.current). Installing restarts TaskDeck\(timerRunsHere ? " and stops the timers running on this Mac" : "")."
        alert.addButton(withTitle: "Install and Restart")
        alert.addButton(withTitle: "Later")
        if alert.runModal() == .alertFirstButtonReturn { installUpdate() }
    }

    private func tell(_ message: String, _ detail: String = "") {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.runModal()
    }

    /// Replaces the installed app with the checked one and relaunches. A helper outside the app
    /// waits for it to quit, so quitting stops this Mac's timers and saves as a normal Quit does.
    /// If the quit does not happen within a minute, it leaves everything as it was.
    func installUpdate() {
        guard case .ready = update, let staged = updateStaged, FileManager.default.fileExists(atPath: staged.path) else { return }
        let script = """
        i=0
        while kill -0 "$1" 2>/dev/null; do
          i=$((i+1)); [ "$i" -gt 300 ] && exit 1
          sleep 0.2
        done
        old="$2.old-$$"
        if mv "$2" "$old"; then
          if mv "$3" "$2"; then rm -rf "$old"; else mv "$old" "$2"; fi
        fi
        rm -rf "$4"
        open "$2"
        """
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Paths are arguments, never part of the script text.
        helper.arguments = ["-c", script, "taskdeck-update", String(ProcessInfo.processInfo.processIdentifier),
                            Bundle.main.bundleURL.path, staged.path, staged.deletingLastPathComponent().path]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        do {
            try helper.run()
        } catch {
            update = .failed("Could not start the installer: \(error.localizedDescription)")
            return
        }
        update = .installing
        NSApp.terminate(nil)
    }
}
