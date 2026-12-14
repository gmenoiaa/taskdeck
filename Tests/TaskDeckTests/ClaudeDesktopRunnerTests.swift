import XCTest
@testable import TaskDeck

final class ClaudeDesktopRunnerTests: XCTestCase {
    func testTheLinkEscapesEverythingTheAppWouldReadAsSyntax() throws {
        let url = try XCTUnwrap(ClaudeDesktopRunner.link(folder: "/Users/me/My Repo/.claude/worktrees/123-fix",
                                                         prompt: "Fix a+b & c=d?\n<ticket>café #1</ticket>"))
        let text = url.absoluteString
        XCTAssertTrue(text.hasPrefix("claude://code/new?folder=%2FUsers%2Fme%2FMy%20Repo%2F.claude%2Fworktrees%2F123-fix&q="))
        let query = try XCTUnwrap(text.split(separator: "?", maxSplits: 1).last)
        // Two parameters and nothing a parser could take for a third or for a space.
        XCTAssertEqual(query.split(separator: "&").count, 2)
        XCTAssertFalse(query.contains("+"))
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.first { $0.name == "q" }?.value, "Fix a+b & c=d?\n<ticket>café #1</ticket>")
        XCTAssertEqual(items.first { $0.name == "folder" }?.value, "/Users/me/My Repo/.claude/worktrees/123-fix")
    }

    func testALongFirstMessageIsRefusedBeforeTheAppCutsIt() {
        let runner = ClaudeDesktopRunner()
        XCTAssertNil(runner.promptProblem(String(repeating: "a", count: 14_000)))
        XCTAssertNotNil(runner.promptProblem(String(repeating: "a", count: 14_001)))
        // Counted as the app counts: an emoji is two units.
        XCTAssertNotNil(runner.promptProblem(String(repeating: "😀", count: 7_001)))
        XCTAssertNil(ClaudeCodeRunner().promptProblem(String(repeating: "a", count: 100_000)))
    }

    func testOnlyRunnersThatStartAloneAreForTheQueueAndOtherMacs() {
        XCTAssertFalse(ClaudeDesktopRunner().capabilities.contains(.startsAlone))
        XCTAssertFalse(ClaudeDesktopRunner().capabilities.contains(.accounts))
        for runner in [OrcaRunner(), ClaudeCodeRunner()] as [any SessionRunner] {
            XCTAssertTrue(runner.capabilities.contains(.startsAlone), runner.id)
            XCTAssertTrue(runner.capabilities.contains(.accounts), runner.id)
        }
    }

    func testTheSessionIsFoundByItsCheckout() {
        let path = "/repo/.claude/worktrees/123-fix"
        let rows: [[String: Any]] = [
            ["cwd": "/repo/.claude/worktrees/123-fix-other", "status": "busy"],
            ["cwd": "/repo", "status": "waiting"],
            ["cwd": path, "status": "idle", "sessionId": "old"],
            ["cwd": path + "/.claude/worktrees/inner", "status": "busy", "sessionId": "inner"],
        ]
        // A worktree the app made inside the checkout counts, and a working session comes before an idle one.
        XCTAssertEqual(ClaudeDesktopRunner.row(for: path, among: rows)?["sessionId"] as? String, "inner")
        XCTAssertNil(ClaudeDesktopRunner.row(for: "/repo/.claude/worktrees/123", among: rows))
        XCTAssertEqual(ClaudeCodeRunner.status(of: ["status": "waiting"]).kind, .yourTurn)
        XCTAssertEqual(ClaudeCodeRunner.status(of: ["status": "busy"]).kind, .working)
        XCTAssertEqual(ClaudeCodeRunner.status(of: ["status": "idle"]).kind, .idle)
        // A turn that is over takes a message; one still working or asking does not.
        XCTAssertTrue(ClaudeCodeRunner.status(of: ["status": "idle", "state": "done"]).takesReply)
        XCTAssertTrue(ClaudeCodeRunner.takesMessage(["state": "stopped"]))
        XCTAssertFalse(ClaudeCodeRunner.takesMessage(["status": "busy", "state": "done"]))
        XCTAssertFalse(ClaudeCodeRunner.takesMessage(["status": "waiting"]))
        XCTAssertFalse(ClaudeCodeRunner.takesMessage(["status": "idle", "state": "blocked"]))
        XCTAssertFalse(ClaudeCodeRunner.takesMessage(["status": "idle", "state": "working"]))
        // A background session: its turn's state beside the process's.
        XCTAssertEqual(ClaudeCodeRunner.status(of: ["status": "busy", "state": "working"]).kind, .working)
        XCTAssertEqual(ClaudeCodeRunner.status(of: ["status": "busy", "state": "done"]).kind, .monitoring)
        XCTAssertEqual(ClaudeCodeRunner.status(of: ["state": "done"]).kind, .idle)
        XCTAssertEqual(ClaudeCodeRunner.status(of: ["status": "busy", "state": "blocked"]).kind, .yourTurn)
    }

    func testWorktreeIdsAreItsOwn() {
        XCTAssertEqual(ClaudeDesktopRunner.path(of: "claude-desktop:/repo/.claude/worktrees/x"), "/repo/.claude/worktrees/x")
        XCTAssertNil(ClaudeDesktopRunner.path(of: "claude-code:be6be5eb"))
        XCTAssertNil(ClaudeDesktopRunner.path(of: "claude-desktop:relative"))
        XCTAssertNil(ClaudeCodeRunner.parse("claude-desktop:/repo/.claude/worktrees/x"))
        // Never one this runner did not hand over, whatever the id says.
        XCTAssertFalse(ClaudeDesktopRunner().canRemove(worktreeId: "claude-desktop:/nobody/.claude/worktrees/never-made"))
    }

    func testAnotherMacSaysWhereItsDesktopSessionOpens() {
        let route = RemoteSession.route(host: "B", runner: ClaudeDesktopRunner.id, name: "Desk", peers: [])
        guard case .problem(let text) = route else { return XCTFail("a desktop session cannot open over SSH") }
        XCTAssertTrue(text.contains("Claude Desktop"))
    }

    func testThePermissionModeComesFromTheTranscript() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("claude-home-\(UUID().uuidString)")
        let worktree = "/tmp/repo/.claude/worktrees/web-4"
        let id = UUID().uuidString.lowercased()
        let folder = home.appendingPathComponent("projects/\(SessionTranscript.projectFolder(worktree))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = folder.appendingPathComponent("\(id).jsonl")
        try [#"{"type":"user","permissionMode":"plan"}"#, #"{"type":"user","permissionMode":"bypassPermissions"}"#].joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(SessionTranscript.permissionMode(session: id, worktree: worktree, home: home.path), "bypassPermissions")
        // A mode this app does not know is left to Claude Code's default.
        try #"{"type":"user","permissionMode":"somethingNew"}"#.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertNil(SessionTranscript.permissionMode(session: id, worktree: worktree, home: home.path))
        XCTAssertNil(SessionTranscript.permissionMode(session: UUID().uuidString, worktree: worktree, home: home.path))
    }
}
