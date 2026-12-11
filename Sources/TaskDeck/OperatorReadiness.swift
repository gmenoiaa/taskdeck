import Foundation

/// What a ticket looked like when the operator judged it: a verdict made before the ticket's
/// status, comments or last update changed is out of date.
struct TicketStamp: Codable, Equatable {
    var status: String?
    var comments: Int
    var updated: String?

    init(status: String?, comments: Int, updated: String?) {
        self.status = status
        self.comments = comments
        self.updated = updated
    }

    init(_ detail: TicketDetail) {
        self.init(status: detail.status, comments: detail.comments.count,
                  updated: detail.meta.first { $0.0 == "Updated" }?.1)
    }
}

/// The operator's judgement of whether a task can be started now.
struct OperatorReadiness: Codable, Equatable, Identifiable {
    enum Verdict: String, Codable, CaseIterable {
        case ready, blocked, unclear

        var label: String {
            switch self {
            case .ready: return "Ready"
            case .blocked: return "Blocked"
            case .unclear: return "Unclear"
            }
        }
    }

    var task: UUID
    var verdict: Verdict
    var reason: String
    /// The ticket it waits on, as the operator named it.
    var blockedBy: String?
    /// The column the task was in.
    var column: String
    /// The ticket as last read when the verdict was given; nil for a task with no ticket.
    var ticket: TicketStamp?
    var at = Date()
    /// When the app first saw it out of date, which is also when the operator was told.
    var staleSince: Date?

    var id: UUID { task }

    /// Out of date: the card moved, or the ticket changed since.
    func isStale(column now: String, ticket current: TicketStamp?) -> Bool {
        if now != column { return true }
        guard let ticket, let current else { return false }
        return ticket != current
    }
}

/// `board ticket`: the ticket as the operator reads it. The task's notes are never part of it.
struct BoardTicket: Codable, Equatable {
    struct Field: Codable, Equatable {
        var name: String
        var value: String
    }

    struct Comment: Codable, Equatable {
        var author: String
        var date: String
        var body: String
    }

    var kind: String?
    var title: String
    var status: String?
    var fields: [Field]
    var description: String
    /// The newest comments, oldest first; `commentCount` says how many there are in all.
    var comments: [Comment]
    var commentCount: Int
    var relations: [TicketRelation]
    /// Why the relations could not be read, when they could not.
    var relationsProblem: String?
    /// Read from the tracker just now, or the copy saved when it last answered.
    var fresh: Bool
    /// Why the tracker could not be read, when the saved copy is all there is.
    var problem: String?

    static let commentsShown = 10
    static let textLimit = 6000
}

struct BoardReadiness: Codable, Equatable {
    var verdict: OperatorReadiness.Verdict
    var reason: String
    var blockedBy: String?
    var at: Date
    /// The card moved or the ticket changed since: judge it again.
    var stale: Bool
}

extension AppStore {
    /// The ticket as last saved, which the app brings up to date on its own every few minutes.
    func ticketStamp(_ task: TaskItem) -> TicketStamp? {
        TicketCache.load(task.id).map { TicketStamp($0.detail) }
    }

    func boardReadiness(_ task: TaskItem) -> BoardReadiness? {
        guard let r = operatorState.readiness(for: task.id) else { return nil }
        return BoardReadiness(verdict: r.verdict, reason: r.reason, blockedBy: r.blockedBy, at: r.at,
                              stale: r.staleSince != nil || r.isStale(column: task.status, ticket: ticketStamp(task)))
    }

    /// Reads the task's ticket again (falling back to the saved copy) with its relations.
    func boardTicket(_ task: TaskItem) async -> BoardTicket {
        let project = project(task.projectId)
        var detail: TicketDetail?
        var problem: String?
        var fresh = false
        if let project, TicketFetcher.canFetch(project: project, task: task) {
            do {
                let fetched = try await TicketFetcher.fetch(project: project, ref: task.ref, url: task.url)
                received(fetched, for: task.id)
                detail = fetched
                fresh = true
            } catch {
                problem = error.localizedDescription
            }
        }
        if detail == nil { detail = TicketCache.load(task.id)?.detail }

        var relations: [TicketRelation] = []
        var relationsProblem: String?
        if let project, TicketFetcher.canFetch(project: project, task: task) {
            do {
                relations = try await TicketRelations.fetch(project: project, task: task)
            } catch {
                relationsProblem = error.localizedDescription
            }
        }
        // A related ticket that is also a task on the board is named by its id, so the operator
        // can `show` it.
        let visible = operatorTasks
        for i in relations.indices {
            let r = relations[i]
            relations[i].task = visible.first { other in
                (r.url.map { !other.url.isEmpty && other.url.caseInsensitiveCompare($0) == .orderedSame } ?? false)
                    || (other.projectId == task.projectId && !other.ref.isEmpty
                        && (other.displayRef.caseInsensitiveCompare(r.ref) == .orderedSame || other.ref.caseInsensitiveCompare(r.ref) == .orderedSame))
            }?.id
        }

        func clip(_ text: String) -> String {
            text.count > BoardTicket.textLimit ? String(text.prefix(BoardTicket.textLimit)) + "…" : text
        }
        guard let detail else {
            let draft = task.ref.isEmpty ? (task.draft ?? "") : ""
            return BoardTicket(kind: nil, title: task.title, status: task.remoteStatus, fields: [],
                               description: clip(draft), comments: [], commentCount: 0, relations: relations,
                               relationsProblem: relationsProblem, fresh: false,
                               problem: problem ?? (task.ref.isEmpty ? nil : "The ticket has not been read yet."))
        }
        let comments = detail.comments.filter { !$0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return BoardTicket(
            kind: detail.kindLabel, title: detail.subject, status: detail.status,
            fields: detail.meta.map { BoardTicket.Field(name: $0.0, value: $0.1) },
            description: clip(detail.description),
            comments: comments.suffix(BoardTicket.commentsShown).map {
                BoardTicket.Comment(author: $0.author, date: $0.date, body: clip($0.body))
            },
            commentCount: comments.count, relations: relations, relationsProblem: relationsProblem,
            fresh: fresh, problem: problem)
    }

    /// `board readiness`. `verdict` nil clears it.
    func setReadiness(_ task: TaskItem, verdict: OperatorReadiness.Verdict?, reason: String,
                      blockedBy: String?) async -> BoardReply {
        guard let verdict else {
            guard operatorState.readiness(for: task.id) != nil else { return BoardReply(ok: true, task: boardTask(task, detailed: false)) }
            setOperatorState { $0.readiness.removeAll { $0.task == task.id } }
            let entry = logOperator(.board, "Cleared the readiness of “\(Self.label(task))”.", task: task.id)
            return BoardReply(ok: true, task: boardTask(task, detailed: false), logged: entry)
        }
        let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure("Say why, in a sentence or two.") }
        let blocker = blockedBy?.trimmingCharacters(in: .whitespacesAndNewlines)
        let record = OperatorReadiness(task: task.id, verdict: verdict, reason: String(text.prefix(600)),
                                       blockedBy: blocker?.isEmpty == false ? String(blocker!.prefix(80)) : nil,
                                       column: task.status, ticket: ticketStamp(task))
        setOperatorState { state in
            state.readiness.removeAll { $0.task == task.id }
            state.readiness.append(record)
        }
        let waits = record.blockedBy.map { " (waits on \($0))" } ?? ""
        let entry = logOperator(.board, "\(verdict.label): “\(Self.label(task))”\(waits). \(record.reason)", task: task.id)
        // The scout's work is done once its answer is judged: its checkout goes.
        await removeFinishedScouts(of: task.id)
        guard let updated = self.task(task.id) else { return .failure("The task went away.") }
        return BoardReply(ok: true, task: boardTask(updated, detailed: false), logged: entry)
    }

    /// Marks verdicts that went out of date and tells the operator once for each. Reading the
    /// saved tickets costs a file each, so this runs at most every half minute.
    func checkReadiness() {
        guard !operatorState.readiness.isEmpty, Date().timeIntervalSince(readinessCheckedAt) >= 30 else { return }
        readinessCheckedAt = Date()
        let byId = Dictionary(uniqueKeysWithValues: operatorTasks.map { ($0.id, $0) })
        var newlyStale: [(OperatorReadiness, TaskItem, String)] = []
        for r in operatorState.readiness where r.staleSince == nil {
            guard let task = byId[r.task] else { continue }
            let current = ticketStamp(task)
            guard r.isStale(column: task.status, ticket: current) else { continue }
            let why = task.status != r.column ? "the card moved to \(column(task.status)?.displayName ?? task.status)"
                : "its ticket changed (\(Self.ticketChange(from: r.ticket, to: current)))"
            newlyStale.append((r, task, why))
        }
        guard !newlyStale.isEmpty else { return }
        let ids = Set(newlyStale.map(\.0.task))
        setOperatorState { state in
            for i in state.readiness.indices where ids.contains(state.readiness[i].task) {
                state.readiness[i].staleSince = Date()
            }
        }
        for (r, task, why) in newlyStale {
            operatorEvents.add(.readinessStale, task: BoardTaskRef(id: task.id, ref: task.displayRef, title: task.title),
                               detail: "Your “\(r.verdict.rawValue)” verdict is out of date: \(why).")
        }
    }

    nonisolated static func ticketChange(from old: TicketStamp?, to new: TicketStamp?) -> String {
        guard let old, let new else { return "read again" }
        var parts: [String] = []
        if old.status != new.status { parts.append("status \(old.status ?? "none") → \(new.status ?? "none")") }
        if new.comments > old.comments {
            let n = new.comments - old.comments
            parts.append("\(n) new comment\(n == 1 ? "" : "s")")
        }
        if parts.isEmpty { parts.append("updated") }
        return parts.joined(separator: ", ")
    }
}
