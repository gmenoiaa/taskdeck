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
        let text = OperatorProduction.prompt(task: task, project: nil, detail: nil, pullRequest: pr, mergeCommit: "abc",
                                             deployedVia: "deploy", instructions: "Look at the logs", runsCommands: false)
        XCTAssertTrue(text.contains("Look at the logs"))
        XCTAssertTrue(text.contains("#4 in o/web"))
        XCTAssertTrue(text.contains("read-only mode"))
        XCTAssertTrue(text.contains("VERIFIED: YES, NO or UNCLEAR"))
        XCTAssertFalse(text.contains("secret note"))
    }

    func testCommandsOnlyAtRunWork() {
        var project = Project(name: "S")
        project.verifierRunsCommands = true
        project.operatorLevel = "act"
        XCTAssertFalse(project.verifierMayRunCommands)
        project.operatorLevel = "work"
        XCTAssertTrue(project.verifierMayRunCommands)
        project.deployRule = "workflows"
        project.deployWorkflows = " deploy, deploy-us ,"
        XCTAssertEqual(project.deploy, .workflows)
        XCTAssertEqual(project.deployWorkflowNames, ["deploy", "deploy-us"])
        project.deployRule = "later"
        XCTAssertEqual(project.deploy, .off)
    }

    func testRepositoriesHaveTheirOwnWorkflowsAndNotes() {
        var project = Project(name: "S")
        project.deployWorkflows = "deploy"
        project.verifyInstructions = "Check the logs."
        project.repositories = [SpaceRepository(slug: "o/api", deployWorkflows: "tf-deploy, tf-deploy-us", verifyNotes: "Call /health."),
                                SpaceRepository(slug: "o/docs")]
        XCTAssertEqual(project.workflowNames(for: "O/API"), ["tf-deploy", "tf-deploy-us"])
        XCTAssertEqual(project.workflowNames(for: "o/docs"), ["deploy"])
        XCTAssertEqual(project.workflowNames(for: "o/other"), ["deploy"])
        XCTAssertEqual(project.verifyText(for: "o/api"), "Check the logs.\n\nFor o/api: Call /health.")
        XCTAssertEqual(project.verifyText(for: "o/docs"), "Check the logs.")
        project.verifyInstructions = nil
        XCTAssertNil(project.verifyText(for: "o/docs"))
        XCTAssertEqual(project.verifyText(for: "o/api"), "For o/api: Call /health.")
    }

    func testOldOperatorStateLoadsWithoutDeploys() throws {
        let loaded = try BoardCoding.decoder.decode(OperatorState.self, from: Data("{}".utf8))
        XCTAssertEqual(loaded.deploys, [])
        XCTAssertEqual(loaded.verifications, [])
    }
}
