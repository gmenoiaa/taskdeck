import Foundation
import AppKit

/// Runs Codex in a terminal window of this Mac, in a checkout this app makes. Codex has no
/// background sessions to hand one to and no list of them to ask, so the window is the session:
/// whether it still runs is read from the processes, and what the agent last did from the record
/// Codex keeps of each conversation.
///
/// A new folder can make Codex ask whether to trust it before anything runs, so the queue and
/// requests from other Macs skip it (`startsAlone`).
struct CodexRunner: SessionRunner {
    static let id = "codex"
    var id: String { Self.id }
    let label = "Codex"
    let capabilities: RunnerCapabilities = [.reveal, .removeWorktree, .addRepository, .accounts]
    let agents: [AgentKind] = [.codex]
    let unavailableHint = "The codex command was not found. Install the Codex CLI."
    let startNote: String? = "Codex opens in a terminal window on this Mac with this message as its first, with --dangerously-bypass-approvals-and-sandbox: it runs commands without asking and outside its sandbox. In a folder it has not seen it may first ask whether to trust it."

    var isAvailable: Bool { Shell.find("codex") != nil }

    /// Worktree ids are this plus the checkout's path, so they never meet another runner's.
    private static let prefix = "codex:"

    // MARK: Checkouts

    /// The checkouts sessions were started in. A file of its own beside `data.json`: Codex keeps
    /// a record of every conversation on this Mac, and only these folders are this runner's.
    private struct Saved: Codable {
        var checkouts: [Checkout] = []
    }

    private struct Checkout: Codable, Hashable {
        var path: String
        var repo: String
        var name: String
        var startedAt: Date
        /// The file name of the script its terminal runs, which is how the window is found again.
        var script: String
    }

    private static var savedURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TaskDeck", isDirectory: true)
            .appendingPathComponent("codex.json")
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

    func start(_ launch: SessionLaunch) async throws -> AgentSession {
        guard isAvailable else { throw ToolFailure.failed(unavailableHint) }
        let account = launch.githubAccount.trimmingCharacters(in: .whitespaces)
        // A plain folder has no branches to make a checkout from: the session works in the folder itself.
        let isRepository = await GitHub.isRepository(launch.repo.path)
        let folder = isRepository
            ? (launch.repo.path as NSString).appendingPathComponent(".claude/worktrees/\(launch.name)")
            : launch.repo.path
        if isRepository {
            try await GitHub.addWorktree(repo: launch.repo.path, path: folder, branch: launch.name, from: launch.baseBranch)
        }
        let script = "taskdeck-codex-\(UUID().uuidString.prefix(8).lowercased()).command"
        do {
            let line = try AgentKind.codex.launchLine(home: "", account: account, prompt: launch.prompt, unattended: false,
                                                          readOnly: launch.readOnly)
            try await Self.run(line, in: folder, script: script)
        } catch {
            // Nothing is left behind, so trying again does not find the name taken.
            if isRepository { try? await GitHub.removeCheckout(folder, force: false) }
            throw error
        }
        var saved = Self.load()
        saved.checkouts.removeAll { $0.path == folder }
        saved.checkouts.append(Checkout(path: folder, repo: launch.repo.path, name: launch.name, startedAt: Date(), script: script))
        Self.write(saved)
        return AgentSession(worktreeId: Self.prefix + folder, path: folder, name: launch.name,
                            repoName: launch.repo.name, agent: AgentKind.codex.id,
                            githubAccount: account.isEmpty ? nil : account, runner: Self.id)
    }

    /// Opens a terminal that runs `line` in `folder`. Not `exec`: the shell running the script
    /// keeps its name in the process list, which is how the window is found again.
    private static func run(_ line: String, in folder: String, script: String) async throws {
        let lines = ["#!/bin/zsh -l", "cd \(Sessions.shellQuoted(folder)) || exit 1", line]
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(script)
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        await MainActor.run { TerminalApp.open(file) }
    }

    /// The shell line that opens the folder's last conversation again, as the session's GitHub account.
    /// A resumed conversation takes Codex's defaults again, so it is given the start's flag too.
    static func resumeLine(account: String) -> String {
        let resume = "codex resume --last " + (AgentKind.codex.unattendedFlag ?? "")
        guard !account.isEmpty else { return resume }
        return "GH_TOKEN=\"$(gh auth token --user \(Sessions.shellQuoted(account)))\" " + resume
    }

    /// Brings the session's terminal forward. When its window was closed, a new one opens the
    /// folder's last conversation again (`codex resume --last` looks in the folder it runs in).
    func reveal(_ session: AgentSession) async {
        guard let id = session.worktreeId, let path = Self.path(of: id),
              let checkout = Self.load().checkouts.first(where: { $0.path == path }),
              FileManager.default.fileExists(atPath: path) else { return }
        if await AttachedTerminal.focus(script: checkout.script, claude: nil) { return }
        try? await Self.run(Self.resumeLine(account: session.githubAccount ?? ""), in: path, script: checkout.script)
    }

    // MARK: Status

    /// The checkouts that still exist, each with what Codex is doing in it.
    func worktrees() async throws -> [SessionWorktree] {
        var saved = Self.load()
        let existing = saved.checkouts.filter { FileManager.default.fileExists(atPath: $0.path) }
        if existing.count != saved.checkouts.count {
            saved.checkouts = existing
            Self.write(saved)
        }
        guard !existing.isEmpty else { return [] }
        let reply = try? await Shell.run("/bin/ps", ["-axo", "pid=,ppid=,tty=,args="], timeout: 10)
        let processes = AttachedTerminal.parse(reply.flatMap { String(data: $0.out, encoding: .utf8) } ?? "")
        var out: [SessionWorktree] = []
        for checkout in existing {
            let open = AttachedTerminal.attachment(script: checkout.script, claude: nil, in: processes) != nil
            let turn = CodexRecords.lastTurn(in: checkout.path, since: checkout.startedAt)
            out.append(SessionWorktree(
                id: Self.prefix + checkout.path, repoId: checkout.repo,
                repoName: URL(fileURLWithPath: checkout.repo).lastPathComponent, name: checkout.name,
                branch: await GitHub.branch(at: checkout.path), path: checkout.path,
                isMain: checkout.path == checkout.repo, createdAt: checkout.startedAt,
                status: Self.status(open: open, turn: turn, age: Date().timeIntervalSince(checkout.startedAt)),
                runner: Self.id))
        }
        return out
    }

    /// `open` is whether the session's terminal still runs; `turn` is what Codex recorded last.
    /// An open terminal with nothing recorded is Codex waiting before the first message (the
    /// trust question), except in the first minute, when it is still starting.
    static func status(open: Bool, turn: CodexRecords.Turn?, age: TimeInterval) -> SessionStatus {
        switch turn {
        case .started where open:
            return SessionStatus(kind: .working)
        case .ended(let message):
            return SessionStatus(kind: .idle, lastMessage: message)
        case nil where open:
            return SessionStatus(kind: age < 60 ? .working : .yourTurn)
        default:
            // A turn that never ended in a terminal that is gone: the window was closed on it.
            return SessionStatus(kind: .idle)
        }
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

    /// The conversation stays in Codex's own history.
    func removeWorktree(id: String, force: Bool) async throws {
        guard let path = Self.path(of: id), canRemove(worktreeId: id) else {
            throw ToolFailure.failed("Not a checkout made for Codex.")
        }
        try await GitHub.removeCheckout(path, force: force)
        var saved = Self.load()
        saved.checkouts.removeAll { $0.path == path }
        Self.write(saved)
    }
}

/// The records Codex keeps of its conversations: one file per conversation under
/// "<Codex home>/sessions/<year>/<month>/<day>", a JSON object per line. The first line names the
/// folder it ran in; a turn's start and end are lines of their own. Only read, and only those
/// lines: anything else in a record is skipped, so a newer Codex that adds to it changes nothing here.
enum CodexRecords {
    enum Turn: Equatable {
        case started
        /// With the end of the agent's answer, when the record has it.
        case ended(String?)
    }

    private static var home: String {
        let set = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? ""
        return set.isEmpty ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path : set
    }

    /// Which folder each record is of. A record never changes folder, so its first line is read once.
    private final class Folders: @unchecked Sendable {
        private let lock = NSLock()
        private var byFile: [String: String] = [:]

        func folder(of file: String) -> String? {
            lock.lock()
            defer { lock.unlock() }
            if let known = byFile[file] { return known }
            guard let line = CodexRecords.firstLine(of: file), let folder = CodexRecords.folder(metaLine: line) else { return nil }
            byFile[file] = folder
            return folder
        }
    }

    private static let folders = Folders()

    /// The last turn of the newest conversation in `folder` that started at `since` or later.
    /// Nil when Codex has recorded none.
    static func lastTurn(in folder: String, since: Date) -> Turn? {
        let resolved = URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
        // Newest first: records are named by their start time.
        for file in records(since: since).sorted(by: >) {
            guard let of = folders.folder(of: file), of == folder || of == resolved else { continue }
            return lastTurn(lines: tail(of: file))
        }
        return nil
    }

    /// The record files of the days from `since` on. The folders are named by local date; the day
    /// before is taken too, so a start around midnight is not missed.
    private static func records(since: Date) -> [String] {
        let calendar = Calendar.current
        var day = calendar.startOfDay(for: since.addingTimeInterval(-86_400))
        var out: [String] = []
        while day <= Date() {
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            let folder = String(format: "%@/sessions/%04d/%02d/%02d", home, parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            where name.hasPrefix("rollout-") && name.hasSuffix(".jsonl") {
                out.append(folder + "/" + name)
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return out
    }

    /// The folder in a record's first line: `{"type":"session_meta","payload":{"cwd":…}}`.
    static func folder(metaLine: String) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(metaLine.utf8))) as? [String: Any],
              object["type"] as? String == "session_meta",
              let payload = object["payload"] as? [String: Any] else { return nil }
        return payload["cwd"] as? String
    }

    /// The last turn start or end among `lines`, oldest first. A turn the user interrupted ended too.
    static func lastTurn(lines: [String]) -> Turn? {
        for line in lines.reversed() {
            // Most lines are tool output; only the short event lines are parsed.
            guard line.contains("\"event_msg\""),
                  let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  object["type"] as? String == "event_msg",
                  let payload = object["payload"] as? [String: Any] else { continue }
            switch payload["type"] as? String {
            case "task_started": return .started
            case "task_complete": return .ended(payload["last_agent_message"] as? String)
            case "turn_aborted": return .ended(nil)
            default: continue
            }
        }
        return nil
    }

    /// The first line holds Codex's whole instructions, tens of kilobytes; a megabyte is far past it.
    private static func firstLine(of file: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: file) else { return nil }
        defer { try? handle.close() }
        var data = Data()
        while data.count < 1_048_576, let chunk = try? handle.read(upToCount: 65_536), !chunk.isEmpty {
            if let end = chunk.firstIndex(of: 0x0A) {
                data.append(chunk[..<end])
                return String(data: data, encoding: .utf8)
            }
            data.append(chunk)
        }
        return nil
    }

    /// The whole lines in the end of a record. A turn that wrote more than this since it started
    /// shows no start here, which reads as nothing recorded yet.
    private static func tail(of file: String) -> [String] {
        guard let handle = FileHandle(forReadingAtPath: file) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let from = size > 524_288 ? size - 524_288 : 0
        try? handle.seek(toOffset: from)
        guard let data = try? handle.readToEnd(), let text = String(data: data, encoding: .utf8)
                ?? String(data: data.drop { $0 & 0xC0 == 0x80 }, encoding: .utf8) else { return [] }
        var lines = text.split(separator: "\n").map(String.init)
        // Cut in the middle of a line.
        if from > 0, !lines.isEmpty { lines.removeFirst() }
        return lines
    }
}
