import XCTest
@testable import TaskDeck

final class OrcaStatusTests: XCTestCase {
    /// An agent as `orca worktree ps` lists it.
    private func agent(_ state: String, mode: String? = nil, note: String? = nil, said: String? = nil,
                       updatedAt: Double = 1) -> [String: Any] {
        var out: [String: Any] = ["state": state, "toolName": "Bash", "updatedAt": updatedAt]
        if let mode { out["workingMode"] = mode }
        if let note { out["programStatus"] = ["state": "working", "message": note] }
        if let said { out["lastAssistantMessage"] = said }
        return out
    }

    func testATurnThatEndedWithSomethingStillRunningIsMonitoring() {
        let status = OrcaRunner.status(of: [
            "status": "working", "workingMode": "monitoring",
            "linkedPR": ["number": 103, "state": "draft"],
            "agents": [agent("working", mode: "monitoring", note: "1 monitor still running", said: " Watching the reviews. ")]])
        XCTAssertEqual(status.kind, .monitoring)
        XCTAssertEqual(status.watching, "1 monitor still running")
        XCTAssertEqual(status.lastMessage, "Watching the reviews.")
        // The tool Orca still names ran before the turn ended.
        XCTAssertNil(status.tool)
        XCTAssertEqual(status.prNumber, 103)
        XCTAssertTrue(status.prDraft)
        XCTAssertEqual(status.label, "Monitoring")
        XCTAssertTrue(status.detail.contains("1 monitor still running"))
        XCTAssertTrue(status.isBusy)
    }

    /// Text typed at a permission prompt would pick one of its options.
    func testOnlyATurnThatEndedTakesAReply() {
        XCTAssertTrue(OrcaRunner.status(of: ["unread": true, "agents": [agent("done")]]).takesReply)
        XCTAssertTrue(OrcaRunner.status(of: ["agents": [agent("done")]]).takesReply)
        let blocked = OrcaRunner.status(of: ["unread": true, "agents": [agent("blocked")]])
        XCTAssertEqual(blocked.kind, .yourTurn)
        XCTAssertFalse(blocked.takesReply)
        XCTAssertFalse(OrcaRunner.status(of: ["status": "working", "agents": [agent("working")]]).takesReply)
    }

    func testOnlyAStoppedSessionThatWorksAgainWasAnswered() {
        XCTAssertTrue(AppStore.wasAnswered(from: .yourTurn, to: .working))
        XCTAssertTrue(AppStore.wasAnswered(from: .idle, to: .working))
        XCTAssertTrue(AppStore.wasAnswered(from: .prOpen, to: .working))
        // The agent leaves monitoring by itself.
        XCTAssertFalse(AppStore.wasAnswered(from: .monitoring, to: .working))
        XCTAssertFalse(AppStore.wasAnswered(from: .working, to: .yourTurn))
    }

    func testAnAgentReallyWorkingMakesTheWorktreeWorking() {
        let plain = OrcaRunner.status(of: ["status": "working", "agents": [agent("working")]])
        XCTAssertEqual(plain.kind, .working)
        XCTAssertEqual(plain.tool, "Bash")
        let mixed = OrcaRunner.status(of: [
            "status": "working", "workingMode": "monitoring",
            "agents": [agent("working", mode: "monitoring", updatedAt: 2), agent("working", updatedAt: 1)]])
        XCTAssertEqual(mixed.kind, .working)
    }

    /// An agent started by a typed command may have no entry: the worktree's own fields say it.
    func testAWorktreeWithoutListedAgentsGoesByItsOwnMode() {
        XCTAssertEqual(OrcaRunner.status(of: ["status": "working"]).kind, .working)
        XCTAssertEqual(OrcaRunner.status(of: ["status": "working", "workingMode": "monitoring"]).kind, .monitoring)
    }

    func testAStoppedAgentIsNotMonitoring() {
        XCTAssertEqual(OrcaRunner.status(of: ["status": "active", "unread": true, "agents": [agent("done")]]).kind, .yourTurn)
        XCTAssertEqual(OrcaRunner.status(of: ["status": "active", "agents": [agent("done")]]).kind, .idle)
        XCTAssertFalse(SessionStatus(kind: .yourTurn).isBusy)
    }

    func testAnotherMacIsToldASessionIsMonitoring() throws {
        let session = AgentSession(worktreeId: "w", name: "s", repoName: "repo", agent: "claude")
        let sent = PublishedSession(session, status: SessionStatus(kind: .monitoring, watching: "1 shell still running"))
        let data = try AppStore.Snapshot.recordEncoder.encode(sent)
        let back = try AppStore.Snapshot.recordDecoder.decode(PublishedSession.self, from: data)
        XCTAssertEqual(back.status.kind, .monitoring)
        XCTAssertEqual(back.status.watching, "1 shell still running")
    }
}
