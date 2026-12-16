import Foundation

/// News on the board that an operator may want to act on. `board wait` returns these, so the
/// operator sleeps until something happens instead of reading the board over and over.
struct OperatorEvent: Codable, Equatable {
    enum Kind: String, Codable {
        /// A task appeared in a shared space.
        case taskAdded
        /// A task changed column, by the user or the app (not by the operator's own `move`).
        case taskMoved
        /// A session that was working stopped, finished or opened a pull request.
        case sessionStopped
        /// A session that was working stopped on a question or a permission.
        case sessionAsks
        case checksFailed, feedback, approved, conflict, merged, closed
        /// The agent queue has a free slot again.
        case queueFree
        /// A readiness verdict went out of date: the card moved or its ticket changed.
        case readinessStale
        /// A scout session finished; `show` has its whole answer.
        case scoutDone
        /// A merged pull request reached production, by the space's rule.
        case deployed
        /// A verifier finished; `show` has its whole answer.
        case verifyDone
        /// Somebody else commented on the task's ticket.
        case ticketComment
        /// The user answered one of the operator's notices; `detail` is what they typed.
        case userSays
    }

    var seq: Int
    var at: Date
    var kind: Kind
    var task: BoardTaskRef?
    var detail: String
}

/// What the events are worked out from: the parts of a task that make news, so two looks at the
/// board can be compared without keeping the tasks themselves.
struct OperatorTaskSignal: Equatable {
    struct PullRequest: Equatable {
        var state: String?
        var checks: String?
        var approved: Bool?
        var waiting: Int?
        var unresolved: Int?
        var sonarIssues: Int?
        var conflict: Bool?
        var headSha: String?
    }

    struct Session: Equatable {
        var name: String
        var kind: SessionStatus.Kind?
        var asks: Bool
    }

    var ref: BoardTaskRef
    var column: String
    var sessions: [UUID: Session]
    var pullRequests: [String: PullRequest]
    /// The last comment told about on the ticket (`TicketCommentMarks.news`).
    var comment: TicketCommentNews?
}

enum OperatorEvents {
    /// What changed between two looks at the board, as events without their numbers.
    /// A task new to `new` is news; one gone (archived, deleted, no longer shared) is not.
    static func changes(from old: [UUID: OperatorTaskSignal], to new: [UUID: OperatorTaskSignal],
                        columnName: (String) -> String) -> [(OperatorEvent.Kind, BoardTaskRef?, String)] {
        var found: [(OperatorEvent.Kind, BoardTaskRef?, String)] = []
        for (id, now) in new.sorted(by: { $0.value.ref.ref < $1.value.ref.ref }) {
            guard let before = old[id] else {
                found.append((.taskAdded, now.ref, "New task in \(columnName(now.column))."))
                continue
            }
            if before.column != now.column {
                found.append((.taskMoved, now.ref, "Moved from \(columnName(before.column)) to \(columnName(now.column))."))
            }
            for (sessionId, session) in now.sessions {
                guard let was = before.sessions[sessionId]?.kind, was == .working || was == .monitoring,
                      let kind = session.kind, kind != was else { continue }
                switch kind {
                case .yourTurn where session.asks:
                    found.append((.sessionAsks, now.ref, "Session \(session.name) stopped on a question or a permission."))
                case .yourTurn, .idle, .prOpen, .prMerged, .prClosed:
                    let how = kind == .yourTurn ? "stopped and waits for an answer"
                        : kind == .idle ? "stopped" : "stopped with its pull request \(kind == .prOpen ? "open" : kind == .prMerged ? "merged" : "closed")"
                    found.append((.sessionStopped, now.ref, "Session \(session.name) \(how)."))
                case .working, .monitoring, .gone:
                    break
                }
            }
            if let comment = now.comment, comment.at > (before.comment?.at ?? .distantPast) {
                // Who wrote it, never their words: those are read with `ticket`, as the ticket's.
                let merged = now.pullRequests.values.contains { $0.state == "merged" }
                found.append((.ticketComment, now.ref, "New comment by \(comment.author) on the ticket\(merged ? ", which has a merged pull request" : "")."))
            }
            for (key, pr) in now.pullRequests {
                let was = before.pullRequests[key] ?? OperatorTaskSignal.PullRequest()
                if pr.state != was.state, pr.state == "merged" {
                    found.append((.merged, now.ref, "Pull request \(key) was merged."))
                    continue
                }
                if pr.state != was.state, pr.state == "closed" {
                    found.append((.closed, now.ref, "Pull request \(key) was closed without merging."))
                    continue
                }
                guard pr.state == "open" else { continue }
                if pr.checks == "failing", was.checks != "failing" || was.headSha != pr.headSha {
                    found.append((.checksFailed, now.ref, "Checks failed on \(key)."))
                }
                if (pr.waiting ?? 0) > (was.waiting ?? 0) || (pr.unresolved ?? 0) > (was.unresolved ?? 0) {
                    found.append((.feedback, now.ref, "New review or comment on \(key)."))
                }
                if let issues = pr.sonarIssues, issues > (was.sonarIssues ?? 0) {
                    found.append((.feedback, now.ref, "SonarQube has \(issues) open issue\(issues == 1 ? "" : "s") on \(key)."))
                }
                if pr.approved == true, was.approved != true {
                    found.append((.approved, now.ref, "\(key) was approved."))
                }
                if pr.conflict == true, was.conflict != true {
                    found.append((.conflict, now.ref, "\(key) has a merge conflict."))
                }
            }
        }
        return found
    }
}

/// The events of this run of the app, numbered. A cursor is "<run>:<number>": after a restart
/// the numbers start again, and an old cursor is known for one of another run.
final class OperatorEventLog {
    static let kept = 500

    let run = String(UUID().uuidString.prefix(8)).lowercased()
    private(set) var events: [OperatorEvent] = []
    private(set) var last = 0
    /// The board as last looked at; nil before the first look, which only sets it.
    var baseline: [UUID: OperatorTaskSignal]?
    var freeSlots: Int?

    var cursor: String { "\(run):\(last)" }

    func add(_ kind: OperatorEvent.Kind, task: BoardTaskRef?, detail: String, at date: Date = Date()) {
        last += 1
        events.append(OperatorEvent(seq: last, at: date, kind: kind, task: task, detail: detail))
        if events.count > Self.kept { events.removeFirst(events.count - Self.kept) }
    }

    /// The number a cursor stands for in this run; nil for one of another run or none at all.
    func position(of cursor: String?) -> Int? {
        guard let cursor else { return nil }
        let parts = cursor.split(separator: ":")
        guard parts.count == 2, parts[0] == run, let number = Int(parts[1]) else { return nil }
        return number
    }

    func events(after number: Int) -> [OperatorEvent] {
        events.filter { $0.seq > number }
    }
}

extension AppStore {
    /// The board as the events compare it: shared spaces only.
    func operatorSignals() -> [UUID: OperatorTaskSignal] {
        var signals: [UUID: OperatorTaskSignal] = [:]
        for task in operatorTasks {
            var sessions: [UUID: OperatorTaskSignal.Session] = [:]
            for session in self.sessions(of: task) {
                let status = status(of: session)
                sessions[session.id] = .init(name: session.name, kind: status?.kind, asks: status?.ask != nil)
            }
            var prs: [String: OperatorTaskSignal.PullRequest] = [:]
            for pr in task.pullRequestList {
                prs[pr.id] = .init(state: pr.state, checks: pr.checks, approved: pr.approved, waiting: pr.waiting,
                                   unresolved: pr.unresolved, sonarIssues: pr.sonarIssues,
                                   conflict: pr.conflict, headSha: pr.headSha)
            }
            signals[task.id] = OperatorTaskSignal(
                ref: BoardTaskRef(id: task.id, ref: task.displayRef, title: task.title),
                column: task.status, sessions: sessions, pullRequests: prs,
                comment: task.commentMarks?.news)
        }
        return signals
    }

    /// Looks at the board and records what changed since the last look. `quiet` are tasks the
    /// operator itself just changed: their new state is taken in without telling it back.
    func observeOperatorBoard(quiet: Set<UUID> = []) {
        // Scouts are followed even with nobody waiting: their answer is kept for the next look.
        if BoardAccess.enabled { trackScouts() }
        // Nobody to tell: no operator and nobody waiting. The first look after that only sets the baseline.
        guard BoardAccess.enabled, operatorState.session != nil || operatorWaits > 0 else {
            operatorEvents.baseline = nil
            operatorEvents.freeSlots = nil
            return
        }
        let now = operatorSignals()
        if let old = operatorEvents.baseline {
            for (kind, task, detail) in OperatorEvents.changes(from: old, to: now, columnName: { self.column($0)?.displayName ?? $0 })
            where !quiet.contains(task?.id ?? UUID()) {
                operatorEvents.add(kind, task: task, detail: detail)
            }
        }
        operatorEvents.baseline = now

        if queueColumn != nil {
            let free = max(0, agentQueueLimit - queueBusy)
            if let before = operatorEvents.freeSlots, before == 0, free > 0 {
                operatorEvents.add(.queueFree, task: nil, detail: "The agent queue has \(free) free slot\(free == 1 ? "" : "s").")
            }
            operatorEvents.freeSlots = free
        }
        checkReadiness()
        checkDeploys()
        pruneOperatorSuggestions()
    }

    /// `board wait`: the events after the cursor, as soon as there are any, or none once
    /// `timeout` seconds pass. Without a cursor it waits for the next event. The board is looked
    /// at every second while waiting; session statuses change as often as the runners are asked.
    func waitForOperatorEvents(since cursor: String?, timeout: Int) async -> BoardReply {
        operatorWaits += 1
        defer { operatorWaits -= 1 }
        let start: Int
        if let cursor, let number = operatorEvents.position(of: cursor) {
            start = min(number, operatorEvents.last)
        } else if cursor != nil {
            // A cursor from before TaskDeck restarted: what happened in between is not known.
            observeOperatorBoard()
            return BoardReply(ok: true, events: operatorEvents.events(after: 0), cursor: operatorEvents.cursor, restarted: true)
        } else {
            observeOperatorBoard()
            start = operatorEvents.last
        }
        let deadline = Date().addingTimeInterval(TimeInterval(timeout))
        while true {
            observeOperatorBoard()
            let found = operatorEvents.events(after: start)
            if !found.isEmpty || Date() >= deadline || Task.isCancelled {
                return BoardReply(ok: true, events: found, cursor: operatorEvents.cursor)
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }
}
