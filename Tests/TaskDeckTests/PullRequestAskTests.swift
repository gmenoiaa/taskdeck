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

    func testAnApprovalIsItsOwnAsk() {
        XCTAssertEqual(PullRequestAsk.fitting(pr { $0.approved = true }), [.approved])
        XCTAssertEqual(PullRequestAsk.fitting(pr { $0.approved = true; $0.waiting = 1 }), [.feedback, .approved])
    }

    func testTheUsersOwnMessageIsSent() {
        let ask = PullRequestAsk.merged
        XCTAssertEqual(ask.message(slug: "acme/shop", number: 12, custom: "  "), ask.message(slug: "acme/shop", number: 12))
        XCTAssertEqual(ask.message(slug: "acme/shop", number: 12, custom: "#{number} is in.\nClose the ticket."),
                       "#12 is in. Close the ticket.")
        XCTAssertEqual(ask.message(slug: "acme/shop", number: 12, custom: "See {url}"), "See https://github.com/acme/shop/pull/12")
        // One that names no pull request still tells the session which.
        XCTAssertEqual(ask.message(slug: "acme/shop", number: 12, custom: "Close the ticket."),
                       "Close the ticket. Pull request: https://github.com/acme/shop/pull/12")
    }

    /// SonarQube's issues are in no review, so a message about reviews alone leaves them out.
    func testTheReviewMessageNamesOpenSonarIssues() {
        let ask = PullRequestAsk.feedback
        let plain = ask.message(slug: "acme/shop", number: 12)
        XCTAssertEqual(ask.message(for: pr { $0.waiting = 1; $0.sonarIssues = 0 }), plain)

        let only = ask.message(for: pr { $0.sonarIssues = 1 }, custom: "Read the reviews of {url}")
        XCTAssertTrue(only.hasPrefix("Pull request #12 (https://github.com/acme/shop/pull/12) has 1 open SonarQube issue"), only)
        XCTAssertFalse(only.contains("review"), "there is none to read")

        let news = ask.message(for: pr { $0.sonarIssues = 1 }, news: true)
        XCTAssertTrue(news.hasPrefix(plain + " It also has 1 open SonarQube issue"), news)

        for reviewed in [pr { $0.waiting = 1; $0.sonarIssues = 3 }, pr { $0.unresolved = 1; $0.sonarIssues = 3 },
                         pr { $0.changesRequested = true; $0.sonarIssues = 3 }] {
            XCTAssertTrue(ask.message(for: reviewed).hasPrefix(plain + " It also has 3 open SonarQube issues"))
        }
        let own = ask.message(for: pr { $0.waiting = 1; $0.sonarIssues = 3 }, custom: "See {url}.")
        XCTAssertTrue(own.hasPrefix("See https://github.com/acme/shop/pull/12. It also has 3 open SonarQube issues"), own)
        XCTAssertFalse(own.contains("\n"))

        let failing = pr { $0.checks = "failing"; $0.sonarIssues = 3 }
        XCTAssertEqual(PullRequestAsk.checks.message(for: failing), PullRequestAsk.checks.message(slug: "acme/shop", number: 12))
    }

    /// A task with no ticket yet has only its own description to give the agent.
    func testATaskWithNoTicketGivesItsOwnDescription() {
        var task = TaskItem(title: "Plan downgrade fails")
        task.draft = "PATCH answers 422."
        XCTAssertEqual(Sessions.localTicket(task), ["Title: Plan downgrade fails", "Description:\nPATCH answers 422."])
        task.ref = "123"
        XCTAssertEqual(Sessions.localTicket(task), ["Ticket: #123", "Title: Plan downgrade fails"])
    }

    func testAutomaticAskWaitsForASessionThatTakesText() {
        let now = Date()
        func held(_ status: SessionStatus?, _ earlier: [Date] = []) -> Bool {
            AppStore.autoAskHeld(status: status, earlier: earlier, now: now) != nil
        }
        XCTAssertFalse(held(SessionStatus(kind: .yourTurn, takesReply: true)))
        XCTAssertFalse(held(SessionStatus(kind: .working)))
        // Unknown, at a prompt, or stopped where typed text would pick an option.
        XCTAssertTrue(held(nil))
        XCTAssertTrue(held(SessionStatus(kind: .yourTurn, ask: "Allow Bash?", takesReply: true)))
        XCTAssertTrue(held(SessionStatus(kind: .yourTurn)))
    }

    /// The user's own words go to a session at work too, never to one where they would pick an option.
    func testAMessageIsNeverTypedAtAChoice() {
        XCTAssertFalse(AppStore.waitsOnChoice(SessionStatus(kind: .working)))
        XCTAssertFalse(AppStore.waitsOnChoice(SessionStatus(kind: .yourTurn, takesReply: true)))
        XCTAssertTrue(AppStore.waitsOnChoice(SessionStatus(kind: .yourTurn)))
        XCTAssertTrue(AppStore.waitsOnChoice(SessionStatus(kind: .yourTurn, ask: "Allow Bash?", takesReply: true)))
    }

    func testAutomaticAskStopsAfterTheLimit() {
        let now = Date()
        let ready = SessionStatus(kind: .yourTurn, takesReply: true)
        let recent = (1...AppStore.autoAskLimit).map { now.addingTimeInterval(-600 * Double($0)) }
        XCTAssertNotNil(AppStore.autoAskHeld(status: ready, earlier: recent, now: now))
        XCTAssertNil(AppStore.autoAskHeld(status: ready, earlier: Array(recent.dropLast()), now: now))
        // Old ones no longer count.
        let old = recent.map { $0.addingTimeInterval(-AppStore.autoAskWindow) }
        XCTAssertNil(AppStore.autoAskHeld(status: ready, earlier: old, now: now))
    }

    func testAutomaticAsksAreOffUntilTurnedOn() throws {
        let settings = try JSONDecoder().decode(NotificationSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(PullRequestAsk.allCases.contains(where: settings.autoAsks))
        var on = settings
        on.autoAskChecks = true
        XCTAssertEqual(PullRequestAsk.allCases.filter(on.autoAsks), [.checks])
    }
}
