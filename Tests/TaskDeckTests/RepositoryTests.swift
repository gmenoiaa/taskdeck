import XCTest
@testable import TaskDeck

final class RepositoryTests: XCTestCase {
    private func repo(_ id: String, _ slug: String?, runner: String = "orca") -> SessionRepo {
        SessionRepo(id: id, name: slug.map { String($0.split(separator: "/").last!) } ?? id, path: "/r/\(id)",
                    owner: slug.map { String($0.split(separator: "/").first!) }, slug: slug, runner: runner)
    }

    func testASpaceOwnsCheckoutsByNameInEveryRunner() {
        var space = Project(name: "S")
        space.repositoryKeys = ["acme/api"]
        XCTAssertTrue(space.owns(repo("1", "Acme/API")))
        XCTAssertTrue(space.owns(repo("/x/api", "acme/api", runner: "claude-code")))
        XCTAssertFalse(space.owns(repo("2", "acme/web")))
        // A folder with no GitHub remote is still the space's by its old tick.
        space.setRepoIds(["/x/local"], on: "claude-code")
        XCTAssertTrue(space.owns(repo("/x/local", nil, runner: "claude-code")))
        // And the organisation rule still takes in every repository of it.
        space.githubOrg = "acme"
        XCTAssertTrue(space.owns(repo("2", "acme/web")))
    }

    func testTakingARepositoryOffAlsoDropsItsTicks() {
        var space = Project(name: "S")
        space.orcaRepoIds = ["1", "9"]
        space.orcaRepoId = "1"
        space.repositoryKeys = ["acme/api"]
        space.setListed(false, key: "acme/api", known: [repo("1", "acme/api"), repo("9", "acme/web")])
        XCTAssertNil(space.repositoryKeys)
        XCTAssertEqual(space.repoIds, ["9"])
        XCTAssertNil(space.orcaRepoId)
        XCTAssertFalse(space.owns(repo("1", "acme/api")))
    }

    func testAChosenCloneIsTheOnlyOneOffered() {
        let repos = [repo("1", "acme/api"), repo("2", "acme/api"), repo("3", "acme/web"), repo("/c", "acme/api", runner: "claude-code")]
        XCTAssertEqual(Repositories.preferred(repos, local: [:]).map(\.id), ["1", "2", "3", "/c"])
        let local = ["acme/api": LocalRepository(chosen: ["orca": "2"])]
        XCTAssertEqual(Repositories.preferred(repos, local: local).map(\.id), ["2", "3", "/c"])
        // A choice that no longer exists changes nothing.
        XCTAssertEqual(Repositories.preferred(repos, local: ["acme/api": LocalRepository(chosen: ["orca": "gone"])]).count, 4)
    }

    func testTodaysTicksBecomeRecords() {
        var work = Project(name: "Work")
        work.orcaRepoIds = ["1", "4"]
        work.setRepoIds(["/c/api", "/c/plain"], on: "claude-code")
        work.repositories = [SpaceRepository(slug: "acme/api", deployWorkflows: "deploy", verifyNotes: "Check /health")]
        var home = Project(name: "Home")
        home.githubOrg = "me"
        let known = [repo("1", "acme/api"), repo("4", "acme/web"), repo("/c/api", "acme/api", runner: "claude-code"),
                     repo("/c/plain", nil, runner: "claude-code"), repo("7", "me/dots"), repo("8", "other/x")]
        let (projects, records) = Repositories.convert(projects: [work, home], records: [Repository(slug: "acme/web", name: "Web")], known: known)
        XCTAssertEqual(records.map(\.id), ["acme/api", "acme/web", "me/dots"])
        XCTAssertEqual(records[0].deployWorkflows, "deploy")
        XCTAssertEqual(records[0].verifyNotes, "Check /health")
        XCTAssertEqual(records[1].name, "Web")
        XCTAssertEqual(Set(projects[0].repositoryKeys ?? []), ["acme/api", "acme/web"])
        XCTAssertEqual(projects[1].repositoryKeys, ["me/dots"])
        XCTAssertNil(projects[0].repositories)
        // The old ticks stay, for older builds and for the folder with no remote.
        XCTAssertEqual(projects[0].repoIds(on: "claude-code"), ["/c/api", "/c/plain"])
    }

    func testRepositoriesSyncAsRecordsOfTheirOwn() throws {
        var space = Project(name: "S")
        space.repositoryKeys = ["acme/api"]
        var mine = AppStore.Snapshot(projects: [space], tasks: [])
        mine.repositories = [Repository(slug: "acme/api")]
        var theirs = AppStore.Snapshot(projects: [space.synced], tasks: [])
        theirs.repositories = [Repository(slug: "acme/api", deployWorkflows: "deploy"), Repository(slug: "acme/web")]
        XCTAssertNotNil(mine.syncRecords()["repo:acme/api"])
        var mineDoc = mine.document()
        var theirDoc = theirs.document()
        for key in theirDoc.records.keys { theirDoc.meta.modified[key] = Date(timeIntervalSince1970: 5) }
        for key in mineDoc.records.keys { mineDoc.meta.modified[key] = Date(timeIntervalSince1970: 1) }
        let merged = try mine.applying(SyncMerge.merge(mineDoc, theirDoc, now: Date(timeIntervalSince1970: 10)))
        XCTAssertEqual(merged.repositories?.map(\.id), ["acme/api", "acme/web"])
        XCTAssertEqual(merged.repositories?.first?.deployWorkflows, "deploy")
        XCTAssertEqual(merged.projects.first?.repositoryKeys, ["acme/api"])
    }

    func testOnlyOwnerSlashName() {
        XCTAssertTrue(Repository.isSlug("acme/api"))
        XCTAssertFalse(Repository.isSlug("acme"))
        XCTAssertFalse(Repository.isSlug("acme/api/x"))
        XCTAssertFalse(Repository.isSlug("acme/ api"))
        XCTAssertEqual(Repository(slug: "Acme/API").id, "acme/api")
        XCTAssertEqual(Repository(slug: "acme/api").displayName, "api")
    }

    func testASessionTakesWhatTheRepositorySaysElseTheSpace() {
        var space = Project(name: "Acme")
        space.githubAccount = "work"
        space.claudeHome = "~/.claude-work"
        space.sessionAgent = "codex"
        var repository = Repository(slug: "acme/api")
        XCTAssertEqual(LaunchSettings.of(space: space, repository: nil, local: nil),
                       LaunchSettings(account: "work", home: "~/.claude-work", agent: "codex"))
        // A field left empty, or holding only spaces, follows the space.
        repository.githubAccount = " "
        XCTAssertEqual(LaunchSettings.of(space: space, repository: repository, local: LocalRepository(claudeHome: "")),
                       LaunchSettings(account: "work", home: "~/.claude-work", agent: "codex"))
        // Each one on its own: setting the account leaves the rest with the space.
        repository.githubAccount = "other"
        XCTAssertEqual(LaunchSettings.of(space: space, repository: repository, local: nil),
                       LaunchSettings(account: "other", home: "~/.claude-work", agent: "codex"))
        repository.sessionAgent = "claude"
        repository.baseBranch = "develop"
        XCTAssertEqual(LaunchSettings.of(space: space, repository: repository, local: LocalRepository(claudeHome: "~/.claude-api")),
                       LaunchSettings(account: "other", home: "~/.claude-api", agent: "claude", base: "develop"))
        XCTAssertEqual(LaunchSettings.of(space: nil, repository: nil, local: nil), LaunchSettings())
    }

    func testTheRunnersFoldersAreOneUnlessTheyDiffer() {
        func repo(_ runner: String, _ path: String, id: String? = nil) -> SessionRepo {
            SessionRepo(id: id ?? path, name: "api", path: path, owner: "acme", slug: "acme/api", runner: runner)
        }
        let runners = ["orca", "claude-code", "codex"]
        XCTAssertEqual(CheckoutFolders.of([repo("orca", "/a", id: "o1"), repo("claude-code", "/a"), repo("codex", "/a")], chosen: nil, runners: runners),
                       CheckoutFolders(paths: ["/a"], chosen: nil, missing: []))
        XCTAssertEqual(CheckoutFolders.of([repo("claude-code", "/a"), repo("codex", "/a")], chosen: nil, runners: runners),
                       CheckoutFolders(paths: ["/a"], chosen: nil, missing: ["orca"]))
        XCTAssertEqual(CheckoutFolders.of([], chosen: nil, runners: runners), CheckoutFolders(paths: [], chosen: nil, missing: runners))

        // Two clones, one of them not in Orca: choosing it says so.
        let two = [repo("orca", "/a", id: "o1"), repo("claude-code", "/a"), repo("claude-code", "/b"), repo("codex", "/a"), repo("codex", "/b")]
        XCTAssertEqual(CheckoutFolders.of(two, chosen: nil, runners: runners), CheckoutFolders(paths: ["/a", "/b"], chosen: nil, missing: []))
        XCTAssertEqual(CheckoutFolders.choosing("/a", among: two), ["orca": "o1", "claude-code": "/a", "codex": "/a"])
        let b = CheckoutFolders.choosing("/b", among: two)
        XCTAssertEqual(b, ["claude-code": "/b", "codex": "/b"])
        XCTAssertEqual(CheckoutFolders.of(two, chosen: b, runners: runners), CheckoutFolders(paths: ["/a", "/b"], chosen: "/b", missing: ["orca"]))
        XCTAssertNil(CheckoutFolders.choosing("", among: two))
    }

    func testAnEmptyFieldSaysWhatItFollows() {
        XCTAssertEqual(LaunchSettings.inherited([], none: "~/.claude"), "~/.claude")
        XCTAssertEqual(LaunchSettings.inherited(["work"], none: "x"), "Same as the space (work)")
        XCTAssertEqual(LaunchSettings.inherited([""], none: "~/.claude"), "Same as the space (~/.claude)")
        XCTAssertEqual(LaunchSettings.inherited(["work", "work"], none: "x"), "Same as the space (work)")
        XCTAssertEqual(LaunchSettings.inherited(["work", ""], none: "x"), "Same as each space")
    }

    func testARepositoryIsAddedFromWhatIsPasted() {
        for text in ["acme/api", " acme/api\n", "https://github.com/acme/api", "https://github.com/acme/api.git", "github.com/acme/api/",
                     "git@github.com:acme/api.git", "https://github.com/acme/api/pull/12", "https://www.github.com/acme/api/tree/main/src"] {
            XCTAssertEqual(Repository.slug(from: text), "acme/api", text)
        }
        for text in ["", "acme", "acme/api/x", "https://github.com/acme", "https://example.com/acme/api"] {
            XCTAssertNil(Repository.slug(from: text), text)
        }
    }

    func testARepositoryIsSetUpByWhatItsSpaceAsksFor() {
        let deploys = Repository(slug: "acme/api", deployWorkflows: "deploy")
        var checked = Repository(slug: "acme/web")
        checked.verifyNotes = "Call /health."
        XCTAssertTrue(SpaceSetup.isReady(deploys, rule: .workflows))
        XCTAssertFalse(SpaceSetup.isReady(checked, rule: .workflows))
        XCTAssertFalse(SpaceSetup.isReady(deploys, rule: .merge))
        XCTAssertTrue(SpaceSetup.isReady(checked, rule: .merge))

        let empty = Repository(slug: "acme/docs")
        XCTAssertEqual(RepositoryStanding.of(empty, drafting: false, drafted: false, problem: nil), .empty)
        XCTAssertEqual(RepositoryStanding.of(empty, drafting: false, drafted: false, problem: "No answer"), .failed("No answer"))
        XCTAssertEqual(RepositoryStanding.of(deploys, drafting: false, drafted: true, problem: nil), .drafted)
        XCTAssertEqual(RepositoryStanding.of(deploys, drafting: true, drafted: true, problem: nil), .drafting)
        XCTAssertEqual(RepositoryStanding.of(deploys, drafting: false, drafted: false, problem: nil), .ready("deploy"))
    }

    func testTheSpaceTextMovesToItsOneDeployingRepository() {
        var one = Project(name: "One")
        one.repositoryKeys = ["acme/api", "acme/docs"]
        one.verifyInstructions = "Call /health in both regions."
        var two = Project(name: "Two")
        two.repositoryKeys = ["acme/a", "acme/b"]
        two.verifyInstructions = "Read only."
        let records = [Repository(slug: "acme/api", deployWorkflows: "deploy"), Repository(slug: "acme/docs"),
                       Repository(slug: "acme/a", deployWorkflows: "x"), Repository(slug: "acme/b", deployWorkflows: "y")]
        let (projects, moved) = Repositories.moveVerifyText(projects: [one, two], records: records)
        XCTAssertNil(projects[0].verifyInstructions)
        XCTAssertEqual(moved[0].verifyNotes, "Call /health in both regions.")
        XCTAssertNil(moved[1].verifyNotes)
        // Two deploying repositories: the text cannot be told apart, so it stays shared.
        XCTAssertEqual(projects[1].verifyInstructions, "Read only.")
        XCTAssertNil(moved[2].verifyNotes)
    }

    func testAVerifierGetsTheSharedRulesThenTheRepositorysOwn() {
        XCTAssertNil(OperatorProduction.instructions(shared: nil, own: []))
        XCTAssertEqual(OperatorProduction.instructions(shared: "Read only.", own: []), "Read only.")
        XCTAssertEqual(OperatorProduction.instructions(shared: nil, own: [("acme/api", "Call /health.")]), "Call /health.")
        XCTAssertEqual(OperatorProduction.instructions(shared: "Read only.", own: [("acme/api", "Call /health.")]),
                       "Read only.\n\nFor acme/api:\nCall /health.")
    }
}
