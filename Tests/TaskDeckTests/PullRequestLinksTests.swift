import XCTest
@testable import TaskDeck

final class PullRequestLinksTests: XCTestCase {
    private func pr(slug: String = "acme/shop", title: String = "Fix it", body: String = "", branch: String = "fix") -> GitHub.OpenPullRequest {
        GitHub.OpenPullRequest(slug: slug, number: 7, title: title, body: body, branch: branch, draft: false, createdAt: nil)
    }

    private func task(_ ref: String, url: String = "", space: UUID? = nil) -> TaskItem {
        var task = TaskItem(title: "Something")
        task.ref = ref
        task.url = url
        task.projectId = space
        return task
    }

    func testTheReferenceInTheBranchTitleOrDescriptionNamesTheTask() {
        let shipping = task("37662"), other = task("WEB-12")
        let tasks = [shipping, other]
        XCTAssertEqual(PullRequestLinks.task(for: pr(branch: "feature/37662-shipping"), among: tasks, spaces: []), shipping.id)
        XCTAssertEqual(PullRequestLinks.task(for: pr(title: "[web-12] Faster checkout"), among: tasks, spaces: []), other.id)
        XCTAssertEqual(PullRequestLinks.task(for: pr(body: "Closes Redmine #37662."), among: tasks, spaces: []), shipping.id)
        XCTAssertNil(PullRequestLinks.task(for: pr(body: "WEB-123", branch: "feature/376621"), among: tasks, spaces: []))
    }

    func testTheTicketAddressNamesTheTaskAndEndsWhereItEnds() {
        let one = task("", url: "https://tracker.example/issues/123")
        XCTAssertEqual(PullRequestLinks.task(for: pr(body: "See https://tracker.example/issues/123."), among: [one], spaces: []), one.id)
        XCTAssertNil(PullRequestLinks.task(for: pr(body: "See https://tracker.example/issues/1234"), among: [one], spaces: []))
    }

    /// A description often mentions a related ticket; the branch says which one the work is for.
    func testTheSurerMatchWins() {
        let mine = task("37662"), related = task("37001")
        let found = PullRequestLinks.task(for: pr(body: "Follows #37001", branch: "37662-shipping"), among: [related, mine], spaces: [])
        XCTAssertEqual(found, mine.id)
    }

    func testTwoTasksNamedAlikeLinkNeitherUnlessOneSpaceHasTheOrganisation() {
        var acme = Project(), other = Project()
        acme.githubOrg = "Acme"
        other.githubOrg = "globex"
        let a = task("37662", space: acme.id), b = task("37662", space: other.id)
        let named = pr(branch: "37662-shipping")
        XCTAssertNil(PullRequestLinks.task(for: named, among: [a, b], spaces: []))
        XCTAssertEqual(PullRequestLinks.task(for: named, among: [a, b], spaces: [acme, other]), a.id)
    }

    func testATaskWithNoTicketIsNeverNamed() {
        XCTAssertNil(PullRequestLinks.task(for: pr(title: "Something"), among: [task("")], spaces: []))
    }

    func testTheSearchAnswerIsRead() {
        let json = """
        {"data":{"viewer":{"pullRequests":{"nodes":[null,
          {"number":7,"title":"Fix it","body":"Why","headRefName":"37662-fix","isDraft":true,
           "createdAt":"2026-12-01T10:00:00Z","repository":{"nameWithOwner":"Acme/Shop"}}]}}}}
        """
        let found = GitHub.openPullRequests(from: Data(json.utf8))
        XCTAssertEqual(found?.count, 1)
        XCTAssertEqual(found?.first?.id, "acme/shop#7")
        XCTAssertEqual(found?.first?.branch, "37662-fix")
        XCTAssertEqual(found?.first?.draft, true)
        XCTAssertNotNil(found?.first?.createdAt)
        XCTAssertNil(GitHub.openPullRequests(from: Data(#"{"message":"Bad credentials"}"#.utf8)))
    }
}
