import XCTest
@testable import TaskDeck

final class PullRequestAskTests: XCTestCase {
    private func pr(_ change: (inout TaskPullRequest) -> Void) -> TaskPullRequest {
        var pr = TaskPullRequest(slug: "acme/shop", number: 12)
        pr.state = "open"
        change(&pr)
        return pr
    }

    func testOnlyWhatIsWrongIsOffered() {
        XCTAssertEqual(PullRequestAsk.fitting(pr { _ in }), [])
        XCTAssertEqual(PullRequestAsk.fitting(pr { $0.conflict = true; $0.checks = "failing" }), [.conflict, .checks])
        XCTAssertEqual(PullRequestAsk.fitting(pr { $0.waiting = 2; $0.checks = "passing" }), [.feedback])
    }

    func testNothingIsOfferedOnceItEnded() {
        XCTAssertEqual(PullRequestAsk.fitting(pr { $0.state = "merged"; $0.conflict = true }), [])
    }

    /// The runner types the message and presses Enter once, so it has to be one line.
    func testMessagesAreOneLineAndNameThePullRequest() {
        for ask in PullRequestAsk.allCases {
            let text = ask.message(slug: "acme/shop", number: 12)
            XCTAssertFalse(text.contains("\n"))
            XCTAssertTrue(text.contains("https://github.com/acme/shop/pull/12"))
        }
    }

    /// A task with no ticket yet has only its own description to give the agent.
    func testATaskWithNoTicketGivesItsOwnDescription() {
        var task = TaskItem(title: "Plan downgrade fails")
        task.draft = "PATCH answers 422."
        XCTAssertEqual(Sessions.localTicket(task), ["Title: Plan downgrade fails", "Description:\nPATCH answers 422."])
        task.ref = "123"
        XCTAssertEqual(Sessions.localTicket(task), ["Ticket: #123", "Title: Plan downgrade fails"])
    }
}
