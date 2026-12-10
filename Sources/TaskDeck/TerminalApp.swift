import AppKit
import UniformTypeIdentifiers

/// The terminal app this Mac opens sessions in. A session is shown by a `.command` script, which
/// macOS hands to its default app for such files unless one is chosen here.
///
/// A setting of this Mac only (`UserDefaults`): another Mac has other terminals installed.
enum TerminalApp {
    /// The chosen terminal's bundle id; empty for the macOS default.
    static let key = "terminalApp"

    struct Choice: Identifiable, Hashable {
        /// The bundle id.
        let id: String
        let name: String
    }

    /// Terminals by bundle id. Editors and browsers also say they open shell scripts, so what
    /// macOS lists cannot be offered as it is.
    static let known = [
        Choice(id: "com.apple.Terminal", name: "Terminal"),
        Choice(id: "com.googlecode.iterm2", name: "iTerm"),
        Choice(id: "com.mitchellh.ghostty", name: "Ghostty"),
        Choice(id: "dev.warp.Warp-Stable", name: "Warp"),
        Choice(id: "net.kovidgoyal.kitty", name: "kitty"),
        Choice(id: "com.github.wez.wezterm", name: "WezTerm"),
        Choice(id: "org.alacritty", name: "Alacritty"),
        Choice(id: "co.zeit.hyper", name: "Hyper"),
        Choice(id: "org.tabby", name: "Tabby"),
    ]

    /// The known terminals among `openers`, the bundle ids of the apps that open a `.command`
    /// file: one that does not would show the script or do nothing.
    static func offered(openers: [String]) -> [Choice] {
        let openers = Set(openers)
        return known.filter { openers.contains($0.id) }
    }

    private static var scriptType: UTType? { UTType(filenameExtension: "command") }

    /// The terminals on this Mac that run a `.command` file.
    @MainActor
    static var installed: [Choice] {
        guard let type = scriptType else { return [] }
        return offered(openers: NSWorkspace.shared.urlsForApplications(toOpen: type)
            .compactMap { Bundle(url: $0)?.bundleIdentifier })
    }

    /// The name of the app macOS opens a `.command` file in when none is chosen.
    @MainActor
    static var defaultName: String? {
        guard let type = scriptType, let app = NSWorkspace.shared.urlForApplication(toOpen: type) else { return nil }
        return FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
    }

    static var chosen: String { UserDefaults.standard.string(forKey: key) ?? "" }

    /// Runs `script` in the chosen terminal; in the macOS default when none is chosen, the chosen
    /// one is gone, or it refuses.
    @MainActor
    static func open(_ script: URL) {
        let id = chosen
        guard !id.isEmpty, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
            NSWorkspace.shared.open(script)
            return
        }
        NSWorkspace.shared.open([script], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard error != nil else { return }
            Task { @MainActor in NSWorkspace.shared.open(script) }
        }
    }
}
