import XCTest
@testable import TaskDeck

final class RepositorySetupTests: XCTestCase {
    private var facts: RepositoryFacts {
        var facts = RepositoryFacts(slug: "o/api")
        facts.workflows = [.init(name: "Deploy", path: ".github/workflows/prod.yml", active: true),
                           .init(name: "Build, test", path: ".github/workflows/ci.yml", active: true)]
        facts.environments = ["Production", "Preview"]
        return facts
    }

    private func answer(_ workflows: [String], branch: String = "", environments: [String] = [], notes: String = "") -> RepositorySetup.Answer {
        .init(workflows: workflows, branch: branch, environments: environments, verifyNotes: notes, why: "Because.", questions: ["", "One?"])
    }

    func testADraftKeepsOnlyWhatGitHubKnows() {
        let draft = RepositorySetup.draft(answer(["prod.yml", "Deploy", "Ghost"], branch: "main", environments: ["Production", "Live"]), facts: facts)
        XCTAssertEqual(draft.workflows, ["Deploy"])
        XCTAssertEqual(draft.environments, ["Production"])
        XCTAssertNil(draft.branch, "the default branch needs no setting")
        XCTAssertTrue(draft.why.contains("Ghost, Live"))
        XCTAssertEqual(draft.questions, ["One?"])
    }

    func testANameWithACommaGoesByItsFile() {
        XCTAssertEqual(RepositorySetup.draft(answer(["Build, test"]), facts: facts).workflows, ["ci.yml"])
    }

    func testADraftWithNoDeployLeavesTheUsersOwn() {
        var mine = Repository(slug: "o/api")
        mine.deployWorkflows = "mine"
        mine.baseBranch = "dev"
        let notes = RepositorySetup.draft(answer([], branch: "prod", notes: "Read the logs"), facts: facts).applied(to: mine)
        XCTAssertEqual(notes.deployWorkflows, "mine")
        XCTAssertNil(notes.deployBranch)
        XCTAssertEqual(notes.verifyNotes, "Read the logs")
        let found = RepositorySetup.draft(answer(["Deploy"], branch: "prod"), facts: facts).applied(to: mine)
        XCTAssertEqual(found.deploySigns, ["Deploy"])
        XCTAssertEqual(found.deployBranch, "prod")
        XCTAssertEqual(found.baseBranch, "dev")
    }

    func testReadsDeployFilesFirstAndNothingPrivate() {
        let paths = [".github/workflows/ci.yml", ".github/workflows/prod.yml", "README.md", ".env.production", "infra/prod.tfvars",
                     "docs/deploy.md", "docs/deploy-secrets.md", "src/generated/deploy.md", "src/main.swift", "vercel.json"]
        XCTAssertEqual(RepositorySetup.worthReading(paths, workflows: facts.workflows),
                       [".github/workflows/prod.yml", ".github/workflows/ci.yml", "README.md", "vercel.json", "docs/deploy.md"])
    }

    func testTheMessageLeavesOutLinesWithSecrets() {
        var facts = facts
        facts.files = [("README.md", "Runs on AWS\npassword = hunter2hunter2")]
        let text = RepositorySetup.message(facts)
        XCTAssertTrue(text.contains("Runs on AWS"))
        XCTAssertFalse(text.contains("hunter2"))
    }

    func testSaysHowTheDraftDidOnRecentMerges() {
        var draft = RepositorySetup.draft(answer(["Deploy"]), facts: facts)
        XCTAssertNil(draft.triedText)
        draft.tried = [.init(number: 9, mergedAt: Date()), .init(number: 7, mergedAt: Date(), deployedAt: Date())]
        XCTAssertEqual(draft.triedText, "Tried on 2 recent merges: 1 in production, and #9 not yet.")
        draft.tried.removeLast()
        XCTAssertTrue(draft.triedText?.contains("none shows up") == true)
    }

    func testReadsDeployments() {
        let json = #"{"data":{"repository":{"deployments":{"nodes":[{"commitOid":"new","createdAt":"2026-12-14T10:00:00Z","latestStatus":{"state":"SUCCESS","createdAt":"2026-12-14T10:05:00Z"}},{"commitOid":"old","createdAt":"2026-12-13T10:00:00Z","latestStatus":{"state":"INACTIVE","createdAt":"2026-12-14T10:05:00Z"}},{"commitOid":"bad","createdAt":"2026-12-12T10:00:00Z","latestStatus":{"state":"FAILURE","createdAt":"2026-12-12T10:05:00Z"}},{"commitOid":"none","createdAt":"2026-12-12T10:00:00Z","latestStatus":null}]}}}}"#
        XCTAssertEqual(GitHub.parseDeployments(Data(json.utf8))?.map(\.headSha), ["new", "old"])
        XCTAssertNil(GitHub.parseDeployments(Data("{}".utf8)))
    }

    func testAPatternTakesOnlyItsTags() {
        let json = #"[{"headSha":"a","headBranch":"prod-v1","createdAt":"2026-12-14T10:00:00Z"},{"headSha":"b","headBranch":"main","createdAt":"2026-12-14T10:00:00Z"}]"#
        XCTAssertEqual(GitHub.parseRuns(Data(json.utf8), on: "prod-*")?.map(\.headSha), ["a"])
        XCTAssertEqual(GitHub.parseRuns(Data(json.utf8))?.count, 2)
    }
}
