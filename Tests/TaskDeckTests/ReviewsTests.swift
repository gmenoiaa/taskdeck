import XCTest
@testable import TaskDeck

final class ReviewsTests: XCTestCase {
    private let link = "https://github.com/acme/shop/pull/12"
    private var pullRequest: CodeReview.PullRequest { CodeReview.PullRequest(slug: "acme/shop", number: 12) }

    private func review(_ title: String = "Review: Faster cart", ended: String? = nil, archived: Bool = false,
                        url: String? = nil, at: TimeInterval = 0) -> TaskItem {
        var task = TaskItem(ref: "shop#12", title: title, url: url ?? link, status: "doing")
        task.review = true
        task.reviewEnded = ended
        task.archived = archived
        task.createdAt = Date(timeIntervalSince1970: at)
        return task
    }

    private func request(_ number: Int = 12) -> ReviewRequest {
        ReviewRequest(slug: "Acme/Shop", number: number, title: "Faster cart", author: "ana", account: "me", direct: true)
    }

    private func session(_ worktree: String) -> AgentSession {
        AgentSession(worktreeId: worktree, name: "review-shop-12", repoName: "shop", agent: "claude", runner: "claude-code")
    }

    func testARequestWithNoReviewIsAskedAndAStartedOneIsListedOnce() {
        let entries = Reviews.entries(tasks: [review()], requests: [request(), request(13)], spaces: [])
        XCTAssertEqual(entries.map(\.group), [.underWay, .asked])
        XCTAssertEqual(entries.map(\.pullRequest.number), [12, 13])
        // The started one still knows it was asked for.
        XCTAssertNotNil(entries[0].request)
        XCTAssertNil(entries[1].task)
    }

    func testAnEndedReviewIsFinishedAndACleanedUpOneIsGone() {
        let tasks = [review(ended: Reviews.merged, at: 2), review(ended: Reviews.done, url: "https://github.com/acme/shop/pull/14", at: 1),
                     review(archived: true, url: "https://github.com/acme/shop/pull/15")]
        let entries = Reviews.entries(tasks: tasks, requests: [], spaces: [])
        XCTAssertEqual(entries.map(\.group), [.finished, .finished])
        XCTAssertEqual(entries.map(\.pullRequest.number), [12, 14])
    }

    func testOrdinaryTasksAreNotReviews() {
        let card = TaskItem(ref: "shop#12", title: "Review: Faster cart", url: link, status: "doing")
        XCTAssertTrue(Reviews.entries(tasks: [card], requests: [], spaces: []).isEmpty)
    }

    func testTheListShowsThePullRequestsOwnTitle() {
        XCTAssertEqual(Reviews.title(of: review()), "Faster cart")
        XCTAssertEqual(Reviews.title(of: review("Review shop#12: Faster cart")), "Faster cart")
        XCTAssertEqual(Reviews.title(of: review("Review: shop#12")), "")
        XCTAssertEqual(Reviews.title(of: review("Reviewer names in the footer")), "Reviewer names in the footer")
    }

    func testOnlyACardTheSheetMadeIsConverted() {
        var card = TaskItem(title: "Review: Faster cart", url: link, status: "doing")
        XCTAssertTrue(Reviews.isOldCard(card))
        // Turned back into a card by the user.
        card.review = false
        XCTAssertFalse(Reviews.isOldCard(card))
        XCTAssertFalse(Reviews.isOldCard(TaskItem(title: "Faster cart", url: link, status: "doing")))
        XCTAssertFalse(Reviews.isOldCard(TaskItem(title: "Review the cart", url: "https://github.com/acme/shop/issues/12", status: "doing")))
    }

    func testCleanUpRemovesWhatIsLeftAndOnlyArchivesWithNothingLeft() {
        let id = UUID()
        let (a, b) = (session("claude-code:a"), session("claude-code:b"))
        XCTAssertEqual(Reviews.cleanup(task: id, live: [], removable: [], busy: false), .archive)
        XCTAssertEqual(Reviews.cleanup(task: id, live: [a, b], removable: [a, b], busy: false),
                       .remove([TaskWorktree(taskId: id, session: a), TaskWorktree(taskId: id, session: b)]))
    }

    func testCleanUpWaitsWhileASessionWorksOrItsRunnerIsSilent() {
        let id = UUID()
        let (a, b) = (session("claude-code:a"), session("claude-code:b"))
        guard case .wait(let busy) = Reviews.cleanup(task: id, live: [a, b], removable: [a], busy: true) else { return XCTFail("removed a busy one") }
        XCTAssertTrue(busy.contains("Stop"))
        guard case .wait(let silent) = Reviews.cleanup(task: id, live: [a], removable: [], busy: false) else { return XCTFail("removed unseen") }
        XCTAssertTrue(silent.contains("runner"))
    }

    func testAFinishedReviewsWorktreeIsOfferedForCleanupAndOneUnderWayIsKept() {
        let s = session("claude-code:a")
        XCTAssertNil(CleanupReason.of(s, in: review(), status: .idle, doneColumns: ["doing"]))
        XCTAssertEqual(CleanupReason.of(s, in: review(ended: Reviews.merged), status: .idle, doneColumns: []), .review)
        XCTAssertEqual(CleanupReason.of(s, in: review(archived: true), status: .idle, doneColumns: []), .archived)
    }

    func testAnOlderFileLoadsWithNoReviewMark() throws {
        // A task that is no review saves neither field, so its file is what an older build wrote.
        let saved = try JSONEncoder().encode(TaskItem(title: "T", status: "todo"))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        XCTAssertNil(fields["review"])
        XCTAssertNil(fields["reviewEnded"])
        let task = try JSONDecoder().decode(TaskItem.self, from: saved)
        XCTAssertFalse(task.isReview)
        XCTAssertNil(task.reviewEnded)
    }
}
