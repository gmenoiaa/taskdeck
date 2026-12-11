import Foundation

/// A pull request the operator says is ready to merge. It shows on the card while GitHub's last
/// word still agrees and no new commit came: the user merges, never the operator.
struct OperatorMergeable: Codable, Equatable {
    var task: UUID
    /// `TaskPullRequest.id`.
    var pullRequest: String
    var number: Int
    var reason: String
    var headSha: String?
    var at = Date()
}

struct OperatorEscalation: Codable, Equatable {
    var task: UUID?
    var at = Date()
}

/// Limits on what the operator does by itself. Per Mac, in `UserDefaults`.
enum OperatorActions {
    static let queueBudgetKey = "operatorQueueBudget"
    static let defaultQueueBudget = 3
    static let maxQueueBudget = 10
    /// The same task is escalated again only after this, and no more than `escalationsPerHour` in all.
    static let escalationGap: TimeInterval = 30 * 60
    static let escalationsPerHour = 6

    static var queueBudget: Int {
        guard UserDefaults.standard.object(forKey: queueBudgetKey) != nil else { return defaultQueueBudget }
        return min(max(UserDefaults.standard.integer(forKey: queueBudgetKey), 0), maxQueueBudget)
    }

    /// Why a pull request is not ready to merge, from what GitHub last said; empty when it is.
    static func mergeBlockers(_ pr: TaskPullRequest) -> [String] {
        guard pr.isOpen else { return ["it is \(pr.state ?? "not known to be open")"] }
        var found: [String] = []
        if pr.draft == true { found.append("it is a draft") }
        if pr.checks != "passing" { found.append(pr.checks.map { "its checks are \($0)" } ?? "it has no checks reported") }
        if pr.approved != true { found.append("it is not approved") }
        if pr.changesRequested == true { found.append("changes were requested") }
        if pr.conflict == true { found.append("it has a merge conflict") }
        if let waiting = pr.waiting, waiting > 0 {
            found.append("\(waiting) review\(waiting == 1 ? "" : "s") or comment\(waiting == 1 ? "" : "s") wait for an answer")
        }
        return found
    }

    /// Queued today, by the user's calendar.
    static func queuedToday(_ dates: [Date], now: Date = Date(), calendar: Calendar = .current) -> Int {
        dates.filter { calendar.isDate($0, inSameDayAs: now) }.count
    }

    /// Why an escalation is held back, or nil when it can go.
    static func escalationHeld(task: UUID?, earlier: [OperatorEscalation], now: Date = Date()) -> String? {
        if let task, let last = earlier.last(where: { $0.task == task }), now.timeIntervalSince(last.at) < escalationGap {
            return "This task was escalated \(Int(now.timeIntervalSince(last.at) / 60)) minutes ago. Write in the log instead; escalate again only if something new happened, after half an hour."
        }
        if earlier.filter({ now.timeIntervalSince($0.at) < 3600 }).count >= escalationsPerHour {
            return "\(escalationsPerHour) escalations in the last hour already. Write in the log; the user will read it."
        }
        return nil
    }
}

extension AppStore {
    /// The pull request a verb is about: the one numbered, else the task's only open one.
    func operatorPullRequest(_ task: TaskItem, number: Int?) -> Swift.Result<TaskPullRequest, BoardFailure> {
        let list = task.pullRequestList
        if let number {
            guard let pr = list.first(where: { $0.number == number }) else {
                return .failure(BoardFailure("The task has no pull request #\(number)."))
            }
            return .success(pr)
        }
        let open = list.filter(\.isOpen)
        switch open.count {
        case 1: return .success(open[0])
        case 0: return .failure(BoardFailure(list.isEmpty ? "The task has no pull request." : "The task has no open pull request; name one with --pr."))
        default:
            return .failure(BoardFailure("The task has \(open.count) open pull requests (\(open.map { "#\($0.number)" }.joined(separator: ", "))); name one with --pr."))
        }
    }

    /// `board queue`: puts a task the operator judged ready into the agents' column, where the
    /// agent queue starts it like any other. The space must let the operator run work.
    func operatorQueue(_ task: TaskItem, repository: String?) async -> BoardReply {
        guard project(task.projectId)?.operatorAccess.runsWork == true else {
            return .failure("Queueing needs “Suggest, move cards and run work” in this space (Edit space, Operator). Suggest it instead.")
        }
        guard let column = queueColumn else { return .failure("The board has no agents' column, so there is no queue.") }
        if task.status == column.id {
            // Already queued: --repo answers the queue's "Which repository?", as the card's menu does.
            guard task.queueNote == TaskItem.needsRepository, repository != nil else {
                return BoardReply(ok: true, task: boardTask(task, detailed: false))
            }
            switch await operatorQueueRepository(task, wanted: repository) {
            case .failure(let failure): return failure.reply
            case .success(let repo):
                guard let repo else { return .failure("Name the repository with --repo.") }
                setQueueRepository(repo.id, for: task.id)
                let entry = logOperator(.board, "Chose \(repo.name) for queued “\(Self.label(task))”.", task: task.id)
                return BoardReply(ok: true, task: self.task(task.id).map { boardTask($0, detailed: false) }, logged: entry)
            }
        }
        // Only work not started yet: a task further along has, or had, someone on it already.
        guard role(of: task.status) == .backlog else {
            return .failure("Only a task in a not-started (backlog) column can be queued; this one is in \(self.column(task.status)?.displayName ?? task.status).")
        }
        if let busy = sessions(of: task).first(where: { status(of: $0)?.isBusy == true }) {
            return .failure("Session \(busy.name) is already working on this task.")
        }
        guard let verdict = operatorState.readiness(for: task.id), verdict.verdict == .ready, verdict.column == task.status,
              verdict.staleSince == nil, !verdict.isStale(column: task.status, ticket: ticketStamp(task)) else {
            return .failure("Only a task you judged ready, with a verdict that is not out of date, can be queued. Judge it with `readiness` first.")
        }
        let budget = OperatorActions.queueBudget
        let today = OperatorActions.queuedToday(operatorState.queued)
        guard today < budget else {
            return .failure(budget == 0 ? "Queueing by the operator is off on this Mac (Settings, Agents, Operator). Suggest it instead."
                            : "You queued \(today) task\(today == 1 ? "" : "s") today, the most allowed. Suggest it instead.")
        }
        var repoNote = ""
        switch await operatorQueueRepository(task, wanted: repository) {
        case .failure(let failure): return failure.reply
        case .success(let repo?):
            if let i = tasks.firstIndex(where: { $0.id == task.id }) { tasks[i].queueRepoId = repo.id }
            repoNote = " in \(repo.name)"
        case .success(nil): break
        }
        let from = self.column(task.status)?.displayName ?? task.status
        operatorMove(task.id, to: column.id)
        observeOperatorBoard(quiet: [task.id])
        setOperatorState { state in
            state.queued = state.queued.filter { Date().timeIntervalSince($0) < 7 * 86400 } + [Date()]
            state.suggestions.removeAll { $0.task == task.id }
        }
        let entry = logOperator(.board, "Queued “\(Self.label(task))” for the agents\(repoNote), from \(from) (\(today + 1) of \(budget) today).", task: task.id)
        Task { await runAgentQueue() }
        guard let moved = self.task(task.id) else { return .failure("The task went away.") }
        return BoardReply(ok: true, task: boardTask(moved, detailed: false), logged: entry)
    }

    /// The repository a queued task will run in: the one named, else nil when the queue can work it
    /// out itself. Refused when it could not: a task with no ticket in a space of several repositories
    /// would wait in the queue for someone to pick one.
    private func operatorQueueRepository(_ task: TaskItem, wanted: String?) async -> Swift.Result<SessionRepo?, BoardFailure> {
        let project = project(task.projectId)
        let runner = runner(for: project)
        guard let repos = try? await runner.repos() else { return .failure(BoardFailure("\(runner.label) did not list its repositories.")) }
        let owned = project.map { p in repos.filter(p.owns) } ?? []
        let names = owned.map(\.name).sorted().joined(separator: ", ")
        if let wanted = wanted?.trimmingCharacters(in: .whitespaces), !wanted.isEmpty {
            guard let repo = owned.first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame || $0.slug?.caseInsensitiveCompare(wanted) == .orderedSame }) else {
                return .failure(BoardFailure("No repository “\(wanted)” in this space. It has: \(names.isEmpty ? "none" : names)."))
            }
            return .success(repo)
        }
        let hasTicket = project.map { TicketFetcher.canFetch(project: $0, task: task) } ?? false
        if !hasTicket, owned.count > 1, Sessions.inferRepository(task: task, detail: nil, among: owned) == nil {
            return .failure(BoardFailure("This task has no ticket and its title names none of the space's repositories. Choose one with --repo: \(names)."))
        }
        return .success(nil)
    }

    /// `board ask`: sends a pull request's session the fixed message of the banner's button, with
    /// the same holds as "Ask the session without me", counted together with those.
    func operatorAsk(_ task: TaskItem, kind: PullRequestAsk, number: Int?) async -> BoardReply {
        guard project(task.projectId)?.operatorAccess.runsWork == true else {
            return .failure("Asking sessions needs “Suggest, move cards and run work” in this space (Edit space, Operator). Say in the log what the session should be asked.")
        }
        guard kind != .merged else { return .failure("“merged” is told when it happens, not asked.") }
        let pr: TaskPullRequest
        switch operatorPullRequest(task, number: number) {
        case .failure(let failure): return failure.reply
        case .success(let found): pr = found
        }
        guard PullRequestAsk.fitting(pr).contains(kind) else {
            return .failure("Pull request #\(pr.number) has nothing for “\(kind.rawValue)” as GitHub last described it (\(pr.attention ?? "nothing waits")).")
        }
        guard let session = sessionToAsk(about: pr, task: task), let runner = Runners.of(session) else {
            return .failure("No session on this Mac can take a message about #\(pr.number): it is on another Mac, gone, or its runner takes no messages (only Orca does). Escalate instead.")
        }
        await refreshSessionStatuses(force: true)
        let now = Date()
        if let held = Self.autoAskHeld(status: status(of: session), earlier: autoAsked[pr.id] ?? [], now: now) {
            return .failure(held + " Escalate if it needs the user.")
        }
        let text = kind.message(slug: pr.slug, number: pr.number, custom: notify.askMessages[kind.rawValue])
        do {
            try await runner.send(text, to: session)
        } catch {
            return .failure("The message could not be sent: \(error.localizedDescription)")
        }
        autoAsked[pr.id] = (autoAsked[pr.id] ?? []).filter { now.timeIntervalSince($0) < Self.autoAskWindow } + [now]
        let entry = logOperator(.board, "Asked session \(session.name) about #\(pr.number) (\(kind.rawValue)): \(text)", task: task.id)
        await refreshSessionStatuses(force: true)
        return BoardReply(ok: true, task: boardTask(task, detailed: false), logged: entry)
    }

    /// `board pr`: reads a pull request from GitHub, without changing anything.
    func operatorReadPullRequest(_ task: TaskItem, number: Int?) async -> BoardReply {
        let pr: TaskPullRequest
        switch operatorPullRequest(task, number: number) {
        case .failure(let failure): return failure.reply
        case .success(let found): pr = found
        }
        let account = pr.account ?? project(task.projectId)?.githubAccount
        guard let raw = await GitHub.pullRequestForOperator(slug: pr.slug, number: pr.number, account: account),
              let detail = BoardPullRequestDetail.parse(raw, slug: pr.slug) else {
            return .failure("GitHub did not answer for #\(pr.number) (gh missing, offline, or no access with this account).")
        }
        return BoardReply(ok: true, task: boardTask(task, detailed: false), pullRequest: detail)
    }

    /// `board mergeable`: marks a pull request ready to merge, only when GitHub's last word agrees,
    /// and tells the user once per commit.
    func operatorMergeable(_ task: TaskItem, number: Int?, reason: String) -> BoardReply {
        let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure("Say why, in a sentence or two.") }
        let pr: TaskPullRequest
        switch operatorPullRequest(task, number: number) {
        case .failure(let failure): return failure.reply
        case .success(let found): pr = found
        }
        let blockers = OperatorActions.mergeBlockers(pr)
        guard blockers.isEmpty else {
            return .failure("#\(pr.number) is not ready to merge: \(blockers.joined(separator: "; ")).")
        }
        let already = operatorState.mergeable.first { $0.pullRequest == pr.id && $0.headSha == pr.headSha }
        let mark = OperatorMergeable(task: task.id, pullRequest: pr.id, number: pr.number, reason: String(text.prefix(600)), headSha: pr.headSha)
        setOperatorState { state in
            state.mergeable.removeAll { $0.pullRequest == pr.id }
            state.mergeable.append(mark)
        }
        let entry = logOperator(.board, "Ready to merge: #\(pr.number) of “\(Self.label(task))”. \(mark.reason)", task: task.id)
        if already == nil {
            Notifier.send(kind: .operator, title: "Ready to merge", subtitle: Self.label(task),
                          body: "Pull request #\(pr.number): \(mark.reason)", link: pr.url)
        }
        return BoardReply(ok: true, task: boardTask(task, detailed: false), logged: entry)
    }

    /// `board escalate`: a banner saying the operator needs the user, held back when it would nag.
    func operatorEscalate(_ task: TaskItem?, reason: String) -> BoardReply {
        let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure("Say what the user should look at.") }
        if let held = OperatorActions.escalationHeld(task: task?.id, earlier: operatorState.escalations) {
            return .failure(held)
        }
        setOperatorState { state in
            state.escalations = Array((state.escalations + [OperatorEscalation(task: task?.id)]).suffix(50))
        }
        let body = String(text.prefix(400))
        let entry = logOperator(.board, "Needs you\(task.map { " on “\(Self.label($0))”" } ?? ""): \(body)", task: task?.id)
        Notifier.send(kind: .operator, title: "The operator needs you", subtitle: task.map(Self.label), body: body,
                      link: task.flatMap { $0.url.isEmpty ? nil : URL(string: $0.url) })
        return BoardReply(ok: true, task: task.map { boardTask($0, detailed: false) }, logged: entry)
    }

    /// The ready-to-merge mark the card shows: only while the pull request is the same commit and
    /// GitHub still says nothing stands in the way.
    func mergeableMark(_ task: TaskItem) -> OperatorMergeable? {
        operatorState.mergeable.last { mark in
            guard mark.task == task.id, let pr = task.pullRequestList.first(where: { $0.id == mark.pullRequest }) else { return false }
            return pr.headSha == mark.headSha && OperatorActions.mergeBlockers(pr).isEmpty
        }
    }

    /// Drops marks that no longer hold: merged, closed, a new commit, or a new blocker.
    func pruneMergeable() {
        let kept = operatorState.mergeable.filter { mark in
            guard let task = task(mark.task) else { return false }
            return mergeableMark(task) == mark
        }
        if kept != operatorState.mergeable { setOperatorState { $0.mergeable = kept } }
    }
}
