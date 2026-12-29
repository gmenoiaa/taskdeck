import Foundation

/// One notification per topic. News on a shared task reaches the operator at the same moment as
/// the user, and what the operator says about it comes seconds later. So while the operator is
/// awake, the app's own banner waits a moment, and goes only if the operator says nothing.
enum OperatorHold {
    /// Most operator notices came within 13 seconds of the app's own.
    static let wait: TimeInterval = 20

    /// A banner waiting for the operator.
    struct Held {
        let id = UUID()
        var task: UUID
        /// The row the bell lists the same news under (`WaitingItem.id`).
        var row: String
        var post: () -> Void
    }

    /// Whether an operator notice stands for the app's own news with that row. Escalating is about
    /// whatever happened to the task; the others are about one thing only.
    static func covers(_ kind: Notifier.OperatorNotice?, row: String) -> Bool {
        switch kind {
        case .escalate: return true
        case .mergeable: return row.hasPrefix(AppStore.pullRequestPrefix)
        case .answered: return row.hasPrefix(AppStore.turnPrefix)
        case .failed, nil: return false
        }
    }

    /// The notice the operator already sent about news that only now reaches its banner: the
    /// operator looks at the board every second, the app at its sessions every ten.
    static func earlier(_ notices: [OperatorNoticeRecord], task: UUID, row: String, now: Date = Date()) -> UUID? {
        notices.last { $0.task == task && now.timeIntervalSince($0.at) < wait && covers($0.notice, row: row) }?.id
    }

    /// The rows the bell leaves out, since an operator's notice still listed there tells the same.
    static func coveredRows(_ notices: [OperatorNoticeRecord]) -> Set<String> {
        Set(notices.filter(\.open).flatMap { $0.covers ?? [] })
    }

    /// What a session of the task waits on, as the app's own notification told the user.
    enum Told {
        /// A permission or a list of choices, which only the user answers.
        case choice
        /// Its turn is over, and the banner carried what it last said.
        case words
    }

    /// Why a session's stop is not escalated: the app's own notification has told it, with the
    /// session's words. The operator answers in minutes, not seconds, so its notice came long after
    /// the banner and said the same again. Nil when the last news of the task is something else,
    /// or when the user gets no session notifications.
    static func escalationRefused(told: Told?, lastNews: OperatorEvent.Kind?, sessionNotices: Bool) -> String? {
        guard sessionNotices else { return nil }
        switch told {
        case .choice where lastNews == .sessionAsks:
            return "The session waits on a permission or a list of choices. The user already got a notification of it, and only they can answer. Write in the log instead, if there is anything to add."
        case .words where lastNews == .sessionStopped:
            return "The user already got a notification that this session stopped, with what it last said. Do not repeat it: write in the log if you have something to add, and escalate only when something new happens."
        default:
            return nil
        }
    }
}

extension AppStore {
    nonisolated static let turnPrefix = "turn-"
    nonisolated static let pullRequestPrefix = "pr-"

    /// The operator of this Mac is up and sees the task: it waits for news, or is at work on some.
    func operatorFollows(_ task: UUID) -> Bool {
        guard BoardAccess.enabled, operatorState.session != nil,
              operatorWaits > 0 || operatorStatus?.isBusy == true,
              let task = self.task(task) else { return false }
        return project(task.projectId)?.operatorSees == true
    }

    /// What the app's own banner said of a session of the task that still waits. A banner still
    /// held is not told yet: an escalation takes its place.
    func toldOfSession(_ task: TaskItem) -> OperatorHold.Told? {
        let waiting = sessions(of: task).filter { !$0.isRemote }.compactMap { session in
            status(of: session).flatMap { $0.isBusy ? nil : (session, $0) }
        }
        if waiting.contains(where: { $0.1.kind == .yourTurn && $0.1.ask != nil }) { return .choice }
        return waiting.contains { toldTurns.contains(Self.turnRow($0.0)) } ? .words : nil
    }

    /// Sends news about a task, after giving the operator the time to tell it better. `post` sends
    /// the banner; `row` is the bell's row for the same news.
    func sendUnlessOperatorDoes(task: UUID, row: String, post: @escaping () -> Void) {
        // News again: an older notice of the operator no longer stands for this row.
        if let notice = OperatorHold.earlier(operatorState.notices, task: task, row: row) {
            cover([row], by: notice)
            return
        }
        uncover(row)
        guard operatorFollows(task) else { return post() }
        let held = OperatorHold.Held(task: task, row: row, post: post)
        heldNotices.append(held)
        Task {
            try? await Task.sleep(for: .seconds(OperatorHold.wait))
            // Gone when the operator told it, or when the app is quitting and sent it already.
            guard let i = heldNotices.firstIndex(where: { $0.id == held.id }) else { return }
            heldNotices.remove(at: i)
            // Answered meanwhile, by the user or the operator: it is nobody's turn any more.
            if row.hasPrefix(Self.turnPrefix), let session = sessions(of: self.task(task)).first(where: { Self.turnRow($0) == row }),
               status(of: session)?.isBusy == true { return }
            post()
        }
    }

    /// The operator just sent `notice` about a task: the banners held for the same news are dropped.
    func dropHeld(for notice: OperatorNoticeRecord) {
        let told = heldNotices.filter { $0.task == notice.task && OperatorHold.covers(notice.notice, row: $0.row) }
        guard !told.isEmpty else { return }
        let ids = Set(told.map(\.id))
        heldNotices.removeAll { ids.contains($0.id) }
        cover(told.map(\.row), by: notice.id)
    }

    /// Quitting: what was held goes now, or it would never be told.
    func flushHeldNotices() {
        let held = heldNotices
        heldNotices = []
        for notice in held { notice.post() }
    }

    /// The bell's row id for a session whose turn is over.
    nonisolated static func turnRow(_ session: AgentSession) -> String {
        turnPrefix + (session.worktreeId ?? session.id.uuidString)
    }

    private func sessions(of task: TaskItem?) -> [AgentSession] { task.map { sessions(of: $0) } ?? [] }

    private func cover(_ rows: [String], by notice: UUID) {
        setOperatorState { state in
            guard let i = state.notices.firstIndex(where: { $0.id == notice }) else { return }
            state.notices[i].covers = Array(Set(state.notices[i].covers ?? []).union(rows)).sorted()
        }
    }

    /// Lists a row again that an operator's notice stood for: something new happened to it.
    func uncover(_ row: String) {
        guard operatorState.notices.contains(where: { $0.covers?.contains(row) == true }) else { return }
        setOperatorState { state in
            for i in state.notices.indices { state.notices[i].covers?.removeAll { $0 == row } }
        }
    }
}
