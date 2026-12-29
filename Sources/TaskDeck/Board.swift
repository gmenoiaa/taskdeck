import Foundation

/// How far an operator session may go in a space (`Project.operatorLevel`): `suggest` reads,
/// waits for news, judges, suggests and writes in the log; `act` also moves cards; `work` also
/// queues tasks for agents and sends sessions the fixed pull request messages. A build that does
/// not know a level reads it as off, the safe side, so a new one needs no new data version.
enum OperatorLevel: String, Codable, CaseIterable, Identifiable {
    case off, suggest, act, work
    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return "Off"
        case .suggest: return "Suggest"
        case .act: return "Suggest and move cards"
        case .work: return "Suggest, move cards and run work"
        }
    }

    var movesCards: Bool { self == .act || self == .work }
    var runsWork: Bool { self == .work }
}

extension Project {
    var operatorAccess: OperatorLevel { OperatorLevel(rawValue: operatorLevel ?? "") ?? .off }
    /// Whether the board command shows this space at all.
    var operatorSees: Bool { operatorAccess != .off }
}

/// One request to the running app's board, as one line of JSON over `board.sock`
/// (`BoardServer`). The verbs are fixed: this list is everything an outside process may do.
struct BoardRequest: Codable, Equatable {
    static let version = 1

    enum Verb: String, Codable, CaseIterable {
        case spaces, columns, list, show, move, log, wait, suggest, unsuggest, ticket, readiness, scout
        case queue, ask, pr, mergeable, escalate
        case verify, verified
        case reply
    }

    /// `wait` gives up after this many seconds without news, unless told otherwise. Under the
    /// ten minutes Claude Code lets a command run in the foreground.
    static let waitDefault = 540
    static let waitLimit = 1800

    var v = BoardRequest.version
    var verb: Verb
    var space: String?
    var column: String?
    var task: String?
    var text: String?
    /// `wait`: the cursor the last `wait` returned.
    var since: String?
    /// `wait`: seconds to wait for news.
    var timeout: Int?
    /// `readiness`: ready, blocked, unclear, or clear to take it back.
    var verdict: String?
    /// `readiness`: the ticket the task waits on.
    var blockedBy: String?
    /// `scout`, `queue`: the repository, by name.
    var repo: String?
    /// `ask`, `pr`, `mergeable`: the pull request's number, when the task has several.
    var pr: Int?
    /// `ask`: what to ask (`PullRequestAsk`, or `TicketCommentAsk.name`).
    var kind: String?
    /// `reply`: which of the task's sessions, by name, when more than one waits.
    var session: String?
    /// `escalate`, `mergeable`, `verified`: answers the user can pick on the notification
    /// (`OperatorChoices`). The pick comes back to the operator as `userSays` news.
    var choices: [String]?
}

/// The answer: `ok` with whatever the verb returns, or an error the command prints.
struct BoardReply: Codable, Equatable {
    var ok: Bool
    var error: String?
    /// Tasks a reference matched when it named more than one.
    var candidates: [BoardTaskRef]?
    var spaces: [BoardSpace]?
    var columns: [BoardColumnInfo]?
    var tasks: [BoardTask]?
    var task: BoardTask?
    var ticket: BoardTicket?
    var pullRequest: BoardPullRequestDetail?
    var logged: OperatorLogEntry?
    /// `wait`: the news, oldest first, and the cursor to pass to the next `wait`.
    var events: [OperatorEvent]?
    var cursor: String?
    /// `wait`: TaskDeck restarted since the cursor was given, so news in between may be missing.
    var restarted: Bool?

    static func failure(_ message: String, candidates: [BoardTaskRef]? = nil) -> BoardReply {
        BoardReply(ok: false, error: message, candidates: candidates)
    }
}

struct BoardSpace: Codable, Equatable {
    var id: UUID
    var name: String
    var tracker: String
    var access: OperatorLevel
}

struct BoardColumnInfo: Codable, Equatable {
    var id: String
    var name: String
    var role: String
    var tasks: Int
}

struct BoardTaskRef: Codable, Equatable {
    var id: UUID
    var ref: String
    var title: String
}

/// A task as an operator sees it. Built field by field from `TaskItem`, never the saved task
/// itself: the notes, reminders, tracked time, paths and Claude homes stay in the app.
struct BoardTask: Codable, Equatable {
    var id: UUID
    var ref: String
    var title: String
    var url: String?
    var space: String
    var spaceId: UUID?
    var column: String
    var columnName: String
    var role: String
    var trackerStatus: String?
    var trackerType: String?
    var assignee: String?
    var due: Date?
    /// The description written in TaskDeck for a task with no ticket. Only `show` sends it.
    var description: String?
    /// Why the agent queue is not starting it.
    var queueNote: String?
    /// The Mac the agent queue starts it on, by name.
    var runOn: String?
    /// Why the operator suggested starting it, while that suggestion stands.
    var suggested: String?
    /// The operator's verdict on whether it can start.
    var readiness: BoardReadiness?
    /// The newest scout that looked into it.
    var scout: BoardScout?
    /// Why the operator said its pull request is ready to merge, while that still holds.
    var readyToMerge: String?
    /// Its merges on the way to production and what is still missing, in spaces that check it.
    var production: BoardProduction?
    var sessions: [BoardSession]
    var pullRequests: [BoardPullRequest]
}

struct BoardSession: Codable, Equatable {
    var id: UUID
    var runner: String
    var mac: String
    var name: String
    var repository: String
    var startedAt: Date
    var queued: Bool
    /// `SessionStatus.Kind`, or "unknown" while its runner has not answered.
    var state: String
    /// What it is stopped on, a question or a permission.
    var ask: String?
    /// Its turn is over and it waits for typed text: what `reply` can answer. Only on this Mac.
    var takesReply: Bool?
    /// The gist of its last answer. Only `show` sends it.
    var lastMessage: String?
}

struct BoardPullRequest: Codable, Equatable {
    var repository: String
    var number: Int
    var url: String?
    var title: String?
    var state: String?
    var draft: Bool?
    var checks: String?
    var approved: Bool?
    var changesRequested: Bool?
    var waiting: Int?
    var unresolved: Int?
    var sonarIssues: Int?
    var conflict: Bool?
    var attention: String?

    init(_ pr: TaskPullRequest) {
        repository = pr.slug
        number = pr.number
        url = pr.url?.absoluteString
        title = pr.title
        state = pr.state
        draft = pr.draft
        checks = pr.checks
        approved = pr.approved
        changesRequested = pr.changesRequested
        waiting = pr.waiting
        unresolved = pr.unresolved
        sonarIssues = pr.sonarIssues
        conflict = pr.conflict
        attention = pr.attention
    }
}

/// Finding the task a command names: its ticket reference ("#123", "ABC-12", "repo#4"), its
/// address, or the start of its id.
enum BoardMatch {
    enum Result: Equatable {
        case one(TaskItem)
        case none
        case many([TaskItem])
    }

    static func task(_ query: String, in tasks: [TaskItem]) -> Result {
        let wanted = query.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return .none }
        let lower = wanted.lowercased()
        if let id = UUID(uuidString: wanted), let task = tasks.first(where: { $0.id == id }) { return .one(task) }
        let bare = lower.hasPrefix("#") ? String(lower.dropFirst()) : lower
        let byRef = tasks.filter { task in
            guard !task.ref.isEmpty else { return false }
            return task.ref.lowercased() == bare || task.displayRef.lowercased() == lower
                || (!task.url.isEmpty && task.url.lowercased() == lower)
        }
        if !byRef.isEmpty { return byRef.count == 1 ? .one(byRef[0]) : .many(byRef) }
        // A bare number for a ticket that names its repository or project ("13143" for
        // "unify#13143"): what an agent reading a branch or a pull request tends to write.
        if let number = Int(bare), !bare.isEmpty {
            let byNumber = tasks.filter { $0.refProject != nil && $0.refNumber == number }
            if !byNumber.isEmpty { return byNumber.count == 1 ? .one(byNumber[0]) : .many(byNumber) }
        }
        // An id prefix: short enough to type, long enough not to match by chance.
        guard lower.count >= 4, lower.allSatisfy({ $0.isHexDigit || $0 == "-" }) else { return .none }
        let byId = tasks.filter { $0.id.uuidString.lowercased().hasPrefix(lower) }
        switch byId.count {
        case 0: return .none
        case 1: return .one(byId[0])
        default: return .many(byId)
        }
    }

    static func column(_ query: String, in columns: [BoardColumn]) -> BoardColumn? {
        let wanted = query.trimmingCharacters(in: .whitespaces)
        return columns.first { $0.id == wanted }
            ?? columns.first { $0.displayName.caseInsensitiveCompare(wanted) == .orderedSame }
    }

    static func space(_ query: String, in projects: [Project]) -> Project? {
        let wanted = query.trimmingCharacters(in: .whitespaces)
        if let id = UUID(uuidString: wanted) { return projects.first { $0.id == id } }
        return projects.first { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
    }
}

/// Whether this Mac lets an operator use the board (`BoardServer`). Per Mac, in `UserDefaults`:
/// the socket only ever serves this Mac's own processes.
enum BoardAccess {
    static let key = "operatorBoard"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: key) }
}

extension AppStore {
    /// The tasks an operator may see: not archived, in a space with the operator on.
    var operatorTasks: [TaskItem] {
        let seen = Set(projects.filter(\.operatorSees).map(\.id))
        // A review is not on the board, so not the operator's to see or move.
        return tasks.filter { !$0.archived && !$0.isReview && $0.projectId.map(seen.contains) == true }
    }

    func boardTask(_ task: TaskItem, detailed: Bool) -> BoardTask {
        let column = column(task.status)
        let hostName: (String?) -> String = { [hosts] id in
            guard let id, id != Machine.id else { return "This Mac" }
            return hosts[id]?.name ?? id
        }
        let sessions = sessions(of: task).map { session -> BoardSession in
            let status = status(of: session)
            return BoardSession(
                id: session.id, runner: session.runnerId, mac: hostName(session.host), name: session.name,
                repository: session.repoName, startedAt: session.startedAt, queued: session.queued == true,
                state: status?.kind.rawValue ?? "unknown", ask: status?.ask,
                takesReply: status.map { canReply(to: session, status: $0) && !session.isRemote } == true ? true : nil,
                lastMessage: detailed ? status?.summary : nil)
        }
        return BoardTask(
            id: task.id, ref: task.displayRef, title: task.title, url: task.url.isEmpty ? nil : task.url,
            space: project(task.projectId)?.name ?? "", spaceId: task.projectId,
            column: task.status, columnName: column?.displayName ?? task.status,
            role: (column?.role ?? .normal).rawValue,
            trackerStatus: task.remoteStatus, trackerType: task.remoteType, assignee: task.remoteAssignee,
            due: task.due,
            description: detailed && task.ref.isEmpty ? task.draft : nil,
            queueNote: task.queueNote,
            runOn: task.runOn.map { hostName($0) },
            suggested: operatorState.suggestion(for: task.id)?.reason,
            readiness: boardReadiness(task),
            scout: boardScout(task, detailed: detailed),
            readyToMerge: mergeableMark(task).map { "#\($0.number): \($0.reason)" },
            production: boardProduction(task, detailed: detailed),
            sessions: sessions,
            pullRequests: task.pullRequestList.map(BoardPullRequest.init))
    }

    /// Answers one request from `board.sock`. Reads are not logged (an operator reads all the
    /// time); every change is, by the app, whatever the caller says about it.
    func answer(board request: BoardRequest) async -> BoardReply {
        guard BoardAccess.enabled else { return .failure("The board is not shared on this Mac (Settings, Agents).") }
        guard request.v == BoardRequest.version else {
            return .failure("This TaskDeck speaks board version \(BoardRequest.version), not \(request.v). Use the TaskDeck command inside the running app.")
        }
        let visible = operatorTasks
        func find(_ query: String?) -> Swift.Result<TaskItem, BoardFailure> {
            guard let query, !query.isEmpty else { return .failure(BoardFailure("Name a task.")) }
            switch BoardMatch.task(query, in: visible) {
            case .one(let task): return .success(task)
            case .none: return .failure(BoardFailure("No task “\(query)” in a space shared with the operator."))
            case .many(let tasks):
                return .failure(BoardFailure("“\(query)” matches \(tasks.count) tasks; use the id.",
                                             candidates: tasks.map { BoardTaskRef(id: $0.id, ref: $0.displayRef, title: $0.title) }))
            }
        }

        switch request.verb {
        case .spaces:
            return BoardReply(ok: true, spaces: projects.filter(\.operatorSees).map {
                BoardSpace(id: $0.id, name: $0.name, tracker: $0.kind.rawValue, access: $0.operatorAccess)
            })

        case .columns:
            return BoardReply(ok: true, columns: columns.map { column in
                BoardColumnInfo(id: column.id, name: column.displayName, role: column.role.rawValue,
                                tasks: visible.filter { $0.status == column.id }.count)
            })

        case .list:
            var list = visible
            if let name = request.space {
                guard let space = BoardMatch.space(name, in: projects.filter(\.operatorSees)) else {
                    return .failure("No space “\(name)” shared with the operator.")
                }
                list = list.filter { $0.projectId == space.id }
            }
            if let name = request.column {
                guard let column = BoardMatch.column(name, in: columns) else { return .failure("No column “\(name)”.") }
                list = list.filter { $0.status == column.id }
            }
            let place = Dictionary(uniqueKeysWithValues: columns.enumerated().map { ($1.id, $0) })
            list.sort { (place[$0.status] ?? .max, $0.order) < (place[$1.status] ?? .max, $1.order) }
            return BoardReply(ok: true, tasks: list.map { boardTask($0, detailed: false) })

        case .show:
            switch find(request.task) {
            case .failure(let failure): return failure.reply
            case .success(let task): return BoardReply(ok: true, task: boardTask(task, detailed: true))
            }

        case .move:
            let task: TaskItem
            switch find(request.task) {
            case .failure(let failure): return failure.reply
            case .success(let found): task = found
            }
            guard let name = request.column, let column = BoardMatch.column(name, in: columns) else {
                return .failure("No column “\(request.column ?? "")”.")
            }
            guard project(task.projectId)?.operatorAccess.movesCards == true else {
                return .failure("Moving cards in this space needs “Suggest and move cards” (Edit space, Operator). Suggest it instead.")
            }
            guard task.status != column.id else { return BoardReply(ok: true, task: boardTask(task, detailed: false)) }
            let from = self.column(task.status)?.displayName ?? task.status
            operatorMove(task.id, to: column.id)
            observeOperatorBoard(quiet: [task.id])
            let entry = logOperator(.board, "Moved “\(Self.label(task))” from \(from) to \(column.displayName).", task: task.id)
            guard let moved = self.task(task.id) else { return .failure("The task went away.") }
            return BoardReply(ok: true, task: boardTask(moved, detailed: false), logged: entry)

        case .log:
            let text = (request.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return .failure("Nothing to write.") }
            var taskId: UUID?
            if request.task != nil {
                switch find(request.task) {
                case .failure(let failure): return failure.reply
                case .success(let task): taskId = task.id
                }
            }
            return BoardReply(ok: true, logged: logOperator(.operator, text, task: taskId))

        case .wait:
            let timeout = min(max(request.timeout ?? BoardRequest.waitDefault, 1), BoardRequest.waitLimit)
            guard operatorWaits < 4 else { return .failure("Four waits are already open. Wait in one place only.") }
            return await waitForOperatorEvents(since: request.since, timeout: timeout)

        case .suggest:
            switch find(request.task) {
            case .failure(let failure): return failure.reply
            case .success(let task): return suggestOperator(task, reason: request.text ?? "")
            }

        case .unsuggest:
            switch find(request.task) {
            case .failure(let failure): return failure.reply
            case .success(let task): return unsuggestOperator(task)
            }

        case .ticket:
            switch find(request.task) {
            case .failure(let failure): return failure.reply
            case .success(let task): return BoardReply(ok: true, task: boardTask(task, detailed: false), ticket: await boardTicket(task))
            }

        case .readiness:
            let task: TaskItem
            switch find(request.task) {
            case .failure(let failure): return failure.reply
            case .success(let found): task = found
            }
            if request.verdict == "clear" { return await setReadiness(task, verdict: nil, reason: "", blockedBy: nil) }
            guard let verdict = request.verdict.flatMap(OperatorReadiness.Verdict.init(rawValue:)) else {
                return .failure("The verdict is ready, blocked or unclear.")
            }
            return await setReadiness(task, verdict: verdict, reason: request.text ?? "", blockedBy: request.blockedBy)

        case .scout:
            switch find(request.task) {
            case .failure(let failure): return failure.reply
            case .success(let task): return await startScout(task, question: request.text ?? "", repository: request.repo)
            }

        case .queue:
            switch find(request.task) {
            case .failure(let failure): return failure.reply
            case .success(let task): return await operatorQueue(task, repository: request.repo)
            }

        case .ask:
            if request.kind == TicketCommentAsk.name {
                switch find(request.task) {
                case .failure(let failure): return failure.reply
                case .success(let task): return await operatorAskAboutComment(task)
                }
            }
            guard let kind = request.kind.flatMap(PullRequestAsk.init(rawValue:)) else {
                return .failure("Ask checks, conflict, feedback, approved or comment.")
            }
            switch find(request.task) {
            case .failure(let failure): return failure.reply
            case .success(let task): return await operatorAsk(task, kind: kind, number: request.pr)
            }

        case .reply:
            switch find(request.task) {
            case .failure(let failure): return failure.reply
            case .success(let task): return await operatorReply(task, session: request.session, text: request.text ?? "")
            }

        case .pr:
            switch find(request.task) {
            case .failure(let failure): return failure.reply
            case .success(let task): return await operatorReadPullRequest(task, number: request.pr)
            }

        case .mergeable:
            switch find(request.task) {
            case .failure(let failure): return failure.reply
            case .success(let task): return operatorMergeable(task, number: request.pr, reason: request.text ?? "", choices: request.choices ?? [])
            }

        case .escalate:
            var task: TaskItem?
            if request.task != nil {
                switch find(request.task) {
                case .failure(let failure): return failure.reply
                case .success(let found): task = found
                }
            }
            return operatorEscalate(task, reason: request.text ?? "", choices: request.choices ?? [])

        case .verify:
            switch find(request.task) {
            case .failure(let failure): return failure.reply
            case .success(let task): return await startVerifier(task, number: request.pr)
            }

        case .verified:
            guard let verdict = request.verdict.flatMap(VerifyVerdict.init(rawValue:)) else {
                return .failure("The verdict is passed, failed or unclear.")
            }
            switch find(request.task) {
            case .failure(let failure): return failure.reply
            case .success(let task):
                return await recordVerification(task, verdict: verdict, reason: request.text ?? "", number: request.pr, choices: request.choices ?? [])
            }
        }
    }

    static func label(_ task: TaskItem) -> String {
        task.displayRef.isEmpty ? task.title : "\(task.displayRef) \(task.title)"
    }
}

struct BoardFailure: Error {
    var message: String
    var candidates: [BoardTaskRef]?
    init(_ message: String, candidates: [BoardTaskRef]? = nil) {
        self.message = message
        self.candidates = candidates
    }
    var reply: BoardReply { .failure(message, candidates: candidates) }
}

/// The encoder and decoder both ends use: one line each way, dates as ISO 8601.
enum BoardCoding {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// TaskDeck's folder, beside `data.json`. Worked out here rather than from `AppStore.dataURL`,
    /// which belongs to the main actor and the server's threads cannot reach.
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TaskDeck", isDirectory: true)
    }

    static var socketURL: URL { folder.appendingPathComponent("board.sock") }
}
