import Foundation

/// `TaskDeck attach <session id>`: shows one of this Mac's Claude Code sessions in the terminal it
/// runs in. Another Mac runs it over SSH, so the user can follow and answer a session from away.
/// It reads the data file and never writes it, opens no window, and takes nothing but a session
/// id: what the other Mac sends never names a folder or a Claude home, those stay on this Mac.
/// `TaskDeck attach --check` only answers that this build has the command, for "Test SSH".
enum AttachCommand {
    static let checkReply = "taskdeck-attach-ready"

    @MainActor
    static func runIfAsked(_ arguments: [String]) -> Int32? {
        guard arguments.count > 1, arguments[1] == "attach" else { return nil }
        guard arguments.count == 3 else { return fail("Usage: TaskDeck attach <session id>", status: 2) }
        if arguments[2] == "--check" {
            print(checkReply)
            return 0
        }
        guard let id = UUID(uuidString: arguments[2]) else { return fail("That is not a session id.", status: 2) }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: AppStore.dataURL),
              let snapshot = try? decoder.decode(AppStore.Snapshot.self, from: data) else {
            return fail("TaskDeck's data on this Mac could not be read.")
        }
        switch target(of: id, in: snapshot) {
        case .failure(let problem):
            return fail(problem.message)
        case .success(let (short, home)):
            guard let claude = ClaudeCode.executable else { return fail("Claude Code is not installed on this Mac.") }
            if !home.isEmpty { setenv("CLAUDE_CONFIG_DIR", home, 1) }
            // The PATH of an SSH command is the bare system one; Claude Code's hooks may need node.
            let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
            setenv("PATH", "/opt/homebrew/bin:/usr/local/bin:" + path, 1)
            // Becomes `claude attach`, so the terminal talks to Claude Code directly.
            let argv: [UnsafeMutablePointer<CChar>?] = [strdup(claude), strdup("attach"), strdup(short), nil]
            execv(claude, argv)
            return fail("Could not start Claude Code: \(String(cString: strerror(errno))).")
        }
    }

    enum Problem: Error, Equatable {
        case notHere, notClaudeCode, noId

        var message: String {
            switch self {
            case .notHere: return "That session is not on this Mac any more."
            case .notClaudeCode: return "That session does not run in Claude Code, so it cannot be opened from another Mac."
            case .noId: return "Claude Code has not given that session an id yet. Try again in a moment."
            }
        }
    }

    /// The short id and Claude home to attach to: only a session this Mac runs, in Claude Code.
    static func target(of id: UUID, in snapshot: AppStore.Snapshot) -> Result<(short: String, home: String), Problem> {
        let sessions = snapshot.tasks.flatMap { $0.sessions ?? [] }.filter { !$0.isRemote }
        guard let session = sessions.first(where: { $0.id == id }) else { return .failure(.notHere) }
        guard session.runnerId == ClaudeCodeRunner.id else { return .failure(.notClaudeCode) }
        guard let worktreeId = session.worktreeId, let parsed = ClaudeCodeRunner.parse(worktreeId) else {
            return .failure(.noId)
        }
        return .success(parsed)
    }

    private static func fail(_ message: String, status: Int32 = 1) -> Int32 {
        FileHandle.standardError.write(Data(("TaskDeck: " + message + "\n").utf8))
        return status
    }
}
