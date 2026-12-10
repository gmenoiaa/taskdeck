import Foundation
import AppKit

/// Starts sessions in the Claude app's Code tab. The app takes a link with a folder and a first
/// message, and nothing else: it shows the message typed in and waits for the user to send it. So
/// this app makes the checkout itself, hands it over, and afterwards finds the session by its
/// folder in `claude agents --json`, where the app's sessions are listed as interactive ones.
///
/// Nothing starts without somebody at this Mac, so the queue and requests from other Macs skip it
/// (`startsAlone`), and the session runs with the app's own login and gh's active account
/// (`accounts`).
struct ClaudeDesktopRunner: SessionRunner {
    static let id = "claude-desktop"
    var id: String { Self.id }
    let label = "Claude Desktop"
    let capabilities: RunnerCapabilities = [.reveal, .removeWorktree, .addRepository]
    let agents: [AgentKind] = [.claude]
    /// The app cuts the message at 14,336 UTF-16 units without saying so.
    let promptLimit: Int? = 14_000
    let startNote: String? = "Claude Desktop opens with this message typed in and asks you to confirm the folder. Nothing runs until you send it there. The folder is already a checkout of its own, so leave the app's worktree option off."

    private static let bundleId = "com.anthropic.claudefordesktop"
    private static var app: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) }

    /// The app starts the session; the command is how its status is read.
    var isAvailable: Bool { Self.app != nil && ClaudeCode.isInstalled }
    var unavailableHint: String {
        Self.app == nil ? "The Claude app was not found. Install Claude for Mac."
            : "The claude command was not found. Install Claude Code: session status is read with it."
    }

    /// Worktree ids are this plus the checkout's path, so they never meet another runner's.
    private static let prefix = "claude-desktop:"

    // MARK: Checkouts

    /// The checkouts handed to the app. A file of its own beside `data.json`: the interactive
    /// sessions Claude Code lists include every terminal's, and only these folders are this runner's.
    private struct Saved: Codable {
        var checkouts: [Checkout] = []
    }

    private struct Checkout: Codable, Hashable {
        var path: String
        var repo: String
        var name: String
        var startedAt: Date
    }

    private static var savedURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TaskDeck", isDirectory: true)
            .appendingPathComponent("claude-desktop.json")
    }

    private static func load() -> Saved {
        guard let data = try? Data(contentsOf: savedURL) else { return Saved() }
        return (try? JSONDecoder().decode(Saved.self, from: data)) ?? Saved()
    }

    private static func write(_ saved: Saved) {
        try? FileManager.default.createDirectory(at: savedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(saved) { try? data.write(to: savedURL, options: .atomic) }
    }

    // MARK: Repositories

    /// The same folders as Claude Code's runner: both work in plain folders, and a space that
    /// moves between them keeps its repositories.
    func repos() async throws -> [SessionRepo] {
        try await ClaudeCodeRunner().repos().map {
            SessionRepo(id: $0.id, name: $0.name, path: $0.path, owner: $0.owner, slug: $0.slug, runner: Self.id)
        }
    }

    func addRepository(path: String) async throws -> SessionRepo {
        let repo = try await ClaudeCodeRunner().addRepository(path: path)
        return SessionRepo(id: repo.id, name: repo.name, path: repo.path, owner: repo.owner, slug: repo.slug, runner: Self.id)
    }

    // MARK: Sessions

    /// The link the Claude app opens a new Code session from. Everything but plain ASCII letters
    /// and digits is escaped: the app reads "+" as a space and "&" as the next parameter.
    static func link(folder: String, prompt: String) -> URL? {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard let q = prompt.addingPercentEncoding(withAllowedCharacters: plain),
              let f = folder.addingPercentEncoding(withAllowedCharacters: plain) else { return nil }
        return URL(string: "claude://code/new?folder=\(f)&q=\(q)")
    }

    func start(_ launch: SessionLaunch) async throws -> AgentSession {
        guard let app = Self.app else { throw ToolFailure.failed(unavailableHint) }
        // Before anything is made: the app would drop the end of the message silently.
        if let problem = promptProblem(launch.prompt) { throw ToolFailure.failed(problem) }
        // A plain folder has no branches to make a checkout from: the session works in the folder itself.
        let isRepository = await GitHub.isRepository(launch.repo.path)
        let folder = isRepository
            ? (launch.repo.path as NSString).appendingPathComponent(".claude/worktrees/\(launch.name)")
            : launch.repo.path
        guard let link = Self.link(folder: folder, prompt: launch.prompt) else {
            throw ToolFailure.failed("The first message could not be put in a link.")
        }
        if isRepository {
            try await GitHub.addWorktree(repo: launch.repo.path, path: folder, branch: launch.name, from: launch.baseBranch)
        }
        guard await Self.open(link, with: app) else {
            // Nothing is left behind, so trying again does not find the name taken.
            if isRepository { try? await GitHub.removeCheckout(folder, force: false) }
            throw ToolFailure.failed("The Claude app did not open the link.")
        }
        var saved = Self.load()
        saved.checkouts.removeAll { $0.path == folder }
        saved.checkouts.append(Checkout(path: folder, repo: launch.repo.path, name: launch.name, startedAt: Date()))
        Self.write(saved)
        return AgentSession(worktreeId: Self.prefix + folder, path: folder, name: launch.name,
                            repoName: launch.repo.name, agent: AgentKind.claude.id, runner: Self.id)
    }

    @MainActor private static func open(_ link: URL, with app: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            NSWorkspace.shared.open([link], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                continuation.resume(returning: error == nil)
            }
        }
    }

    /// The app has no link to one of its sessions by anything known here, so the app itself comes
    /// forward and the user picks the session in its list.
    func reveal(_ session: AgentSession) async {
        guard let app = Self.app else { return }
        _ = await MainActor.run { NSWorkspace.shared.open(app) }
    }

    func screen(of tree: SessionWorktree, savedHandle: String?) async -> String? { nil }

    // MARK: Status

    /// The checkouts handed to the app that still exist, each with what the session in it is
    /// doing. One without a running session is idle: before the message is sent, and after the
    /// session's process ended.
    func worktrees() async throws -> [SessionWorktree] {
        var saved = Self.load()
        let existing = saved.checkouts.filter { FileManager.default.fileExists(atPath: $0.path) }
        if existing.count != saved.checkouts.count {
            saved.checkouts = existing
            Self.write(saved)
        }
        guard !existing.isEmpty else { return [] }
        guard let claude = ClaudeCode.executable else { throw ToolFailure.failed(unavailableHint) }
        let reply = try await Shell.run(claude, ["agents", "--json", "--all"], environment: try ClaudeCode.environment(home: ""), timeout: 30)
        guard reply.status == 0, let rows = (try? JSONSerialization.jsonObject(with: reply.out)) as? [[String: Any]] else {
            throw ToolFailure.failed(Shell.message(reply, tool: "claude"))
        }
        let sessions = rows.filter { $0["kind"] as? String == "interactive" }
        var out: [SessionWorktree] = []
        for checkout in existing {
            let row = Self.row(for: checkout.path, among: sessions)
            // The folder the session really runs in: the app can be set to make a worktree of its own.
            let folder = row?["cwd"] as? String ?? checkout.path
            out.append(SessionWorktree(
                id: Self.prefix + checkout.path, repoId: checkout.repo,
                repoName: URL(fileURLWithPath: checkout.repo).lastPathComponent, name: checkout.name,
                branch: await GitHub.branch(at: folder), path: folder, isMain: checkout.path == checkout.repo,
                createdAt: checkout.startedAt, status: row.map(ClaudeCodeRunner.status) ?? SessionStatus(kind: .idle),
                agentPane: nil, lastPrompt: nil, runner: Self.id))
        }
        return out
    }

    /// The session running in a checkout, or in a worktree made inside it. One that waits or works
    /// comes before an idle one left open in the same folder.
    static func row(for path: String, among sessions: [[String: Any]]) -> [String: Any]? {
        let inside = sessions.filter {
            guard let cwd = $0["cwd"] as? String else { return false }
            return cwd == path || cwd.hasPrefix(path + "/")
        }
        return inside.first { $0["status"] as? String == "waiting" }
            ?? inside.first { $0["status"] as? String == "busy" }
            ?? inside.first
    }

    // MARK: Removing

    /// The checkout's path in a worktree id; nil for another runner's id.
    static func path(of worktreeId: String) -> String? {
        guard worktreeId.hasPrefix(prefix) else { return nil }
        let path = String(worktreeId.dropFirst(prefix.count))
        return path.hasPrefix("/") ? path : nil
    }

    /// Only a checkout made here: a plain folder a session ran in is the user's own.
    func canRemove(worktreeId: String) -> Bool {
        guard let path = Self.path(of: worktreeId) else { return false }
        return path.contains(GitHub.checkoutMarker) && Self.load().checkouts.contains { $0.path == path }
    }

    /// The session itself stays in the app's list, which only the app can change.
    func removeWorktree(id: String, force: Bool) async throws {
        guard let path = Self.path(of: id), canRemove(worktreeId: id) else {
            throw ToolFailure.failed("Not a checkout made for Claude Desktop.")
        }
        try await GitHub.removeCheckout(path, force: force)
        var saved = Self.load()
        saved.checkouts.removeAll { $0.path == path }
        Self.write(saved)
    }
}
