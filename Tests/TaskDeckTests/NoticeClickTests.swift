import XCTest
@testable import TaskDeck

final class NoticeClickTests: XCTestCase {
    private func pullRequest(checks: String? = nil, conflict: Bool? = nil, waiting: Int? = nil) -> TaskPullRequest {
        var pr = TaskPullRequest(slug: "acme/backend", number: 7)
        pr.state = "open"
        pr.checks = checks
        pr.conflict = conflict
        pr.waiting = waiting
        return pr
    }

    func testTheOperatorsNoticesGoWhereTheyAreDealtWith() {
        XCTAssertEqual(Notifier.OperatorNotice.escalate.opens, [.session, .task, .operator])
        XCTAssertEqual(Notifier.OperatorNotice.mergeable.opens.first, .link, "to merge it")
        XCTAssertEqual(Notifier.OperatorNotice.answered.opens.first, .session)
        XCTAssertEqual(Notifier.OperatorNotice.failed.opens.first, .session)
    }

    func testPullRequestNewsGoesToTheSessionOnceItIsTheSessionsWork() {
        XCTAssertEqual(PullRequestAsk.checks.opens(asked: false).first, .link)
        XCTAssertEqual(PullRequestAsk.checks.opens(asked: true).first, .session)
        XCTAssertEqual(PullRequestAsk.feedback.opens(asked: false).first, .link)
        XCTAssertEqual(PullRequestAsk.feedback.opens(asked: true).first, .session)
        for asked in [false, true] {
            XCTAssertEqual(PullRequestAsk.conflict.opens(asked: asked).first, .session)
            XCTAssertEqual(PullRequestAsk.approved.opens(asked: asked).first, .link)
            XCTAssertEqual(PullRequestAsk.merged.opens(asked: asked).first, .task)
        }
    }

    func testTheBellsRowOpensTheSessionOnlyWhenAllOfItIsDealtWithThere() {
        let conflict = pullRequest(conflict: true), both = pullRequest(conflict: true, waiting: 1)
        XCTAssertEqual(PullRequestAsk.opens(conflict) { _ in false }.first, .session)
        XCTAssertEqual(PullRequestAsk.opens(both) { _ in false }.first, .link, "there is a review to read")
        XCTAssertEqual(PullRequestAsk.opens(both) { _ in true }.first, .session)
    }

    func testFailedChecksOpenTheChecksTab() {
        let checks = pullRequest(checks: "failing")
        XCTAssertEqual(checks.page(for: PullRequestAsk.fitting(checks))?.absoluteString, "https://github.com/acme/backend/pull/7/checks")
        let reviewed = pullRequest(checks: "failing", waiting: 2)
        XCTAssertEqual(reviewed.page(for: PullRequestAsk.fitting(reviewed)), reviewed.url)
    }

    func testABannerReadsBackWhatItWasSentWith() {
        let click = NoticeClick(targets: [.session, .link], task: UUID(), session: "claude-code:abc",
                                link: URL(string: "https://github.com/acme/backend/pull/7"), standup: UUID(), space: UUID())
        XCTAssertEqual(NoticeClick(info: click.info), click)
        // One that only brings the app forward stays so.
        XCTAssertEqual(NoticeClick(info: NoticeClick(targets: []).info).targets, [])
    }

    func testABannerFromBeforeTargetsWereSavedStillOpens() {
        let task = UUID()
        XCTAssertEqual(NoticeClick(info: ["reminderTask": task.uuidString, "reminder": UUID().uuidString]),
                       NoticeClick(targets: NoticeTarget.usual, task: task))
    }

    func testNamesFromANewerVersionAreLeftOut() {
        XCTAssertEqual(NoticeTarget.named(["somethingNew", "task"]), [.task])
        XCTAssertEqual(NoticeTarget.named(nil), NoticeTarget.usual)
    }
}
