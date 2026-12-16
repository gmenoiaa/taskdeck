import XCTest
@testable import TaskDeck

final class PullRequestOverviewTests: XCTestCase {
    private func pr(_ number: Int, _ state: String? = "open", slug: String = "acme/shop") -> TaskPullRequest {
        var pr = TaskPullRequest(slug: slug, number: number)
        pr.state = state
        pr.createdAt = Date(timeIntervalSince1970: Double(number) * 1000)
        return pr
    }

    private func task(_ title: String, _ prs: [TaskPullRequest], space: UUID? = nil, archived: Bool = false) -> TaskItem {
        var task = TaskItem(title: title)
        task.projectId = space
        task.pullRequests = prs
        task.archived = archived
        return task
    }

    private func found(_ number: Int, slug: String = "acme/shop") -> GitHub.OpenPullRequest {
        GitHub.OpenPullRequest(slug: slug, number: number, title: "Found \(number)", body: "", branch: "b", draft: false,
                               createdAt: Date(timeIntervalSince1970: 1000))
    }

    func testOneOnSeveralTasksIsListedOnceWithTheNewestAnswer() {
        var old = pr(1), new = pr(1, "merged")
        old.checkedAt = Date(timeIntervalSince1970: 10)
        new.checkedAt = Date(timeIntervalSince1970: 20)
        let entries = PullRequestOverview.entries(tasks: [task("Old", [new], archived: true), task("Board", [old])],
                                                  loose: [pr(1)], spaces: [])
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].pr.state, "merged")
        XCTAssertEqual(entries[0].tasks.map(\.title), ["Board", "Old"])
    }

    func testLooseOnesAreListedInTheSpaceOfTheirRepository() {
        var space = Project(name: "Shop")
        space.githubOrg = "Acme"
        var hidden = pr(2)
        hidden.hidden = true
        let entries = PullRequestOverview.entries(tasks: [task("A", [pr(1), hidden])],
                                                  loose: [pr(2), pr(3, slug: "other/web")], spaces: [space, Project(name: "B")])
        XCTAssertEqual(entries.map(\.pr.number), [3, 2, 1])
        // Taken off its task by hand, it is on no task but still open on GitHub.
        XCTAssertTrue(entries[1].tasks.isEmpty)
        XCTAssertEqual(entries[1].spaces, [space.id])
        XCTAssertEqual(entries[0].spaces, [])
    }

    func testGroups() {
        var failing = pr(1), approved = pr(2), draft = pr(3)
        failing.checks = "failing"
        failing.approved = true
        approved.approved = true
        draft.draft = true
        XCTAssertEqual([failing, approved, draft, pr(4), pr(5, nil), pr(6, "merged"), pr(7, "closed")].map(PullRequestGroup.of),
                       [.attention, .approved, .draft, .open, .open, .merged, .closed])
    }

    func testOpenOnesOfASpaceComeByUrgencyWithoutThoseShownAlready() {
        let shop = UUID(), other = UUID()
        var failing = pr(1), draft = pr(4)
        failing.checks = "failing"
        draft.draft = true
        let entries = PullRequestOverview.entries(
            tasks: [task("A", [failing, pr(2), pr(3, "merged"), draft], space: shop), task("B", [pr(5)], space: other),
                    task("Old", [pr(6)], space: shop, archived: true)],
            loose: [pr(7)], spaces: [])
        XCTAssertEqual(PullRequestOverview.open(entries, space: nil, besides: []).map(\.pr.number), [1, 7, 6, 5, 2, 4])
        XCTAssertEqual(PullRequestOverview.open(entries, space: shop, besides: ["acme/shop#2"]).map(\.pr.number), [1, 6, 4])
    }

    func testAPageGivesTheIdWhateverItsCase() {
        XCTAssertEqual(PullRequestOverview.id(of: URL(string: "https://github.com/Acme/Shop/pull/12")), pr(12).id)
        XCTAssertNil(PullRequestOverview.id(of: URL(string: "https://github.com/acme/shop")))
        XCTAssertNil(PullRequestOverview.id(of: nil))
    }

    func testSearchLooksAtThePullRequestAndItsTasks() {
        var one = pr(12)
        one.title = "Fix the cart"
        let entry = PullRequestOverview.entries(tasks: [task("Checkout totals", [one])], loose: [], spaces: [])[0]
        XCTAssertTrue(entry.matches("  "))
        XCTAssertTrue(entry.matches("cart #12"))
        XCTAssertTrue(entry.matches("SHOP checkout"))
        XCTAssertFalse(entry.matches("cart invoices"))
    }

    func testASearchKeepsWhatIsKnownAndTheAccountsThatDidNotAnswer() {
        var known = pr(1), gone = pr(2), silent = pr(3)
        known.account = "me"
        known.checks = "passing"
        gone.account = "me"
        silent.account = "work"
        let loose = PullRequestOverview.loose(found: [(found(1), "me"), (found(4), "me"), (found(5), "me")],
                                              known: [known, gone, silent], silent: ["work"], tasks: [task("A", [pr(5)])])
        XCTAssertEqual(loose.map(\.number), [1, 4, 3])
        XCTAssertEqual(loose[0].checks, "passing")
        XCTAssertEqual(loose[0].title, "Found 1")
        XCTAssertEqual(loose[1].account, "me")
    }
}
