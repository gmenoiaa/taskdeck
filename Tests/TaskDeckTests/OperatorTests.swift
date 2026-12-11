import XCTest
@testable import TaskDeck

final class OperatorTests: XCTestCase {
    private let ref = BoardTaskRef(id: UUID(), ref: "#1", title: "One")

    private func signal(column: String = "todo", sessions: [UUID: OperatorTaskSignal.Session] = [:],
                        prs: [String: OperatorTaskSignal.PullRequest] = [:]) -> OperatorTaskSignal {
        OperatorTaskSignal(ref: ref, column: column, sessions: sessions, pullRequests: prs)
    }

    func testNewTicketCommentsAfterAMergeAreNews() {
        var before = signal()
        before.comments = 2
        var after = before
        after.comments = 3
        XCTAssertEqual(kinds(before, after), [.ticketComment])
        // Before any merge the count is not followed, and the first count is no news.
        before.comments = nil
        XCTAssertEqual(kinds(before, after), [])
    }

    private func kinds(_ old: OperatorTaskSignal?, _ new: OperatorTaskSignal) -> [OperatorEvent.Kind] {
        OperatorEvents.changes(from: old.map { [ref.id: $0] } ?? [:], to: [ref.id: new], columnName: { $0 }).map(\.0)
    }

    func testANewTaskAndAMoveAreNews() {
        XCTAssertEqual(kinds(nil, signal()), [.taskAdded])
        XCTAssertEqual(kinds(signal(), signal(column: "review")), [.taskMoved])
        XCTAssertEqual(kinds(signal(), signal()), [])
    }

    func testAWorkingSessionThatStopsIsNews() {
        let id = UUID()
        let working = signal(sessions: [id: .init(name: "s", kind: .working, asks: false)])
        XCTAssertEqual(kinds(working, signal(sessions: [id: .init(name: "s", kind: .yourTurn, asks: true)])), [.sessionAsks])
        XCTAssertEqual(kinds(working, signal(sessions: [id: .init(name: "s", kind: .prOpen, asks: false)])), [.sessionStopped])
        // Going into monitoring is no stop, and one stopped all along is no news.
        XCTAssertEqual(kinds(working, signal(sessions: [id: .init(name: "s", kind: .monitoring, asks: false)])), [])
        let idle = signal(sessions: [id: .init(name: "s", kind: .idle, asks: false)])
        XCTAssertEqual(kinds(idle, idle), [])
        // A runner that stops answering says nothing about the session.
        XCTAssertEqual(kinds(working, signal(sessions: [id: .init(name: "s", kind: nil, asks: false)])), [])
    }

    func testPullRequestNews() {
        let open = OperatorTaskSignal.PullRequest(state: "open", checks: "pending", approved: false, waiting: 0, conflict: false, headSha: "a")
        var failing = open
        failing.checks = "failing"
        XCTAssertEqual(kinds(signal(prs: ["o/r#1": open]), signal(prs: ["o/r#1": failing])), [.checksFailed])
        // Failing again on a new push is news again; on the same commit it is not.
        var pushed = failing
        pushed.headSha = "b"
        XCTAssertEqual(kinds(signal(prs: ["o/r#1": failing]), signal(prs: ["o/r#1": pushed])), [.checksFailed])
        XCTAssertEqual(kinds(signal(prs: ["o/r#1": failing]), signal(prs: ["o/r#1": failing])), [])
        var reviewed = open
        reviewed.waiting = 2
        reviewed.approved = true
        XCTAssertEqual(Set(kinds(signal(prs: ["o/r#1": open]), signal(prs: ["o/r#1": reviewed]))), [.feedback, .approved])
        var merged = open
        merged.state = "merged"
        XCTAssertEqual(kinds(signal(prs: ["o/r#1": open]), signal(prs: ["o/r#1": merged])), [.merged])
    }

    func testCursorsBelongToOneRun() {
        let log = OperatorEventLog()
        XCTAssertEqual(log.cursor, "\(log.run):0")
        log.add(.taskAdded, task: ref, detail: "x")
        log.add(.taskMoved, task: ref, detail: "y")
        XCTAssertEqual(log.position(of: "\(log.run):1"), 1)
        XCTAssertEqual(log.events(after: 1).map(\.kind), [.taskMoved])
        XCTAssertNil(log.position(of: "other:1"))
        XCTAssertNil(log.position(of: nil))
        XCTAssertNil(log.position(of: "garbage"))
    }

    func testTheEventLogKeepsTheNewest() {
        let log = OperatorEventLog()
        for _ in 0..<(OperatorEventLog.kept + 10) { log.add(.queueFree, task: nil, detail: "") }
        XCTAssertEqual(log.events.count, OperatorEventLog.kept)
        XCTAssertEqual(log.events.last?.seq, OperatorEventLog.kept + 10)
    }

    func testSuggestionsLastWhileTheTaskStaysInItsColumn() {
        let stays = UUID(), moved = UUID(), gone = UUID()
        var state = OperatorState()
        state.suggestions = [OperatorSuggestion(task: stays, reason: "a", column: "todo"),
                             OperatorSuggestion(task: moved, reason: "b", column: "todo"),
                             OperatorSuggestion(task: gone, reason: "c", column: "todo")]
        state.dismissed = [stays.uuidString: "todo", moved.uuidString: "todo"]
        let pruned = state.pruned(columns: [stays: "todo", moved: "review"])
        XCTAssertEqual(pruned.suggestions.map(\.task), [stays])
        XCTAssertEqual(pruned.dismissed, [stays.uuidString: "todo"])
    }

    func testTheOperatorFolderAllowsOnlyItsScript() throws {
        let files = OperatorHome.files(executable: "/Applications/Task Deck's.app/Contents/MacOS/TaskDeck")
        XCTAssertEqual(files["CLAUDE.md"], files["AGENTS.md"])
        XCTAssertTrue(files["bin/taskdeck"]!.contains(#"exec '/Applications/Task Deck'\''s.app/Contents/MacOS/TaskDeck' board "$@""#))
        let settings = try JSONSerialization.jsonObject(with: Data(files[".claude/settings.json"]!.utf8)) as! [String: Any]
        let allow = (settings["permissions"] as! [String: Any])["allow"] as! [String]
        XCTAssertTrue(allow.allSatisfy { $0.contains("bin/taskdeck") })
        XCTAssertNil((settings["permissions"] as! [String: Any])["defaultMode"])
    }

    func testTheRunbookNamesEveryVerb() {
        for verb in BoardRequest.Verb.allCases {
            XCTAssertTrue(OperatorHome.runbook.contains("bin/taskdeck \(verb.rawValue)"), "\(verb.rawValue) is not in the runbook")
        }
    }
}
