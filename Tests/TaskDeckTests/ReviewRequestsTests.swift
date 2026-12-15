import XCTest
@testable import TaskDeck

final class ReviewRequestsTests: XCTestCase {
    private func request(_ number: Int, account: String = "me", direct: Bool = true) -> ReviewRequest {
        ReviewRequest(slug: "Acme/shop", number: number, title: "Fix it", author: "ana", account: account, direct: direct)
    }

    func testTheFirstLookOnlyTakesNoteAndEachRequestIsToldOnce() {
        var list = ReviewRequests()
        XCTAssertEqual(list.update(account: "me", found: [request(1), request(2)], teams: true), [])
        XCTAssertEqual(list.open, [])
        XCTAssertEqual(list.update(account: "me", found: [request(3), request(1), request(2)], teams: true).map(\.number), [3])
        XCTAssertEqual(list.update(account: "me", found: [request(3), request(1), request(2)], teams: true), [])
        XCTAssertEqual(list.open.map(\.number), [3])
    }

    /// An account with no requests has been looked at all the same.
    func testTheFirstRequestOfAnAccountThatHadNoneIsNews() {
        var list = ReviewRequests()
        _ = list.update(account: "me", found: [], teams: true)
        XCTAssertFalse(list.isEmpty)
        XCTAssertEqual(list.update(account: "me", found: [request(1)], teams: true).map(\.number), [1])
    }

    func testARequestThatWentLeavesTheListAndIsNewsWhenAskedAgain() {
        var list = ReviewRequests()
        _ = list.update(account: "me", found: [], teams: true)
        _ = list.update(account: "me", found: [request(1)], teams: true)
        XCTAssertEqual(list.update(account: "me", found: [], teams: true), [])
        XCTAssertEqual(list.open, [])
        XCTAssertEqual(list.update(account: "me", found: [request(1)], teams: true).map(\.number), [1])
    }

    func testAccountsAreKeptApartAndAPullRequestAskedOfBothIsToldOnce() {
        var list = ReviewRequests()
        _ = list.update(account: "me", found: [], teams: true)
        _ = list.update(account: "work", found: [request(9, account: "work")], teams: true)
        XCTAssertEqual(list.update(account: "me", found: [request(1)], teams: true).count, 1)
        XCTAssertEqual(list.update(account: "work", found: [request(9, account: "work"), request(1, account: "work")], teams: true), [])
        XCTAssertEqual(list.open.map(\.account), ["me"])
        // The work account's answer says nothing about what the other one was asked.
        _ = list.update(account: "work", found: [], teams: true)
        XCTAssertEqual(list.open.map(\.number), [1])
    }

    func testTeamRequestsFollowTheSettingAndBeingAskedByNameIsNews() {
        var list = ReviewRequests()
        _ = list.update(account: "me", found: [], teams: false)
        XCTAssertEqual(list.update(account: "me", found: [request(1, direct: false)], teams: false), [])
        // Turned on later: what already stood is not reported.
        XCTAssertEqual(list.update(account: "me", found: [request(1, direct: false)], teams: true), [])
        XCTAssertEqual(list.update(account: "me", found: [request(1)], teams: true).count, 1)
        // Only the team is asked again: the same request, not a new one.
        XCTAssertEqual(list.update(account: "me", found: [request(1, direct: false)], teams: true), [])
    }

    func testTheAccountAskedIsFoundFromTheLink() throws {
        var list = ReviewRequests()
        _ = list.update(account: "other", found: [], teams: true)
        _ = list.update(account: "work", found: [request(4, account: "work", direct: false)], teams: true)
        let asked = try XCTUnwrap(CodeReview.pullRequest("https://github.com/acme/Shop/pull/4/files"))
        XCTAssertEqual(list.account(for: asked), "work")
        XCTAssertNil(list.account(for: CodeReview.PullRequest(slug: "acme/shop", number: 5)))
    }

    func testReadsGitHubsAnswer() throws {
        let json = """
        {"data":{"search":{"nodes":[
          {"number":12,"title":"By name","author":{"__typename":"User","login":"ana"},"repository":{"nameWithOwner":"acme/shop"},
           "reviewRequests":{"nodes":[{"requestedReviewer":{"__typename":"Team","name":"Web"}},{"requestedReviewer":{"__typename":"User","login":"Me"}}]}},
          {"number":13,"title":"By team","author":null,"repository":{"nameWithOwner":"acme/shop"},
           "reviewRequests":{"nodes":[{"requestedReviewer":{"__typename":"Team","name":"Web"}},{"requestedReviewer":null}]}},
          {"number":14,"title":"Bump","author":{"__typename":"Bot","login":"dependabot"},"repository":{"nameWithOwner":"acme/shop"},
           "reviewRequests":{"nodes":[{"requestedReviewer":{"__typename":"User","login":"me"}}]}},
          null]}}}
        """
        let found = try XCTUnwrap(GitHub.reviewRequests(from: Data(json.utf8), account: "me"))
        XCTAssertEqual(found.map(\.number), [12, 13])
        XCTAssertEqual(found.map(\.direct), [true, false])
        XCTAssertEqual(found[0].asks, "ana asks for your review")
        XCTAssertEqual(found[1].asks, "Somebody asks Web for a review")
        XCTAssertNil(GitHub.reviewRequests(from: Data("{}".utf8), account: "me"))
    }

    func testTheListFollowsTheUserAndTurningItOffDoesNotComeBack() throws {
        func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + seconds) }
        var mine = AppStore.Snapshot(projects: [], tasks: [])
        mine.reviewRequests = ReviewRequests(seen: ["me": ["acme/shop#1"]])
        var theirs = mine
        theirs.reviewRequests = ReviewRequests(seen: ["me": ["acme/shop#1", "acme/shop#2"]], open: [request(2)])
        var mineDoc = mine.document(), theirDoc = theirs.document()
        mineDoc.meta.modified["reviews"] = at(1)
        theirDoc.meta.modified["reviews"] = at(5)
        XCTAssertEqual(try mine.applying(SyncMerge.merge(mineDoc, theirDoc, now: at(10))).reviewRequests, theirs.reviewRequests)

        theirs.reviewRequests = nil
        theirDoc = theirs.document()
        theirDoc.meta.deleted["reviews"] = at(6)
        XCTAssertNil(try mine.applying(SyncMerge.merge(mineDoc, theirDoc, now: at(10))).reviewRequests)
    }

    func testSettingsSavedBeforeItExistedHaveItOn() throws {
        let settings = try JSONDecoder().decode(NotificationSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(settings.reviewRequests)
        XCTAssertTrue(settings.reviewRequestsTeams)
    }
}
