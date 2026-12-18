import XCTest
@testable import TaskDeck

final class CodexRunnerTests: XCTestCase {
    func testNeedsSomebodyAtTheMac() {
        let runner = CodexRunner()
        XCTAssertFalse(runner.capabilities.contains(.startsAlone))
        XCTAssertNotNil(runner.startNote)
        XCTAssertEqual(runner.agents, [.codex])
        XCTAssertTrue(Runners.all.contains { $0.id == CodexRunner.id })
    }

    func testWorktreeIds() {
        XCTAssertEqual(CodexRunner.path(of: "codex:/repo/.claude/worktrees/x"), "/repo/.claude/worktrees/x")
        XCTAssertNil(CodexRunner.path(of: "claude-desktop:/repo/.claude/worktrees/x"))
        XCTAssertNil(CodexRunner.path(of: "codex:relative"))
        XCTAssertNil(ClaudeCodeRunner.parse("codex:/repo/.claude/worktrees/x"))
        XCTAssertFalse(CodexRunner().canRemove(worktreeId: "codex:/nobody/.claude/worktrees/never-made"))
    }

    func testRecordLines() {
        XCTAssertEqual(CodexRecords.folder(metaLine: #"{"type":"session_meta","payload":{"cwd":"/repo/x","id":"1"}}"#), "/repo/x")
        XCTAssertNil(CodexRecords.folder(metaLine: #"{"type":"event_msg","payload":{"cwd":"/repo/x"}}"#))
        XCTAssertNil(CodexRecords.folder(metaLine: "not json"))

        let started = #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"1"}}"#
        let output = #"{"type":"response_item","payload":{"type":"message","text":"\"event_msg\" task_complete"}}"#
        let ended = #"{"type":"event_msg","payload":{"type":"task_complete","last_agent_message":"Done."}}"#
        XCTAssertNil(CodexRecords.lastTurn(lines: [output]))
        XCTAssertEqual(CodexRecords.lastTurn(lines: [started, output]), .started)
        XCTAssertEqual(CodexRecords.lastTurn(lines: [started, output, ended]), .ended("Done."))
        XCTAssertEqual(CodexRecords.lastTurn(lines: [started, ended, started, "cut {"]), .started)
        XCTAssertEqual(CodexRecords.lastTurn(lines: [started, #"{"type":"event_msg","payload":{"type":"turn_aborted"}}"#]), .ended(nil))
    }

    func testStatus() {
        XCTAssertEqual(CodexRunner.status(open: true, turn: .started, age: 500).kind, .working)
        // The window was closed on a turn: nothing works there any more.
        XCTAssertEqual(CodexRunner.status(open: false, turn: .started, age: 500).kind, .idle)
        let done = CodexRunner.status(open: true, turn: .ended("Done."), age: 500)
        XCTAssertEqual(done.kind, .idle)
        XCTAssertEqual(done.lastMessage, "Done.")
        XCTAssertEqual(CodexRunner.status(open: true, turn: nil, age: 5).kind, .working)
        XCTAssertEqual(CodexRunner.status(open: true, turn: nil, age: 500).kind, .yourTurn)
        XCTAssertEqual(CodexRunner.status(open: false, turn: nil, age: 500).kind, .idle)
    }

    func testResumeLine() {
        XCTAssertEqual(CodexRunner.resumeLine(account: ""), "codex resume --last --dangerously-bypass-approvals-and-sandbox")
        XCTAssertTrue(CodexRunner.resumeLine(account: "me").contains("gh auth token --user"))
    }
}
