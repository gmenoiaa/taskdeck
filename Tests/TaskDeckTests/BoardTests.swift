import XCTest
@testable import TaskDeck

final class BoardTests: XCTestCase {
    private func task(_ ref: String, title: String = "Task", project: UUID? = nil) -> TaskItem {
        TaskItem(projectId: project, ref: ref, title: title)
    }

    // MARK: Arguments

    func testParsesEachVerb() throws {
        XCTAssertEqual(try BoardCommand.parse(["spaces"]).get(), BoardRequest(verb: .spaces))
        XCTAssertEqual(try BoardCommand.parse(["list", "--space", "Apideck", "--column", "Review"]).get(),
                       BoardRequest(verb: .list, space: "Apideck", column: "Review"))
        XCTAssertEqual(try BoardCommand.parse(["show", "#12"]).get(), BoardRequest(verb: .show, task: "#12"))
        XCTAssertEqual(try BoardCommand.parse(["move", "ABC-1", "In Progress"]).get(),
                       BoardRequest(verb: .move, column: "In Progress", task: "ABC-1"))
        XCTAssertEqual(try BoardCommand.parse(["log", "Looked", "at", "it", "--task", "#3"]).get(),
                       BoardRequest(verb: .log, task: "#3", text: "Looked at it"))
        XCTAssertEqual(try BoardCommand.parse(["wait", "--since", "ab12:7", "--timeout", "60"]).get(),
                       BoardRequest(verb: .wait, since: "ab12:7", timeout: 60))
        XCTAssertEqual(try BoardCommand.parse(["suggest", "#3", "Clear", "and", "small"]).get(),
                       BoardRequest(verb: .suggest, task: "#3", text: "Clear and small"))
        XCTAssertEqual(try BoardCommand.parse(["unsuggest", "#3"]).get(), BoardRequest(verb: .unsuggest, task: "#3"))
        XCTAssertEqual(try BoardCommand.parse(["ticket", "#3"]).get(), BoardRequest(verb: .ticket, task: "#3"))
        XCTAssertEqual(try BoardCommand.parse(["readiness", "#3", "blocked", "Waits", "on", "#2", "--blocked-by", "#2"]).get(),
                       BoardRequest(verb: .readiness, task: "#3", text: "Waits on #2", verdict: "blocked", blockedBy: "#2"))
        XCTAssertEqual(try BoardCommand.parse(["readiness", "#3", "Ready", "Clear"]).get(),
                       BoardRequest(verb: .readiness, task: "#3", text: "Clear", verdict: "ready"))
        XCTAssertEqual(try BoardCommand.parse(["readiness", "#3", "clear"]).get(),
                       BoardRequest(verb: .readiness, task: "#3", verdict: "clear"))
        XCTAssertEqual(try BoardCommand.parse(["queue", "#3", "--repo", "web"]).get(), BoardRequest(verb: .queue, task: "#3", repo: "web"))
        XCTAssertEqual(try BoardCommand.parse(["ask", "#3", "Checks", "--pr", "#12"]).get(), BoardRequest(verb: .ask, task: "#3", pr: 12, kind: "checks"))
        XCTAssertEqual(try BoardCommand.parse(["pr", "#3"]).get(), BoardRequest(verb: .pr, task: "#3"))
        XCTAssertEqual(try BoardCommand.parse(["verify", "#3", "--pr", "9"]).get(), BoardRequest(verb: .verify, task: "#3", pr: 9))
        XCTAssertEqual(try BoardCommand.parse(["verified", "#3", "Failed", "500", "on", "save"]).get(),
                       BoardRequest(verb: .verified, task: "#3", text: "500 on save", verdict: "failed"))
        XCTAssertEqual(try BoardCommand.parse(["mergeable", "#3", "All", "green"]).get(), BoardRequest(verb: .mergeable, task: "#3", text: "All green"))
        XCTAssertEqual(try BoardCommand.parse(["escalate", "Needs", "a", "decision", "--task", "#3"]).get(),
                       BoardRequest(verb: .escalate, task: "#3", text: "Needs a decision"))
        XCTAssertEqual(try BoardCommand.parse(["scout", "#3", "--repo", "web", "Is", "it", "there?"]).get(),
                       BoardRequest(verb: .scout, task: "#3", text: "Is it there?", repo: "web"))
    }

    func testRefusesWrongArguments() {
        XCTAssertThrowsError(try BoardCommand.parse([]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["merge", "#1"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["move", "#1"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["show"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["list", "--task", "#1"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["list", "--space"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["list", "--path", "/tmp"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["log"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["wait", "--timeout", "0"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["wait", "--timeout", "99999"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["list", "--since", "x:1"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["suggest", "#1"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["ticket"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["readiness", "#1", "maybe", "why"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["readiness", "#1", "ready"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["readiness", "#1", "clear", "now"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["show", "#1", "--blocked-by", "#2"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["scout", "#1"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["suggest", "#1", "why", "--repo", "web"]).get())
        // The operator never sends a session words of its own, and merged is not an ask.
        XCTAssertThrowsError(try BoardCommand.parse(["ask", "#1", "checks", "please", "fix"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["ask", "#1", "merged"]).get())
        XCTAssertEqual(try BoardCommand.parse(["reply", "#4", "Yes,", "open", "it", "--session", "web-4"]).get(),
                       BoardRequest(verb: .reply, task: "#4", text: "Yes, open it", session: "web-4"))
        XCTAssertThrowsError(try BoardCommand.parse(["reply", "#4"]).get())
        XCTAssertEqual(try BoardCommand.parse(["escalate", "Which", "way?", "--option", "Merge it", "--option", "Wait"]).get(),
                       BoardRequest(verb: .escalate, text: "Which way?", choices: ["Merge it", "Wait"]))
        XCTAssertThrowsError(try BoardCommand.parse(["escalate", "x", "--option", "a", "--option", "b", "--option", "c", "--option", "d"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["escalate", "x", "--option", String(repeating: "a", count: 41)]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["escalate", "x", "--option", "Yes", "--option", "yes"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["move", "#1", "done", "--option", "Yes"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["reply", "#4", "yes", "--pr", "2"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["ask", "#1", "checks", "--pr", "x"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["show", "#1", "--pr", "2"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["queue", "#1", "#2"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["mergeable", "#1"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["escalate"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["verified", "#1", "great", "it works"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["verified", "#1", "passed"]).get())
        XCTAssertThrowsError(try BoardCommand.parse(["verify", "#1", "now"]).get())
        // Help is not an error: no message, and the command exits 0.
        XCTAssertEqual(BoardCommand.parse(["--help"]), .failure(BoardCommand.Problem("")))
    }

    // MARK: Finding a task

    func testFindsATaskByItsReferenceAddressOrId() {
        var github = task("unify#13", title: "GitHub one")
        github.url = "https://github.com/o/unify/issues/13"
        let redmine = task("4521", title: "Redmine one")
        let jira = task("WEB-7", title: "Jira one")
        let all = [github, redmine, jira]
        XCTAssertEqual(BoardMatch.task("#4521", in: all), .one(redmine))
        XCTAssertEqual(BoardMatch.task("4521", in: all), .one(redmine))
        XCTAssertEqual(BoardMatch.task("web-7", in: all), .one(jira))
        XCTAssertEqual(BoardMatch.task("unify#13", in: all), .one(github))
        XCTAssertEqual(BoardMatch.task("https://github.com/o/unify/issues/13", in: all), .one(github))
        XCTAssertEqual(BoardMatch.task(jira.id.uuidString, in: all), .one(jira))
        XCTAssertEqual(BoardMatch.task(String(jira.id.uuidString.prefix(8)).lowercased(), in: all), .one(jira))
        XCTAssertEqual(BoardMatch.task("13", in: all), .one(github))
        XCTAssertEqual(BoardMatch.task("#7", in: all), .one(jira))
        let other = task("api#13")
        XCTAssertEqual(BoardMatch.task("13", in: all + [other]), .many([github, other]))
        XCTAssertEqual(BoardMatch.task("nothing", in: all), .none)
        // Too short to be taken for an id prefix.
        XCTAssertEqual(BoardMatch.task("ab", in: all), .none)
    }

    func testTheSameReferenceInTwoSpacesIsAmbiguous() {
        let one = task("12", project: UUID())
        let two = task("12", project: UUID())
        XCTAssertEqual(BoardMatch.task("#12", in: [one, two]), .many([one, two]))
    }

    func testFindsAColumnByIdOrName() {
        let columns = BoardColumn.defaults
        XCTAssertEqual(BoardMatch.column("review", in: columns)?.id, "review")
        XCTAssertEqual(BoardMatch.column("in progress", in: columns)?.id, "inProgress")
        XCTAssertNil(BoardMatch.column("Hold", in: columns))
    }

    // MARK: What goes out

    /// What a task carries out of the app is a fixed list of fields. A new one must be added
    /// here on purpose, after checking it is not a note, a reminder, tracked time or a path.
    func testATaskGoesOutWithOnlyTheListedFields() throws {
        let session = BoardSession(id: UUID(), runner: "orca", mac: "This Mac", name: "web-9", repository: "web",
                                   startedAt: Date(), queued: true, state: "working", ask: "May I?", takesReply: true, lastMessage: "Done")
        var pr = TaskPullRequest(slug: "o/web", number: 4)
        pr.state = "open"
        pr.title = "Fix"
        pr.checks = "failing"
        pr.approved = false
        pr.changesRequested = false
        pr.waiting = 1
        pr.conflict = false
        pr.draft = false
        let board = BoardTask(
            id: UUID(), ref: "WEB-9", title: "Title", url: "https://x", space: "Space", spaceId: UUID(), column: "todo",
            columnName: "To Do", role: "backlog", trackerStatus: "New", trackerType: "Bug", assignee: "Me", due: Date(),
            description: "Draft", queueNote: "repository", runOn: "This Mac", suggested: "Small and clear",
            readiness: BoardReadiness(verdict: .blocked, reason: "Waits on #2", blockedBy: "#2", at: Date(), stale: false),
            scout: BoardScout(question: "Does it exist?", state: "done", startedAt: Date(), finishedAt: Date(), answer: "Yes"),
            readyToMerge: "#4: green",
            production: BoardProduction(merges: [.init(
                repository: "o/web", pullRequest: 4, mergedAt: Date(), state: .passed, deployedAt: Date(), via: "deploy",
                verdict: .passed, reason: "Works", onlyUserKnows: true, answer: "Saw it")], open: []),
            sessions: [session],
            pullRequests: [BoardPullRequest(pr)])
        let object = try JSONSerialization.jsonObject(with: BoardCoding.encoder.encode(board)) as! [String: Any]
        XCTAssertEqual(Set(object.keys), [
            "id", "ref", "title", "url", "space", "spaceId", "column", "columnName", "role", "trackerStatus",
            "trackerType", "assignee", "due", "description", "queueNote", "runOn", "suggested", "readiness", "scout",
            "readyToMerge", "production", "sessions", "pullRequests",
        ])
        XCTAssertEqual(Set((object["readiness"] as! [String: Any]).keys), ["verdict", "reason", "blockedBy", "at", "stale"])
        XCTAssertEqual(Set((object["scout"] as! [String: Any]).keys), ["question", "state", "startedAt", "finishedAt", "answer"])
        let production = object["production"] as! [String: Any]
        XCTAssertEqual(Set(production.keys), ["state", "waitingFor", "merges"])
        XCTAssertEqual(Set((production["merges"] as! [[String: Any]])[0].keys),
                       ["repository", "pullRequest", "mergedAt", "state", "deployedAt", "via", "verdict", "reason", "onlyUserKnows", "answer"])
        let sessionKeys = Set(((object["sessions"] as! [[String: Any]])[0]).keys)
        XCTAssertEqual(sessionKeys, ["id", "runner", "mac", "name", "repository", "startedAt", "queued", "state", "ask", "takesReply", "lastMessage"])
    }

    func testOnlySharedSpacesAreSeen() {
        var space = Project(name: "Shared")
        XCTAssertFalse(space.operatorSees)
        space.operatorLevel = OperatorLevel.suggest.rawValue
        XCTAssertTrue(space.operatorSees)
        space.operatorLevel = "something newer"
        XCTAssertFalse(space.operatorSees)
    }

    func testRequestAndReplyRoundTrip() throws {
        let request = BoardRequest(verb: .move, column: "Review", task: "#1")
        let line = try BoardCoding.encoder.encode(request)
        XCTAssertFalse(line.contains(UInt8(ascii: "\n")))
        XCTAssertEqual(try BoardCoding.decoder.decode(BoardRequest.self, from: line), request)
        let reply = BoardReply.failure("Two", candidates: [BoardTaskRef(id: UUID(), ref: "#1", title: "A")])
        XCTAssertEqual(try BoardCoding.decoder.decode(BoardReply.self, from: BoardCoding.encoder.encode(reply)), reply)
    }

    func testTheLogKeepsTheNewestLines() {
        var entries: [OperatorLogEntry] = []
        for i in 0..<(OperatorLog.kept + 5) {
            entries = OperatorLog.appending(OperatorLogEntry(source: .operator, text: "\(i)"), to: entries)
        }
        XCTAssertEqual(entries.count, OperatorLog.kept)
        XCTAssertEqual(entries.last?.text, "\(OperatorLog.kept + 4)")
        XCTAssertEqual(entries.first?.text, "5")
    }

    /// The server and the command against each other, on a socket of the test's own.
    func testServerAnswersTheCommand() throws {
        let path = NSTemporaryDirectory() + "td-\(UUID().uuidString.prefix(6)).sock"
        let server = BoardServer(path: path) { request in
            BoardReply(ok: true, error: nil, columns: [BoardColumnInfo(id: request.verb.rawValue, name: "x", role: "normal", tasks: 0)])
        }
        try server.start()
        defer { server.stop() }
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        // The command is another process in real use; here it runs off the main thread, which
        // the handler needs and `wait` keeps turning.
        let answered = expectation(description: "answer")
        var result: Result<BoardReply, BoardCommand.Problem>?
        DispatchQueue.global().async {
            result = BoardCommand.send(BoardRequest(verb: .columns), to: path)
            answered.fulfill()
        }
        wait(for: [answered], timeout: 10)
        XCTAssertEqual(try result?.get().columns?.first?.id, "columns")
        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertThrowsError(try BoardCommand.send(BoardRequest(verb: .columns), to: path).get())
    }
}
