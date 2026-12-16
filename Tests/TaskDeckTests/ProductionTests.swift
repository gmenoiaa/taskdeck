import XCTest
@testable import TaskDeck

final class ProductionTests: XCTestCase {
    private let merged = Date(timeIntervalSince1970: 1_800_000_000)

    private func run(_ sha: String, after minutes: Double) -> GitHub.WorkflowRun {
        let at = merged.addingTimeInterval(minutes * 60)
        return GitHub.WorkflowRun(headSha: sha, createdAt: at, updatedAt: at.addingTimeInterval(300))
    }

    func testDeployedOnlyWhenEveryWorkflowRanWithTheMerge() {
        let has: (String) -> Bool? = { ["b", "c"].contains($0) }
        // A run before the merge never counts, even on a commit that has it.
        XCTAssertNil(OperatorProduction.deployed(runs: ["eu": [run("b", after: -10)]], mergedAt: merged, contains: has))
        XCTAssertNil(OperatorProduction.deployed(runs: ["eu": [run("a", after: 10)]], mergedAt: merged, contains: has))
        let both = ["eu": [run("a", after: 5), run("b", after: 20)], "us": [run("c", after: 60)]]
        XCTAssertEqual(OperatorProduction.deployed(runs: both, mergedAt: merged, contains: has), merged.addingTimeInterval(65 * 60))
        XCTAssertNil(OperatorProduction.deployed(runs: ["eu": both["eu"]!, "us": []], mergedAt: merged, contains: has))
        XCTAssertNil(OperatorProduction.deployed(runs: [:], mergedAt: merged, contains: has))
    }

    func testReadsWorkflowRuns() {
        let json = #"[{"headSha":"abc","event":"workflow_dispatch","createdAt":"2026-12-11T10:00:00Z","updatedAt":"2026-12-11T10:09:00Z"},{"headSha":"x"},{"headSha":"pr","event":"pull_request","createdAt":"2026-12-11T10:00:00Z"}]"#
        let runs = GitHub.parseRuns(Data(json.utf8))
        XCTAssertEqual(runs?.count, 1)
        XCTAssertEqual(runs?.first?.headSha, "abc")
    }

    func testTheVerifierGistKeepsItsLines() {
        let answer = "Checked the logs.\n\n**DEPLOYED: YES**\nVERIFIED: NO\nEVIDENCE: 500 on POST /x"
        XCTAssertEqual(OperatorProduction.gist(answer), "DEPLOYED: YES · VERIFIED: NO · EVIDENCE: 500 on POST /x")
    }

    func testTheVerifierPromptHasTheInstructionsAndNoNotes() {
        var task = TaskItem(projectId: UUID(), title: "Fix save")
        task.draft = "Save fails"
        task.noteList = [TaskNote(text: "secret note")]
        var pr = TaskPullRequest(slug: "o/web", number: 4)
        pr.title = "Fix save"
        let text = OperatorProduction.prompt(task: task, project: nil, detail: nil,
                                             merges: [.init(pullRequest: pr, commit: "abc", via: "deploy")],
                                             instructions: "Look at the logs", runsCommands: false)
        XCTAssertTrue(text.contains("Look at the logs"))
        XCTAssertTrue(text.contains("#4 in o/web"))
        XCTAssertTrue(text.contains("read-only mode"))
        XCTAssertTrue(text.contains("VERIFIED: YES, NO or UNCLEAR"))
        XCTAssertFalse(text.contains("secret note"))
    }

    func testTheVerifierPromptHasEveryMergeAndWhatIsNotPartOfTheCheck() {
        let task = TaskItem(projectId: UUID(), title: "Blocker")
        let merges = [("o/web", 811, "aaa"), ("o/api", 9, "bbb")].map { slug, number, commit in
            OperatorProduction.Merged(pullRequest: TaskPullRequest(slug: slug, number: number), commit: commit, via: "you")
        }
        let text = OperatorProduction.prompt(task: task, project: nil, detail: nil, merges: merges, others: ["#12 in o/docs: still open"],
                                             instructions: "Look", runsCommands: false)
        for part in ["#811 in o/web", "Merge commit: aaa", "#9 in o/api", "Merge commit: bbb", "every merge commit", "#12 in o/docs: still open"] {
            XCTAssertTrue(text.contains(part), part)
        }
    }

    func testInstructionsNameTheirRepositories() {
        XCTAssertNil(OperatorProduction.instructions(shared: nil, own: []))
        XCTAssertEqual(OperatorProduction.instructions(shared: nil, own: [("o/a", "A")]), "A")
        XCTAssertEqual(OperatorProduction.instructions(shared: "S", own: [("o/a", "A")]), "S\n\nFor o/a:\nA")
        XCTAssertEqual(OperatorProduction.instructions(shared: nil, own: [("o/a", "A"), ("o/b", "B")]), "For o/a:\nA\n\nFor o/b:\nB")
    }

    private func merge(_ repository: String, _ number: Int, _ state: BoardProduction.State, after minutes: Double = 0) -> BoardProduction.Merge {
        let waits = state == .waitingForDeploy || state == .notSeen
        return .init(repository: repository, pullRequest: number, mergedAt: merged.addingTimeInterval(minutes * 60), state: state,
                     deployedAt: waits ? nil : merged)
    }

    /// The card that started this: one pull request merged, another one still a draft.
    func testAnOpenPullRequestKeepsTheTaskWaiting() {
        var draft = TaskPullRequest(slug: "o/api", number: 1759)
        draft.state = "open"
        draft.draft = true
        for state in [BoardProduction.State.waitingForDeploy, .deployed, .passed] {
            XCTAssertEqual(BoardProduction(merges: [merge("o/web", 811, state)], open: [draft]).state, .waitingForPullRequests)
        }
        let both = BoardProduction(merges: [merge("o/web", 811, .waitingForDeploy)], open: [draft])
        XCTAssertEqual(both.waitingFor, ["api#1759 is a draft", "web#811 is merged, not in production yet"])
        // What needs a look is not hidden by what is still open.
        XCTAssertEqual(BoardProduction(merges: [merge("o/web", 811, .failed)], open: [draft]).state, .failed)
    }

    func testTheTaskIsAsFarAsItsLastMerge() {
        func state(_ states: BoardProduction.State...) -> BoardProduction.State {
            BoardProduction(merges: states.enumerated().map { merge("o/r", $0, $1) }, open: []).state
        }
        XCTAssertEqual(state(.deployed, .waitingForDeploy), .waitingForDeploy)
        XCTAssertEqual(state(.passed, .notSeen), .notSeen)
        XCTAssertEqual(state(.passed, .deployed), .deployed)
        XCTAssertEqual(state(.passed, .unclear), .unclear)
        XCTAssertEqual(state(.failed, .verifying), .failed)
        XCTAssertEqual(state(.passed, .passed), .passed)
        let order = BoardProduction(merges: [merge("o/r", 1, .passed), merge("o/r", 2, .passed, after: 5)], open: [])
        XCTAssertEqual(order.merges.map(\.pullRequest), [2, 1])
        XCTAssertEqual(order.waitingFor, [])
    }

    func testOldVerifiersStillSayWhatTheyCheck() {
        let session = AgentSession(name: "verify-1", repoName: "web", agent: "claude")
        var scout = OperatorScout(task: UUID(), question: "q", session: session)
        XCTAssertEqual(scout.checks, [])
        scout.pullRequest = "o/web#1"
        XCTAssertEqual(scout.checks, ["o/web#1"])
        scout.pullRequests = ["o/web#1", "o/api#2"]
        XCTAssertEqual(scout.checks, ["o/web#1", "o/api#2"])
    }

    func testCommandsOnlyAtRunWork() {
        var project = Project(name: "S")
        project.verifierRunsCommands = true
        project.operatorLevel = "act"
        XCTAssertFalse(project.verifierMayRunCommands)
        project.operatorLevel = "work"
        XCTAssertTrue(project.verifierMayRunCommands)
        project.deployRule = "workflows"
        XCTAssertEqual(project.deploy, .workflows)
        XCTAssertEqual(Repository(slug: "o/a", deployWorkflows: " deploy, deploy-us ,").workflowNames, ["deploy", "deploy-us"])
        project.deployRule = "later"
        XCTAssertEqual(project.deploy, .off)
    }

    func testOldOperatorStateLoadsWithoutDeploys() throws {
        let loaded = try BoardCoding.decoder.decode(OperatorState.self, from: Data("{}".utf8))
        XCTAssertEqual(loaded.deploys, [])
        XCTAssertEqual(loaded.verifications, [])
    }
}
