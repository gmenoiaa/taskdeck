import XCTest
@testable import TaskDeck

final class OperatorActionTests: XCTestCase {
    private func green() -> TaskPullRequest {
        var pr = TaskPullRequest(slug: "o/web", number: 4)
        pr.state = "open"
        pr.draft = false
        pr.checks = "passing"
        pr.approved = true
        pr.changesRequested = false
        pr.conflict = false
        pr.waiting = 0
        return pr
    }

    func testOnlyAGreenApprovedPullRequestIsReadyToMerge() {
        XCTAssertEqual(OperatorActions.mergeBlockers(green()), [])
        var pr = green()
        pr.checks = "pending"
        pr.approved = false
        pr.waiting = 2
        XCTAssertEqual(OperatorActions.mergeBlockers(pr),
                       ["its checks are pending", "it is not approved", "2 reviews or comments wait for an answer"])
        pr = green()
        pr.state = "merged"
        XCTAssertEqual(OperatorActions.mergeBlockers(pr), ["it is merged"])
        pr = green()
        pr.draft = true
        pr.conflict = true
        pr.changesRequested = true
        XCTAssertEqual(OperatorActions.mergeBlockers(pr).count, 3)
    }

    func testTheQueueBudgetCountsToday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let dates = [now.addingTimeInterval(-60), now.addingTimeInterval(-3600), now.addingTimeInterval(-3 * 86400)]
        XCTAssertEqual(OperatorActions.queuedToday(dates, now: now, calendar: calendar), 2)
    }

    func testEscalationsDoNotNag() {
        let task = UUID()
        let now = Date()
        XCTAssertNil(OperatorActions.escalationHeld(task: task, earlier: [], now: now))
        XCTAssertNotNil(OperatorActions.escalationHeld(task: task, earlier: [OperatorEscalation(task: task, at: now.addingTimeInterval(-600))], now: now))
        XCTAssertNil(OperatorActions.escalationHeld(task: task, earlier: [OperatorEscalation(task: task, at: now.addingTimeInterval(-3600))], now: now))
        let many = (0..<OperatorActions.escalationsPerHour).map { OperatorEscalation(task: UUID(), at: now.addingTimeInterval(TimeInterval(-60 * $0))) }
        XCTAssertNotNil(OperatorActions.escalationHeld(task: task, earlier: many, now: now))
    }

    /// What `ask` types into a session is the banner button's fixed text, with nothing from GitHub.
    func testTheAskIsTheFixedMessage() {
        let text = PullRequestAsk.checks.message(slug: "o/web", number: 4)
        XCTAssertEqual(text, "Checks failed on pull request #4 (https://github.com/o/web/pull/4). Find out what failed, fix it and push.")
        XCTAssertEqual(PullRequestAsk.fitting(green()), [.approved])
    }

    func testReadsAPullRequestForTheOperator() {
        let raw: [String: Any] = [
            "number": 4, "title": "Fix", "state": "OPEN", "isDraft": false, "mergeable": "MERGEABLE",
            "reviewDecision": "CHANGES_REQUESTED", "headRefName": "web-4",
            "commits": ["nodes": [["commit": ["statusCheckRollup": ["contexts": ["nodes": [
                ["__typename": "CheckRun", "name": "test", "status": "COMPLETED", "conclusion": "FAILURE"],
                ["__typename": "CheckRun", "name": "lint", "status": "IN_PROGRESS"],
                ["__typename": "CheckRun", "name": "test", "status": "COMPLETED", "conclusion": "SUCCESS"],
                ["__typename": "StatusContext", "context": "ci/legacy", "state": "SUCCESS"],
            ]]]]]]],
            "reviews": ["nodes": [
                ["state": "CHANGES_REQUESTED", "body": "Rename it", "submittedAt": "2026-12-11T10:00:00Z", "author": ["login": "ana"]],
                ["state": "COMMENTED", "body": "", "author": ["login": "ana"]],
            ]],
            "comments": ["nodes": [["body": "Ping", "createdAt": "2026-12-11T11:00:00Z", "author": ["login": "bo"]]]],
            "reviewThreads": ["nodes": [
                ["isResolved": false, "path": "a.swift", "line": 3, "comments": ["nodes": [["body": "Why?", "author": ["login": "ana"]]]]],
                ["isResolved": true, "path": "b.swift", "comments": ["nodes": [["body": "Done", "author": ["login": "ana"]]]]],
            ]],
        ]
        let d = BoardPullRequestDetail.parse(raw, slug: "o/web")
        XCTAssertEqual(d?.state, "open")
        XCTAssertEqual(d?.checks, [.init(name: "test", state: "failing"), .init(name: "lint", state: "pending")])
        XCTAssertEqual(d?.passingChecks, 1)
        XCTAssertEqual(d?.reviews.count, 1)
        XCTAssertEqual(d?.comments.first?.author, "bo")
        XCTAssertEqual(d?.openThreads.map(\.path), ["a.swift"])
        XCTAssertEqual(d?.url, "https://github.com/o/web/pull/4")
    }

    func testAWorkLevelUnknownToAnOlderBuildIsOff() {
        var project = Project(name: "S")
        project.operatorLevel = "work"
        XCTAssertTrue(project.operatorAccess.runsWork)
        XCTAssertTrue(project.operatorAccess.movesCards)
        project.operatorLevel = "someday"
        XCTAssertEqual(project.operatorAccess, .off)
        XCTAssertFalse(OperatorLevel.act.runsWork)
    }
}
