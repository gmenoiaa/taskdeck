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
    var suggestions: [OperatorSuggestion] = []
    /// Suggestions the user dismissed, by task id string, with the column it was in then. The
    /// same task is not suggested again until it has moved.
    var dismissed: [String: String] = [:]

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

    /// Keeps only what still applies: a suggestion while its task is in the same column, a
    /// dismissal until the task moves. `columns` is each task's column; a task missing from it
    /// is gone, archived or no longer shared.
    func pruned(columns: [UUID: String]) -> OperatorState {
        var copy = self
        copy.suggestions = suggestions.filter { columns[$0.task] == $0.column }
        copy.dismissed = dismissed.filter { key, column in UUID(uuidString: key).flatMap { columns[$0] } == column }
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
