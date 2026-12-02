import XCTest
@testable import TaskDeck

final class RemoteStartTests: XCTestCase {
    private func request(host: String = Machine.id) -> SessionRequest {
        SessionRequest(host: host, runner: ClaudeCodeRunner.id, agent: "claude", repoName: "repo", repoSlug: "o/repo",
                       name: "review-repo-7", prompt: "/code-review high 7", comment: "Review repo#7")
    }

    private func task(with request: SessionRequest?) -> TaskItem {
        var task = TaskItem(projectId: nil, status: "doing")
        task.startRequest = request
        return task
    }

    func testOnlyTheNamedMacStartsAWaitingRequest() {
        XCTAssertTrue(AppStore.shouldStart(task(with: request())))
        XCTAssertFalse(AppStore.shouldStart(task(with: request(host: "other-mac"))))
        XCTAssertFalse(AppStore.shouldStart(task(with: nil)))
        var failed = request()
        failed.error = "No such repository"
        XCTAssertFalse(AppStore.shouldStart(task(with: failed)))
        var archived = task(with: request())
        archived.archived = true
        XCTAssertFalse(AppStore.shouldStart(archived))
    }

    /// A merge can bring back a request already started here, from a copy edited elsewhere
    /// before that Mac heard. The session's mark keeps it from starting twice.
    func testARequestThatCameBackAfterItsSessionIsNotStartedAgain() throws {
        let asked = request()
        var started = task(with: nil)
        var session = AgentSession(worktreeId: "claude-code:abc", name: asked.name, repoName: "repo", agent: "claude")
        session.request = asked.id
        started.sessions = [session]

        // The other Mac's older copy still carries the request, with a newer stamp.
        var theirCopy = started
        theirCopy.startRequest = asked
        let mine = AppStore.Snapshot(projects: [], tasks: [started])
        let theirs = AppStore.Snapshot(projects: [], tasks: [theirCopy])
        var theirDoc = theirs.document()
        for key in theirDoc.records.keys { theirDoc.meta.modified[key] = Date().addingTimeInterval(60) }
        let merged = try mine.applying(SyncMerge.merge(mine.document(), theirDoc))
        let back = try XCTUnwrap(merged.tasks.first)
        XCTAssertEqual(back.startRequest?.id, asked.id)
        XCTAssertEqual(back.sessions?.first?.request, asked.id)
        XCTAssertFalse(AppStore.shouldStart(back))
    }

    func testTheRequestSyncsAndTheSessionsDoNot() throws {
        var item = task(with: request(host: "other-mac"))
        item.sessions = [AgentSession(path: "/Users/someone/repo", name: "s", repoName: "repo", agent: "claude")]
        let json = String(decoding: try AppStore.Snapshot.recordEncoder.encode(item.synced), as: UTF8.self)
        XCTAssertTrue(json.contains("startRequest"))
        XCTAssertFalse(json.contains("/Users/someone"))
    }

    func testATaskSavedBeforeRequestsStillLoads() throws {
        var old = try JSONSerialization.jsonObject(with: AppStore.Snapshot.recordEncoder.encode(task(with: nil))) as! [String: Any]
        old["startRequest"] = nil
        let data = try JSONSerialization.data(withJSONObject: old)
        let loaded = try AppStore.Snapshot.recordDecoder.decode(TaskItem.self, from: data)
        XCTAssertNil(loaded.startRequest)
    }

    func testTheRepositoryIsFoundBySlugAndAForkIsNotTakenForIt() {
        let repos = [
            SessionRepo(id: "1", name: "repo", path: "/a/repo", owner: "fork", slug: "fork/repo", runner: "x"),
            SessionRepo(id: "2", name: "local", path: "/a/local", runner: "x"),
        ]
        XCTAssertNil(AppStore.repository(named: "repo", slug: "o/repo", among: repos))
        XCTAssertEqual(AppStore.repository(named: "repo", slug: "FORK/repo", among: repos)?.id, "1")
        XCTAssertEqual(AppStore.repository(named: "Local", slug: nil, among: repos)?.id, "2")
    }

    func testPublishedRunnersCarryNoPaths() throws {
        let runner = PublishedRunner(id: ClaudeCodeRunner.id, label: "Claude Code", agents: ["claude"],
                                     repos: [PublishedRepo(name: "repo", slug: "o/repo")])
        let state = HostState(name: "Desk", runners: [runner])
        let json = String(decoding: try AppStore.Snapshot.recordEncoder.encode(state), as: UTF8.self)
        XCTAssertFalse(json.contains("path"))
        let repo = runner.repos[0].sessionRepo(runner: runner.id)
        XCTAssertEqual(repo.owner, "o")
        XCTAssertEqual(repo.path, "")
        // A host record from a build without requests has none, so the sheets do not offer it.
        let older = try AppStore.Snapshot.recordDecoder.decode(HostState.self, from: Data(#"{"name":"Old","sessions":{}}"#.utf8))
        XCTAssertNil(older.runners)
    }
}
