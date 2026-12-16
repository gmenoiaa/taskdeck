import XCTest
@testable import TaskDeck

final class PullRequestStandingTests: XCTestCase {
    private func pr(_ change: (inout TaskPullRequest) -> Void = { _ in }) -> TaskPullRequest {
        var pr = TaskPullRequest(slug: "acme/shop", number: 7)
        pr.state = "open"
        pr.checkedAt = Date()
        change(&pr)
        return pr
    }

    private func run(_ name: String, _ conclusion: String?) -> [String: Any] {
        var node: [String: Any] = ["__typename": "CheckRun", "name": name, "status": conclusion == nil ? "IN_PROGRESS" : "COMPLETED"]
        node["conclusion"] = conclusion
        return node
    }

    private func report(_ runs: [[String: Any]] = [], items: [GitHub.PullRequestFeedback.Item] = []) -> GitHub.PullRequestReport {
        GitHub.PullRequestReport(
            detail: .init(number: 7, title: "", body: "", state: "open", draft: false, createdAt: nil, mergedAt: nil, closedAt: nil),
            feedback: .init(number: 7, state: "open", approved: false, changesRequested: false, items: items, answeredAt: nil),
            runs: .init(runs), conflict: false, headSha: nil)
    }

    private func item(_ author: String, _ kind: GitHub.PullRequestFeedback.Item.Kind, _ at: Double) -> GitHub.PullRequestFeedback.Item {
        .init(id: "\(at)", kind: kind, author: author, body: "", at: Date(timeIntervalSince1970: at))
    }

    func testReadyToMergeNeedsApprovalAndPassingChecks() {
        let ready = pr { $0.approved = true; $0.checks = "passing" }
        XCTAssertEqual(PullRequestStanding(ready).headline, "Pull request #7 is ready to merge")
        XCTAssertEqual(PullRequestStanding(pr { $0.approved = true }).headline, "Pull request #7 is approved")
        XCTAssertEqual(PullRequestStanding(pr { $0.checks = "passing" }).headline, "Pull request #7 waits for a review")
    }

    func testAnEndedOneHasNothingLeftToDecide() {
        let merged = PullRequestStanding(pr { $0.state = "merged"; $0.checks = "failing" })
        XCTAssertEqual(merged.headline, "Pull request #7 is merged")
        XCTAssertTrue(merged.lines.isEmpty)
    }

    func testNothingIsClaimedBeforeGitHubAnswered() {
        let fresh = PullRequestStanding(pr { $0.checkedAt = nil })
        XCTAssertEqual(fresh.headline, "Pull request #7 is open")
        XCTAssertTrue(fresh.lines.isEmpty)
    }

    func testTheFreshAnswerNamesTheFailedChecks() {
        let failing = pr { $0.checks = "failing" }
        XCTAssertEqual(PullRequestStanding(failing).lines[1], .init(mood: .bad, text: "Checks failed"))
        let named = PullRequestStanding(failing, report: report([run("lint", "FAILURE"), run("test", "SUCCESS"), run("e2e", "TIMED_OUT")]))
        XCTAssertEqual(named.lines[1], .init(mood: .bad, text: "Checks failed: lint and e2e"))
    }

    /// The background round can move the saved state on while the popover keeps its own answer.
    func testNamesOfAnOlderAnswerAreLeftOut() {
        let passing = pr { $0.checks = "passing" }
        XCTAssertEqual(PullRequestStanding(passing, report: report([run("lint", "FAILURE")])).lines[1],
                       .init(mood: .good, text: "Checks passing"))
    }

    func testOnlyAReviewersLastVerdictIsNamed() {
        let approved = pr { $0.approved = true }
        let items = [item("anna", .changesRequested, 1), item("ben", .approved, 2), item("anna", .approved, 3), item("cy", .comment, 4)]
        XCTAssertEqual(PullRequestStanding(approved, report: report(items: items)).lines[0],
                       .init(mood: .good, text: "Approved by anna and ben"))
    }

    func testCheckRunsCountEachNameOnceAndSkipCancelled() {
        let runs = GitHub.CheckRuns([run("a", "FAILURE"), run("a", "FAILURE"), run("b", "SUCCESS"), run("c", "CANCELLED"),
                                     run("d", nil), run("e", "ACTION_REQUIRED"),
                                     ["__typename": "StatusContext", "context": "f", "state": "SUCCESS"]])
        XCTAssertEqual(runs.failed, ["a"])
        XCTAssertEqual(runs.unfinished, ["d", "e"])
        XCTAssertEqual(runs.passed, ["b", "f"])
        XCTAssertEqual(runs.state, "failing")
        XCTAssertNil(GitHub.CheckRuns([]).state)
        // Nothing failed and nothing runs: as before, that passes.
        XCTAssertEqual(GitHub.CheckRuns([run("c", "CANCELLED")]).state, "passing")
    }

    private func thread(resolved: Bool = false, by authors: [String], bot: Bool = false, at: String = "2026-01-01T10:00:00Z") -> [String: Any] {
        func comment(_ author: String) -> [String: Any] {
            ["id": UUID().uuidString, "body": "Look", "createdAt": at, "author": ["__typename": bot ? "Bot" : "User", "login": author]]
        }
        return ["isResolved": resolved, "start": ["nodes": [comment(authors.first!)]], "comments": ["nodes": [comment(authors.last!)]]]
    }

    /// Read from GitHub's answer and saved, as `refreshPullRequestStatuses` does.
    private func saved(_ threads: [[String: Any]]) throws -> TaskPullRequest {
        let answer: [String: Any] = [
            "number": 7, "state": "OPEN", "reviewDecision": "REVIEW_REQUIRED", "author": ["login": "me"],
            "commits": ["nodes": [["commit": ["oid": "a", "committedDate": "2026-01-01T12:00:00Z"]]]],
            "reviewThreads": ["nodes": threads],
        ]
        var pr = TaskPullRequest(slug: "acme/shop", number: 7)
        pr.take(try XCTUnwrap(GitHub.pullRequestReport(from: answer, number: 7, mine: ["me"])))
        return pr
    }

    func testAnUnresolvedThreadStandsAfterAPushAndFromABot() throws {
        let pr = try saved([thread(by: ["review-app"], bot: true), thread(by: ["anna"]), thread(by: ["anna", "me"]),
                            thread(resolved: true, by: ["anna"]), thread(by: ["me"])])
        XCTAssertEqual(pr.unresolved, 3, "not the resolved one, nor the developer's own remark")
        XCTAssertEqual(pr.waiting, 0)
        let standing = PullRequestStanding(pr)
        XCTAssertEqual(standing.headline, "Pull request #7 has 3 unresolved comments")
        XCTAssertEqual(standing.lines[1], .init(mood: .waiting, text: "3 unresolved comments"))
        XCTAssertEqual(PullRequestGroup.of(pr), .attention)
        XCTAssertEqual(PullRequestAsk.fitting(pr), [.feedback])
    }

    func testANewCommentInAThreadIsCountedOnce() throws {
        let pr = try saved([thread(by: ["anna"], at: "2026-01-01T13:00:00Z")])
        XCTAssertEqual(pr.attention, "1 unresolved comment")
    }

    func testResolvedThreadsAskForNothing() throws {
        let pr = try saved([thread(resolved: true, by: ["anna"], at: "2026-01-01T13:00:00Z")])
        XCTAssertNil(pr.attention)
        XCTAssertEqual(PullRequestStanding(pr).headline, "Pull request #7 waits for a review")
    }

    func testLongListsAreCut() {
        XCTAssertEqual(PullRequestStanding.list(["a", "b", "c", "d"]), "a, b, c and d")
        XCTAssertEqual(PullRequestStanding.list(["a", "b", "c", "d", "e"]), "a, b, c and 2 more")
    }
}
