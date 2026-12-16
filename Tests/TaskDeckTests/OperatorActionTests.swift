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
        pr.unresolved = 1
        XCTAssertEqual(OperatorActions.mergeBlockers(pr), ["it has 1 unresolved comment"])
        pr = green()
        pr.sonarIssues = 3
        XCTAssertEqual(OperatorActions.mergeBlockers(pr), ["it has 3 open SonarQube issues"])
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

    func testAnsweringSessionsNeedsWorkAndTheSwitch() {
        var space = Project(name: "S")
        space.operatorAnswersSessions = true
        space.operatorLevel = OperatorLevel.act.rawValue
        XCTAssertFalse(space.operatorMayAnswer)
        space.operatorLevel = OperatorLevel.work.rawValue
        XCTAssertTrue(space.operatorMayAnswer)
        space.operatorAnswersSessions = nil
        XCTAssertFalse(space.operatorMayAnswer)
    }

    func testTheRunbookKeepsDecisionsForTheUser() {
        let text = OperatorHome.runbook
        XCTAssertTrue(text.contains("bin/taskdeck reply"))
        XCTAssertTrue(text.contains("Never decide for the user"))
        XCTAssertTrue(text.contains("permission or a list of choices"))
    }

    func testOperatorNoticesOfferOnlyButtonsThatDoSomething() {
        typealias B = Notifier.OperatorButtons
        XCTAssertEqual(B.actions(.escalate, task: true, link: true), [.reply, .openTask, .openOperator])
        XCTAssertEqual(B.actions(.escalate, task: false, link: false), [.reply, .openOperator])
        XCTAssertEqual(B.actions(.mergeable, task: true, link: true), [.openLink, .openTask, .reply])
        XCTAssertEqual(B.actions(.failed, task: true, link: false), [.openTask, .reply])
        XCTAssertEqual(B.actions(.answered, task: true, link: false), [.openSession, .reply, .stopAnswering])
        XCTAssertEqual(B.actions(.escalate, task: true, link: true, session: true), [.reply, .openSession, .openTask, .openOperator])
        XCTAssertEqual(B.actions(.mergeable, task: true, link: true, session: true), [.openLink, .openSession, .openTask, .reply])
        XCTAssertNotEqual(B.category(.escalate, task: true, link: true, session: true), B.category(.escalate, task: true, link: true))
        // One category per combination, each named apart; an answer always has its session.
        XCTAssertEqual(Set(B.categories.map(\.identifier)).count, (Notifier.OperatorNotice.allCases.count - 1) * 8 + 4)
    }

    func testTheRunbookSaysWhatTheUserSays() {
        XCTAssertTrue(OperatorHome.runbook.contains("`userSays`"))
    }

    func testANoticeLinkFindsItsTask() {
        let apideck = UUID(), slate = UUID()
        var web = TaskItem(projectId: apideck, title: "Web")
        web.pullRequests = [TaskPullRequest(slug: "Acme/Web", number: 12)]
        var shop = TaskItem(projectId: slate, title: "Shop")
        shop.url = "https://slate.atlassian.net/browse/SHOP-4"
        let tasks = [web, shop]
        let find = { NoticeLinks.task(for: URL(string: $0)!, among: tasks)?.projectId }
        XCTAssertEqual(find("https://github.com/acme/web/pull/12"), apideck)
        XCTAssertEqual(find("https://github.com/acme/web/pull/12#issuecomment-1"), apideck)
        XCTAssertEqual(find("https://github.com/acme/web/pull/12/files"), apideck)
        XCTAssertNil(find("https://github.com/acme/web/pull/120"))
        XCTAssertEqual(find("https://slate.atlassian.net/browse/SHOP-4?focusedCommentId=9"), slate)
    }

    func testOfferedAnswersComeFirstAndOnlyAsWords() {
        let category = Notifier.OperatorButtons.choiceCategory(.escalate, choices: ["Merge it", "Wait"], task: true, link: false)
        XCTAssertTrue(category.identifier.hasPrefix(Notifier.OperatorButtons.choicePrefix))
        XCTAssertEqual(category.actions.map(\.title), ["Merge it", "Wait", "Reply to Operator…", "Open Task", "Open Operator"])
        XCTAssertEqual(OperatorChoices.picked("Wait", question: "Merge #4?"), "Picked “Wait” on your notification: Merge #4?")
        XCTAssertTrue(OperatorHome.runbook.contains("--option"))
    }

    func testANoticeOpensTheSessionOfItsPullRequest() {
        func session(_ name: String, _ repo: String, _ kind: SessionStatus.Kind,
                     pr: String? = nil) -> (session: AgentSession, status: SessionStatus?) {
            (AgentSession(name: name, repoName: repo, agent: "claude"),
             SessionStatus(kind: kind, prURL: pr.flatMap(URL.init(string:))))
        }
        let all = [session("owner", "backend", .prOpen, pr: "https://github.com/acme/backend/pull/7"),
                   session("backend", "backend", .idle),
                   session("website", "website", .yourTurn),
                   session("newest", "docs", .idle)]
        func picked(_ link: String?) -> String? {
            AppStore.noticeSession(among: all, link: link.flatMap(URL.init(string:)))?.name
        }
        XCTAssertEqual(picked("https://github.com/acme/backend/pull/7"), "owner")
        XCTAssertEqual(picked("https://github.com/acme/backend/pull/8"), "backend", "the repository's, not the one waiting elsewhere")
        XCTAssertEqual(picked("https://tracker.example/issues/12"), "website", "a ticket's link names no repository")
        XCTAssertEqual(picked(nil), "website")
        XCTAssertNil(AppStore.noticeSession(among: [], link: nil))
    }

    func testAKeptNoticeWaitsUntilAnsweredOrPutAway() throws {
        var notice = OperatorNoticeRecord(kind: "escalate", title: "The operator needs you", body: "Split it?")
        XCTAssertTrue(notice.open)
        notice.answer = "Split it"
        XCTAssertFalse(notice.open)
        let merge = OperatorNoticeRecord(kind: "mergeable", title: "Ready to merge", body: "#4")
        XCTAssertFalse(merge.open, "a notice that asks nothing does not wait")
        var asking = merge
        asking.choices = ["Merge it", "Wait"]
        XCTAssertTrue(asking.open)
        asking.dismissed = true
        XCTAssertFalse(asking.open)
        XCTAssertEqual(asking.buttons?.record, asking.id)

        // A state file from before notices were kept still loads.
        let old = try BoardCoding.decoder.decode(OperatorState.self, from: Data(#"{"suggestions":[]}"#.utf8))
        XCTAssertTrue(old.notices.isEmpty)
    }
}
