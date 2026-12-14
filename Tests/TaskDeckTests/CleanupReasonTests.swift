import XCTest
@testable import TaskDeck

final class CleanupReasonTests: XCTestCase {
    private let session = AgentSession(worktreeId: "claude-code:abc", name: "fix-login", repoName: "shop", agent: "claude",
                                       runner: "claude-code")

    private func pr(_ number: Int, _ state: String, worktree: String? = "claude-code:abc") -> TaskPullRequest {
        var pr = TaskPullRequest(slug: "acme/shop", number: number, worktreeId: worktree)
        pr.state = state
        return pr
    }

    private func reason(_ task: TaskItem, _ status: SessionStatus.Kind? = .idle, done: Set<String> = ["done"]) -> CleanupReason? {
        CleanupReason.of(session, in: task, status: status, doneColumns: done)
    }

    func testATaskStillInProgressKeepsItsWorktree() {
        XCTAssertNil(reason(TaskItem(title: "Login", status: "doing")))
    }

    func testArchivedComesBeforeEverythingElse() {
        var task = TaskItem(title: "Login", status: "done")
        task.archived = true
        XCTAssertEqual(reason(task, .prMerged), .archived)
    }

    /// More work may still come in the same worktree while the task is in progress or in review.
    func testAMergedPullRequestAloneKeepsTheWorktree() {
        XCTAssertNil(reason(TaskItem(title: "Login", status: "doing"), .prMerged))
        XCTAssertNil(reason(TaskItem(title: "Login", status: "review"), .prClosed))
        var task = TaskItem(title: "Login", status: "review")
        task.pullRequests = [pr(1, "merged")]
        XCTAssertNil(reason(task))
    }

    func testTheRunnersWordSortsADoneTask() {
        XCTAssertEqual(reason(TaskItem(title: "Login", status: "done"), .prMerged), .merged)
        XCTAssertEqual(reason(TaskItem(title: "Login", status: "done"), .prClosed), .closed)
    }

    /// Claude Code knows no pull requests, so the ones saved on the task from that worktree decide.
    func testSavedPullRequestsFromTheWorktreeCount() {
        var task = TaskItem(title: "Login", status: "done")
        task.pullRequests = [pr(1, "closed"), pr(2, "merged")]
        XCTAssertEqual(reason(task), .merged)
        task.pullRequests = [pr(1, "closed")]
        XCTAssertEqual(reason(task), .closed)
    }

    func testOneStillOpenIsNotCountedAsMerged() {
        var task = TaskItem(title: "Login", status: "done")
        task.pullRequests = [pr(1, "merged"), pr(2, "open")]
        XCTAssertEqual(reason(task), .done)
    }

    /// A pull request of another worktree, or one added by its link, says nothing about this one.
    func testOtherWorktreesPullRequestsDoNotCount() {
        var task = TaskItem(title: "Login", status: "done")
        task.pullRequests = [pr(1, "merged", worktree: "claude-code:other"), pr(2, "merged", worktree: nil)]
        XCTAssertEqual(reason(task), .done)
    }

    func testATaskInDoneCanGo() {
        XCTAssertEqual(reason(TaskItem(title: "Login", status: "done")), .done)
        XCTAssertNil(reason(TaskItem(title: "Login", status: "done"), done: []))
    }
}
