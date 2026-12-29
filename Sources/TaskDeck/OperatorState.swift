import Foundation

/// A task the operator suggests starting, and why. It holds while the task stays in the column
/// it was suggested in.
struct OperatorSuggestion: Codable, Equatable, Identifiable {
    var task: UUID
    var reason: String
    var column: String
    var at = Date()

    var id: UUID { task }
}

/// What the operator is on this Mac: its session and its suggestions. Kept beside `data.json` in
/// `operator-state.json`, never synced: the operator runs on one Mac, and its suggestions are
/// for the person at that Mac.
struct OperatorState: Codable, Equatable {
    var session: AgentSession?
    /// The user stopped it: it is not started again (`OperatorRevival`) until they start it.
    var stoppedByUser: Bool?
    var suggestions: [OperatorSuggestion] = []
    /// Suggestions the user dismissed, by task id string, with the column it was in then. The
    /// same task is not suggested again until it has moved.
    var dismissed: [String: String] = [:]
    /// The operator's verdicts on whether tasks can start.
    var readiness: [OperatorReadiness] = []
    /// Read-only sessions the operator started to look into a task, newest last.
    var scouts: [OperatorScout] = []
    /// When the operator queued tasks itself, for its daily budget (the last week kept).
    var queued: [Date] = []
    /// Pull requests it said are ready to merge.
    var mergeable: [OperatorMergeable] = []
    /// When it last asked for the user, so it does not nag.
    var escalations: [OperatorEscalation] = []
    /// Merged pull requests followed to production, and the verdicts on them.
    var deploys: [OperatorDeploy] = []
    var verifications: [OperatorVerification] = []
    /// The notices it sent the user, newest last, so one missed as a banner can still be read
    /// and answered in the app (`OperatorNoticesList`).
    var notices: [OperatorNoticeRecord] = []

    init() {}

    /// By hand so that a file written before a field existed still loads, session included.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        session = try c.decodeIfPresent(AgentSession.self, forKey: .session)
        stoppedByUser = try c.decodeIfPresent(Bool.self, forKey: .stoppedByUser)
        suggestions = try c.decodeIfPresent([OperatorSuggestion].self, forKey: .suggestions) ?? []
        dismissed = try c.decodeIfPresent([String: String].self, forKey: .dismissed) ?? [:]
        readiness = try c.decodeIfPresent([OperatorReadiness].self, forKey: .readiness) ?? []
        scouts = try c.decodeIfPresent([OperatorScout].self, forKey: .scouts) ?? []
        queued = try c.decodeIfPresent([Date].self, forKey: .queued) ?? []
        mergeable = try c.decodeIfPresent([OperatorMergeable].self, forKey: .mergeable) ?? []
        escalations = try c.decodeIfPresent([OperatorEscalation].self, forKey: .escalations) ?? []
        deploys = try c.decodeIfPresent([OperatorDeploy].self, forKey: .deploys) ?? []
        verifications = try c.decodeIfPresent([OperatorVerification].self, forKey: .verifications) ?? []
        notices = try c.decodeIfPresent([OperatorNoticeRecord].self, forKey: .notices) ?? []
    }

    static var url: URL { BoardCoding.folder.appendingPathComponent("operator-state.json") }

    static func load(from url: URL = url) -> OperatorState {
        guard let data = try? Data(contentsOf: url),
              let state = try? BoardCoding.decoder.decode(OperatorState.self, from: data) else { return OperatorState() }
        return state
    }

    func save(to url: URL = url) {
        guard let data = try? BoardCoding.encoder.encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func suggestion(for task: UUID) -> OperatorSuggestion? { suggestions.first { $0.task == task } }
    func readiness(for task: UUID) -> OperatorReadiness? { readiness.first { $0.task == task } }
    /// The task's newest scout.
    func scout(for task: UUID) -> OperatorScout? { scouts.last { $0.task == task && !$0.isVerifier } }

    /// Keeps only what still applies: a suggestion while its task is in the same column, a
    /// dismissal until the task moves, a verdict while the task is shared. Scouts stay: their
    /// checkouts are still to be removed. `columns` is each task's column; a task missing from it
    /// is gone, archived or no longer shared.
    func pruned(columns: [UUID: String]) -> OperatorState {
        var copy = self
        copy.suggestions = suggestions.filter { columns[$0.task] == $0.column }
        copy.dismissed = dismissed.filter { key, column in UUID(uuidString: key).flatMap { columns[$0] } == column }
        // A verdict stays while the task is on the board, out of date once it moves.
        copy.readiness = readiness.filter { columns[$0.task] != nil }
        return copy
    }
}

extension AppStore {
    func setOperatorState(_ change: (inout OperatorState) -> Void) {
        var copy = operatorState
        change(&copy)
        guard copy != operatorState else { return }
        operatorState = copy
        copy.save()
    }

    func pruneOperatorSuggestions() {
        let columns = Dictionary(uniqueKeysWithValues: operatorTasks.map { ($0.id, $0.status) })
        let pruned = operatorState.pruned(columns: columns)
        if pruned != operatorState { setOperatorState { $0 = pruned } }
        pruneMergeable()
    }

    /// `board suggest`. Refused for a task the user already turned down in this column.
    func suggestOperator(_ task: TaskItem, reason: String) -> BoardReply {
        let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure("Say why, in a sentence or two.") }
        if operatorState.dismissed[task.id.uuidString] == task.status {
            return .failure("The user dismissed the suggestion for this task. Suggest it again only after it moves to another column.")
        }
        let suggestion = OperatorSuggestion(task: task.id, reason: String(text.prefix(600)), column: task.status)
        setOperatorState { state in
            state.suggestions.removeAll { $0.task == task.id }
            state.suggestions.append(suggestion)
        }
        let entry = logOperator(.board, "Suggested starting “\(Self.label(task))”: \(suggestion.reason)", task: task.id)
        return BoardReply(ok: true, task: boardTask(task, detailed: false), logged: entry)
    }

    func unsuggestOperator(_ task: TaskItem) -> BoardReply {
        guard operatorState.suggestion(for: task.id) != nil else { return BoardReply(ok: true, task: boardTask(task, detailed: false)) }
        setOperatorState { $0.suggestions.removeAll { $0.task == task.id } }
        let entry = logOperator(.board, "Took back the suggestion for “\(Self.label(task))”.", task: task.id)
        return BoardReply(ok: true, task: boardTask(task, detailed: false), logged: entry)
    }

    /// The user's answer to a suggestion on the card. Queueing is the user's own move, so it
    /// asks about the ticket's status like any drag.
    func answerSuggestion(_ id: UUID, queue: Bool) {
        guard let task = task(id) else { return }
        setOperatorState { state in
            state.suggestions.removeAll { $0.task == id }
            if !queue { state.dismissed[id.uuidString] = task.status }
        }
        if queue, let column = queueColumn {
            logOperator(.board, "You queued “\(Self.label(task))” from the operator's suggestion.", task: id)
            move(id, to: column.id)
        } else {
            logOperator(.board, "You dismissed the suggestion for “\(Self.label(task))”.", task: id)
        }
    }
}

/// One notice the operator sent: what it said, what its buttons point at, and what the user did.
struct OperatorNoticeRecord: Codable, Identifiable, Equatable {
    var id = UUID()
    var at = Date()
    var kind: String
    var title: String
    var subtitle: String?
    var body: String
    var task: UUID?
    var space: UUID?
    var link: URL?
    var session: String?
    var choices: [String]?
    /// What the user answered, picked or typed, here or on the banner.
    var answer: String?
    var answeredAt: Date?
    /// Put away without an answer, with its cross or Clear all.
    var dismissed: Bool?
    /// The bell's rows (`WaitingItem.id`) this notice stands for (`OperatorHold`): not listed
    /// beside it while it waits.
    var covers: [String]?

    /// How many are kept.
    static let kept = 50

    var notice: Notifier.OperatorNotice? { Notifier.OperatorNotice(rawValue: kind) }
    /// Still waiting on the user: it asked something, and was neither answered nor put away.
    var open: Bool {
        answer == nil && dismissed != true && (notice == .escalate || !(choices ?? []).isEmpty)
    }

    var buttons: Notifier.OperatorButtons? {
        notice.map { Notifier.OperatorButtons(kind: $0, task: task, space: space, link: link, session: session, record: id) }
    }
}
