import XCTest
@testable import TaskDeck

final class ReadinessTests: XCTestCase {
    // MARK: Relations

    /// A relation is stored once in Redmine, from the ticket that holds it: seen from the other
    /// ticket it reads the other way round.
    func testRedmineRelationsAreSeenFromThisTicket() {
        let issue: [String: Any] = [
            "relations": [
                ["id": 1, "issue_id": 10, "issue_to_id": 20, "relation_type": "blocked"],
                ["id": 2, "issue_id": 30, "issue_to_id": 10, "relation_type": "blocks"],
                ["id": 3, "issue_id": 40, "issue_to_id": 10, "relation_type": "precedes"],
                ["id": 4, "issue_id": 10, "issue_to_id": 50, "relation_type": "copied_to"],
            ],
            "parent": ["id": 5],
            "children": [["id": 11, "subject": "Child"]],
        ]
        let found = TicketRelations.redmine(issue: issue, id: 10)
        XCTAssertEqual(found.map(\.kind), [.blockedBy, .blockedBy, .follows, .related, .parent, .child])
        XCTAssertEqual(found.map(\.ref), ["#20", "#30", "#40", "#50", "#5", "#11"])
        XCTAssertEqual(found[3].label, "copied to")
        XCTAssertEqual(found[5].title, "Child")
    }

    func testJiraLinksTakeTheWordsOfTheirSide() {
        func issue(_ key: String, done: Bool) -> [String: Any] {
            ["key": key, "fields": ["summary": "S \(key)",
                                    "status": ["name": done ? "Done" : "To Do",
                                               "statusCategory": ["key": done ? "done" : "new"]]]]
        }
        let blocks: [String: Any] = ["name": "Blocks", "inward": "is blocked by", "outward": "blocks"]
        let fields: [String: Any] = [
            "issuelinks": [
                ["type": blocks, "inwardIssue": issue("ABC-1", done: false)],
                ["type": blocks, "outwardIssue": issue("ABC-2", done: true)],
                ["type": ["name": "Relates", "inward": "relates to", "outward": "relates to"], "outwardIssue": issue("ABC-3", done: false)],
            ],
            "parent": issue("ABC-9", done: false),
            "subtasks": [issue("ABC-10", done: true)],
        ]
        let found = TicketRelations.jira(fields: fields, base: "https://j")
        XCTAssertEqual(found.map(\.kind), [.blockedBy, .blocks, .related, .parent, .child])
        XCTAssertEqual(found[0].closed, false)
        XCTAssertEqual(found[1].closed, true)
        XCTAssertEqual(found[0].label, "is blocked by")
        XCTAssertEqual(found[0].url, "https://j/browse/ABC-1")
    }

    func testGitHubIssuesAreNamedLikeTheBoard() {
        let issue: [String: Any] = ["number": 7, "title": "Auth", "state": "closed",
                                    "repository_url": "https://api.github.com/repos/acme/api",
                                    "html_url": "https://github.com/acme/api/issues/7"]
        let r = TicketRelations.githubRelation(.blockedBy, issue, repo: "web")
        XCTAssertEqual(r?.ref, "api#7")
        XCTAssertEqual(r?.closed, true)
        XCTAssertNil(TicketRelations.githubRelation(.child, ["title": "No number"], repo: "web"))
    }

    // MARK: Verdicts

    func testAVerdictGoesStaleWhenTheCardMovesOrTheTicketChanges() {
        let stamp = TicketStamp(status: "New", comments: 2, updated: "Mon")
        let r = OperatorReadiness(task: UUID(), verdict: .ready, reason: "Clear", column: "todo", ticket: stamp)
        XCTAssertFalse(r.isStale(column: "todo", ticket: stamp))
        XCTAssertTrue(r.isStale(column: "doing", ticket: stamp))
        XCTAssertTrue(r.isStale(column: "todo", ticket: TicketStamp(status: "New", comments: 3, updated: "Tue")))
        // No ticket read either time: only a move makes it stale.
        let local = OperatorReadiness(task: UUID(), verdict: .unclear, reason: "Vague", column: "todo", ticket: nil)
        XCTAssertFalse(local.isStale(column: "todo", ticket: nil))
        XCTAssertEqual(AppStore.ticketChange(from: stamp, to: TicketStamp(status: "Blocked", comments: 3, updated: "Tue")),
                       "status New → Blocked, 1 new comment")
    }

    /// A state file written before verdicts and scouts existed still loads, session and all.
    func testAnOlderStateFileStillLoads() throws {
        let session = AgentSession(name: "operator-1", repoName: "operator", agent: "claude", runner: "claude-code")
        var old = OperatorState()
        old.session = session
        var object = try JSONSerialization.jsonObject(with: BoardCoding.encoder.encode(old)) as! [String: Any]
        object.removeValue(forKey: "readiness")
        object.removeValue(forKey: "scouts")
        let loaded = try BoardCoding.decoder.decode(OperatorState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(loaded.session?.name, "operator-1")
        XCTAssertTrue(loaded.readiness.isEmpty)
        XCTAssertTrue(loaded.scouts.isEmpty)
    }

    func testVerdictsLastWhileTheTaskIsShared() {
        let kept = UUID(), gone = UUID()
        var state = OperatorState()
        state.readiness = [OperatorReadiness(task: kept, verdict: .ready, reason: "a", column: "todo"),
                           OperatorReadiness(task: gone, verdict: .blocked, reason: "b", column: "todo")]
        let pruned = state.pruned(columns: [kept: "doing"])
        XCTAssertEqual(pruned.readiness.map(\.task), [kept])
    }

    // MARK: Scouts

    func testScoutsStartReadOnly() throws {
        let claude = try AgentKind.claude.launchLine(home: "", account: "", prompt: "p", unattended: true, readOnly: true)
        XCTAssertTrue(claude.contains("claude --permission-mode plan \"$P\""))
        XCTAssertFalse(claude.contains("dangerously"))
        let codex = try AgentKind.codex.launchLine(home: "", account: "", prompt: "p", unattended: false, readOnly: true)
        XCTAssertTrue(codex.contains("codex --sandbox read-only \"$P\""))
        XCTAssertFalse(codex.contains("dangerously"))
        let yolo = try AgentKind.codex.launchLine(home: "", account: "", prompt: "p", unattended: false)
        XCTAssertTrue(yolo.contains("codex --dangerously-bypass-approvals-and-sandbox \"$P\""))
        XCTAssertTrue(CodexRunner.resumeLine(account: "").hasSuffix("--dangerously-bypass-approvals-and-sandbox"))
        let plain = try AgentKind.claude.launchLine(home: "", account: "", prompt: "p", unattended: false)
        XCTAssertTrue(plain.contains("claude \"$P\""))
    }

    func testTheScoutGetsTheTicketAndTheQuestionButNeverTheNotes() {
        var task = TaskItem(projectId: nil, ref: "unify#12", title: "Add the endpoint")
        task.noteList = [TaskNote(text: "PRIVATE-NOTE")]
        task.notes = "PRIVATE-NOTE"
        var detail = TicketDetail(kindLabel: "Issue", subject: "Add the endpoint", status: "open")
        detail.description = "We need /v2/things."
        let relations = [TicketRelation(kind: .blockedBy, ref: "unify#3", title: "Auth", status: "open", closed: false)]
        let prompt = OperatorScouts.prompt(task: task, project: nil, detail: detail, relations: relations,
                                           question: "Does /v2/things exist yet?")
        XCTAssertTrue(prompt.contains("We need /v2/things."))
        XCTAssertTrue(prompt.contains("Does /v2/things exist yet?"))
        XCTAssertTrue(prompt.contains("blockedBy unify#3 “Auth” (open)"))
        XCTAssertTrue(prompt.contains("VERDICT:"))
        XCTAssertFalse(prompt.contains("PRIVATE-NOTE"))
    }

    func testTheNewsCarriesTheScoutsClosingLines() {
        let answer = "The endpoint is missing.\n\n**VERDICT:** READY\nBLOCKER: none\nSIZE: small, one route"
        XCTAssertEqual(OperatorScouts.gist(answer), "VERDICT: READY · BLOCKER: none · SIZE: small, one route")
        XCTAssertEqual(OperatorScouts.gist("Short answer."), "Short answer.")
    }

    /// A scout's worktree must never be taken for the task's own work.
    func testAScoutsNameMentionsNoTicket() {
        let name = OperatorScouts.sessionName()
        XCTAssertTrue(name.hasPrefix("scout-"))
        XCTAssertEqual(name.count, 14)
    }
}
