import XCTest
@testable import TaskDeck

final class CardPullRequestsTests: XCTestCase {
    /// Higher numbers are newer, as on GitHub.
    private func pr(_ number: Int, _ state: String) -> TaskPullRequest {
        var pr = TaskPullRequest(slug: "acme/shop", number: number)
        pr.state = state
        pr.createdAt = Date(timeIntervalSince1970: Double(number) * 1000)
        return pr
    }

    private func task(_ prs: [TaskPullRequest]) -> TaskItem {
        var task = TaskItem(title: "Sync products")
        task.pullRequests = prs
        return task
    }

    /// The case that made the card look finished: a newer merged one over an older open one.
    func testAnOpenOneIsShownBeforeANewerMergedOne() {
        let card = task([pr(1, "open"), pr(2, "merged")]).cardPullRequests
        XCTAssertEqual(card.shown.map(\.number), [1])
        XCTAssertEqual(card.rest.map(\.number), [2])
        XCTAssertEqual(task([pr(1, "open"), pr(2, "merged")]).headlinePullRequest?.number, 1)
    }

    func testEveryOpenOneIsShownNewestFirst() {
        let card = task([pr(1, "open"), pr(2, "merged"), pr(3, "open")]).cardPullRequests
        XCTAssertEqual(card.shown.map(\.number), [3, 1])
        XCTAssertEqual(TaskPullRequest.countLabel(card.rest), "+1 merged")
    }

    func testWithNoneOpenTheNewestStandsForTheRest() {
        let card = task([pr(1, "merged"), pr(2, "closed"), pr(3, "merged")]).cardPullRequests
        XCTAssertEqual(card.shown.map(\.number), [3])
        XCTAssertEqual(TaskPullRequest.countLabel(card.rest), "+2 more")
    }

    func testOpenOnesPastTheLimitAreCounted() {
        let card = task((1...5).map { pr($0, "open") }).cardPullRequests
        XCTAssertEqual(card.shown.map(\.number), [5, 4, 3])
        XCTAssertEqual(TaskPullRequest.countLabel(card.rest), "+2 more")
    }

    func testOneTakenOffTheListIsNeitherShownNorCounted() {
        var hidden = pr(2, "open")
        hidden.hidden = true
        let card = task([pr(1, "merged"), hidden]).cardPullRequests
        XCTAssertEqual(card.shown.map(\.number), [1])
        XCTAssertTrue(card.rest.isEmpty)
    }
}
