import AppKit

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
    /// How many answers the operator gives one session within `replyWindow`: past this, a session
    /// that keeps stopping needs the user, not more answers.
    static let replyLimit = 3
    static let replyWindow: TimeInterval = 2 * 3600
    /// An answer longer than this is a plan, not a reply, and is the user's to give.
    static let replyLength = 1500
    /// The most of the user's answer to a notice passed on (`tellOperator`).
    static let userWords = 2000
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
        if let unresolved = pr.unresolvedLabel { found.append("it has \(unresolved)") }
        if let sonar = pr.sonarLabel { found.append("it has \(sonar)") }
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
        let owned = spaceRepos(project, among: repos)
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
            try await deliver(text, to: session, runner: runner)
        } catch {
            return .failure("The message could not be sent: \(error.localizedDescription)")
        }
        autoAsked[pr.id] = (autoAsked[pr.id] ?? []).filter { now.timeIntervalSince($0) < Self.autoAskWindow } + [now]
        let entry = logOperator(.board, "Asked session \(session.name) about #\(pr.number) (\(kind.rawValue)): \(text)", task: task.id)
        await refreshSessionStatuses(force: true)
        return BoardReply(ok: true, task: boardTask(task, detailed: false), logged: entry)
    }

    /// `board ask <task> comment`: sends the task's session the fixed message about a new comment
    /// on its ticket, with the same holds as the one that goes by itself, counted together with it.
    func operatorAskAboutComment(_ task: TaskItem) async -> BoardReply {
        guard project(task.projectId)?.operatorAccess.runsWork == true else {
            return .failure("Asking sessions needs “Suggest, move cards and run work” in this space (Edit space, Operator). Say in the log what the session should be asked.")
        }
        guard task.commentMarks?.news != nil else { return .failure("No new comment was seen on this task's ticket.") }
        if let problem = await askAboutComment(task, held: true) {
            return .failure(problem + " Escalate if it needs the user.")
        }
        let entry = logOperator(.board, "Asked the session of “\(Self.label(task))” to read the new comment on its ticket.", task: task.id)
        return BoardReply(ok: true, task: boardTask(self.task(task.id) ?? task, detailed: false), logged: entry)
    }

    /// `board reply`: answers one of the task's sessions in the operator's own words, only where
    /// the space allows it, only a session of this Mac whose turn is over and that waits for typed
    /// text (never a permission or a list of choices, which are the user's), a few times per
    /// session, and never more than `replyLength` characters. The user is told each time.
    func operatorReply(_ task: TaskItem, session wanted: String?, text: String) async -> BoardReply {
        guard let project = project(task.projectId), project.operatorMayAnswer else {
            return .failure("Answering sessions needs “Suggest, move cards and run work” and “Let the operator answer sessions” in this space (Edit space, Operator). Escalate instead.")
        }
        let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { return .failure("Give the answer.") }
        guard answer.count <= OperatorActions.replyLength else {
            return .failure("Keep the answer under \(OperatorActions.replyLength) characters; a longer one is a decision for the user. Escalate instead.")
        }
        await refreshSessionStatuses(force: true)
        let own = sessions(of: task).filter { !$0.isRemote && Runners.of($0)?.capabilities.contains(.message) == true }
        let waiting = own.filter { session in status(of: session).map { canReply(to: session, status: $0) } ?? false }
        let session: AgentSession
        if let wanted = wanted?.trimmingCharacters(in: .whitespaces), !wanted.isEmpty {
            guard let named = own.first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) else {
                return .failure("No session “\(wanted)” of this task on this Mac takes messages. It has: \(own.map(\.name).joined(separator: ", ")).")
            }
            guard waiting.contains(named) else {
                return .failure("\(named.name) is not waiting for a typed answer: it is working, or stopped on a permission or a list of choices, which are the user's. Escalate if it needs them.")
            }
            session = named
        } else {
            guard let only = waiting.first else {
                return .failure(own.isEmpty
                    ? "No session of this task on this Mac takes messages (Orca and Claude Code do; not another Mac's). Escalate instead."
                    : "No session of this task waits for a typed answer: they are working, or stopped on a permission or a list of choices, which are the user's. Escalate if they need them.")
            }
            guard waiting.count == 1 else {
                return .failure("Several sessions of this task wait: \(waiting.map(\.name).joined(separator: ", ")). Name one with --session.")
            }
            session = only
        }
        let now = Date()
        let earlier = (operatorReplied[session.id] ?? []).filter { now.timeIntervalSince($0) < OperatorActions.replyWindow }
        guard earlier.count < OperatorActions.replyLimit else {
            return .failure("\(session.name) was answered \(OperatorActions.replyLimit) times in the last two hours; escalate to the user instead.")
        }
        guard let runner = Runners.of(session) else { return .failure("\(session.name)'s runner is not on this Mac.") }
        do {
            try await deliver(answer, to: session, runner: runner)
        } catch {
            return .failure("The answer could not be sent: \(error.localizedDescription) Escalate instead.")
        }
        operatorReplied[session.id] = earlier + [now]
        let entry = logOperator(.board, "Answered session \(session.name): \(answer)", task: task.id)
        sendOperatorNotice(.answered, title: "Operator answered \(session.name)", subtitle: Self.label(task),
                           body: answer, task: task.id, space: task.projectId, session: session.worktreeId)
        await refreshSessionStatuses(force: true)
        return BoardReply(ok: true, task: boardTask(task, detailed: false), logged: entry)
    }

    /// A button on one of the operator's notices. Each does what the user could do in the app.
    /// Opening what a notice is about leaves it waiting: only an answer or its cross takes it off.
    func answerOperatorNotice(_ action: Notifier.OperatorAction, _ notice: Notifier.OperatorButtons, text: String?) {
        switch action {
        case .reply:
            let words = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if tellOperator(words, about: notice.task) { settleOperatorNotice(notice.record, answer: words) }
        case .openTask:
            guard let id = notice.task, task(id) != nil else { return }
            openTask = id
        case .openOperator:
            Task { await openOperator() }
        case .openLink:
            guard let link = notice.link else { return }
            openNoticeLink(link, space: notice.space)
        case .openSession:
            guard let session = noticeSession(named: notice.session, task: notice.task, link: notice.link) else { return }
            Task { await Runners.reveal(session) }
        case .stopAnswering:
            guard let id = notice.space, let p = projects.firstIndex(where: { $0.id == id }),
                  projects[p].operatorAnswersSessions == true else { return }
            projects[p].operatorAnswersSessions = nil
            save()
            _ = logOperator(.board, "You stopped the operator answering sessions in \(projects[p].name).", task: notice.task)
        }
    }

    /// Opens a notice's link in the browser and profile of the space it belongs to: the one the
    /// notice names, else the space of the task whose ticket or pull request it points into, else
    /// the space whose tracker it is on. The default browser only when none is found.
    func openNoticeLink(_ link: URL, space id: UUID?) {
        let space = id.flatMap { project($0) }
            ?? NoticeLinks.task(for: link, among: tasks).flatMap { project($0.projectId) }
            ?? LinkResolver.space(of: link.absoluteString, among: projects, preferring: nil)
        Browser.open(link, space: space)
    }

    /// Sends one of the operator's notices and keeps it (`OperatorState.notices`), so it can be
    /// read and answered in the app when the banner was missed.
    func sendOperatorNotice(_ kind: Notifier.OperatorNotice, title: String, subtitle: String?, body: String,
                            task: UUID?, space: UUID?, link: URL? = nil, session: String? = nil, choices: [String] = []) {
        // News about a task is mostly about its session: the notice opens it too.
        let session = session ?? noticeSession(of: task, link: link)?.worktreeId
        let record = OperatorNoticeRecord(kind: kind.rawValue, title: title, subtitle: subtitle, body: body, task: task,
                                          space: space, link: link, session: session, choices: choices.isEmpty ? nil : choices)
        setOperatorState { state in
            state.notices = Array((state.notices + [record]).suffix(OperatorNoticeRecord.kept))
        }
        dropHeld(for: record)
        Notifier.send(kind: .operator, title: title, subtitle: subtitle, body: body, session: session, link: link,
                      opens: kind.opens, operatorNotice: kind, task: task, space: space, choices: choices, operatorRecord: record.id)
    }

    /// The session a kept notice opens: the one it names, while it exists. A notice from before
    /// they named one, or whose session got a new id since, opens the task's own.
    func noticeSession(named worktree: String?, task: UUID?, link: URL?) -> AgentSession? {
        let named = worktree.flatMap { id in
            tasks.lazy.flatMap(sessions(of:)).first { $0.worktreeId == id && status(of: $0)?.kind != .gone }
        }
        return named ?? noticeSession(of: task, link: link)
    }

    /// The session a notice about a task opens: this Mac's, else one on another Mac that opens
    /// from here over SSH, which only Claude Code's do.
    func noticeSession(of task: UUID?, link: URL? = nil) -> AgentSession? {
        guard let task = task.flatMap({ self.task($0) }) else { return nil }
        let all = sessions(of: task).filter { $0.worktreeId != nil }.map { (session: $0, status: status(of: $0)) }
            .filter { $0.status?.kind != .gone }
        return Self.noticeSession(among: all.filter { !$0.session.isRemote }, link: link)
            ?? Self.noticeSession(among: all.filter {
                $0.session.isRemote && $0.session.runnerId == ClaudeCodeRunner.id
            }, link: link)
    }

    /// The session of the pull request in `link`, else those in its repository, else all: among
    /// them the one waiting on the user, else the one working, else the newest.
    nonisolated static func noticeSession(among all: [(session: AgentSession, status: SessionStatus?)], link: URL?) -> AgentSession? {
        var some = all
        if let link {
            // https://github.com/<owner>/<repository>/pull/<number>
            let repository = link.pathComponents.count > 2 ? link.pathComponents[2].lowercased() : nil
            let own = all.filter { $0.status?.prURL == link }
            let near = all.filter { $0.session.repoName.lowercased() == repository }
            some = !own.isEmpty ? own : !near.isEmpty ? near : all
        }
        return (some.last { $0.status?.kind == .yourTurn }
            ?? some.last { $0.status?.kind == .working || $0.status?.kind == .monitoring } ?? some.last)?.session
    }

    /// Marks a kept notice answered, or put away with no answer.
    func settleOperatorNotice(_ id: UUID?, answer: String?) {
        guard let id else { return }
        // Its other rows are the same topic: put away with it, or for an answer, only the comment,
        // since a session still waiting or a failed check is not dealt with by telling the operator.
        let covered = operatorState.notices.first { $0.id == id && $0.open }?.covers ?? []
        let gone = answer == nil ? covered : covered.filter { $0.hasPrefix(Self.commentPrefix) }
        if !gone.isEmpty { clearWaiting(gone) }
        setOperatorState { state in
            guard let i = state.notices.firstIndex(where: { $0.id == id }) else { return }
            if let answer {
                state.notices[i].answer = answer
                state.notices[i].answeredAt = Date()
            } else {
                state.notices[i].dismissed = true
            }
        }
    }

    /// An answer the operator offered, picked on its notification or in the app: told back like a typed reply.
    func pickOperatorChoice(_ choice: String, question: String, _ notice: Notifier.OperatorButtons) {
        guard tellOperator(OperatorChoices.picked(choice, question: String(question.prefix(300))), about: notice.task) else { return }
        settleOperatorNotice(notice.record, answer: choice)
    }

    /// What the user typed in reply to a notice reaches the operator as news (`userSays`), the
    /// same way everything else does: through `board wait`, whatever runner it is in and even
    /// while it is busy, since the news waits for its next look.
    @discardableResult
    func tellOperator(_ text: String, about id: UUID?) -> Bool {
        let words = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(OperatorActions.userWords))
        guard !words.isEmpty else { return false }
        let task = id.flatMap { self.task($0) }
        guard operatorState.session != nil else {
            Notifier.send(kind: .operator, title: "The operator is not running",
                          body: "Your answer was not sent. Start the operator from the board's status bar, then tell it in its session.",
                          // It is started from the board, which a task's sheet would cover.
                          opens: [], task: task?.id)
            return false
        }
        _ = logOperator(.board, "You told the operator\(task.map { " about “\(Self.label($0))”" } ?? ""): \(words)", task: task?.id)
        operatorEvents.add(.userSays, task: task.map { BoardTaskRef(id: $0.id, ref: $0.displayRef, title: $0.title) }, detail: words)
        return true
    }

    /// `board pr`: reads a pull request from GitHub, without changing anything.
    func operatorReadPullRequest(_ task: TaskItem, number: Int?) async -> BoardReply {
        let pr: TaskPullRequest
        switch operatorPullRequest(task, number: number) {
        case .failure(let failure): return failure.reply
        case .success(let found): pr = found
        }
        let account = pr.account ?? gitHubAccount(project(task.projectId), slug: pr.slug)
        guard let raw = await GitHub.pullRequestForOperator(slug: pr.slug, number: pr.number, account: account),
              let detail = BoardPullRequestDetail.parse(raw, slug: pr.slug) else {
            return .failure("GitHub did not answer for #\(pr.number) (gh missing, offline, or no access with this account).")
        }
        return BoardReply(ok: true, task: boardTask(task, detailed: false), pullRequest: detail)
    }

    /// `board mergeable`: marks a pull request ready to merge, only when GitHub's last word agrees,
    /// and tells the user once per commit.
    func operatorMergeable(_ task: TaskItem, number: Int?, reason: String, choices: [String] = []) -> BoardReply {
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
        let choices = (try? OperatorChoices.clean(choices).get()) ?? []
        let entry = logOperator(.board, "Ready to merge: #\(pr.number) of “\(Self.label(task))”. \(mark.reason)\(OperatorChoices.logged(choices))", task: task.id)
        if already == nil {
            sendOperatorNotice(.mergeable, title: "Ready to merge", subtitle: Self.label(task),
                               body: "Pull request #\(pr.number): \(mark.reason)", task: task.id, space: task.projectId,
                               link: pr.url, choices: choices)
        }
        return BoardReply(ok: true, task: boardTask(task, detailed: false), logged: entry)
    }

    /// `board escalate`: a banner saying the operator needs the user, held back when it would nag.
    func operatorEscalate(_ task: TaskItem?, reason: String, choices: [String] = []) -> BoardReply {
        let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure("Say what the user should look at.") }
        if let task, let refused = OperatorHold.escalationRefused(
            asks: sessions(of: task).contains { status(of: $0).map { $0.kind == .yourTurn && $0.ask != nil } ?? false },
            lastNews: operatorEvents.events.last { $0.task?.id == task.id }?.kind, sessionNotices: notify.sessions) {
            return .failure(refused)
        }
        if let held = OperatorActions.escalationHeld(task: task?.id, earlier: operatorState.escalations) {
            return .failure(held)
        }
        setOperatorState { state in
            state.escalations = Array((state.escalations + [OperatorEscalation(task: task?.id)]).suffix(50))
        }
        let body = String(text.prefix(400))
        let choices = (try? OperatorChoices.clean(choices).get()) ?? []
        let entry = logOperator(.board, "Needs you\(task.map { " on “\(Self.label($0))”" } ?? ""): \(body)\(OperatorChoices.logged(choices))", task: task?.id)
        sendOperatorNotice(.escalate, title: "The operator needs you", subtitle: task.map(Self.label), body: body,
                           task: task?.id, space: task?.projectId,
                           link: task.flatMap { $0.url.isEmpty ? nil : URL(string: $0.url) }, choices: choices)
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

/// Finds the task a notice's link belongs to.
enum NoticeLinks {
    /// The task whose ticket or one of whose pull requests the link points into: the same page,
    /// or a part of it (a comment, the files tab). Live tasks first, then archived ones.
    static func task(for link: URL, among tasks: [TaskItem]) -> TaskItem? {
        let target = key(link.absoluteString)
        guard !target.isEmpty else { return nil }
        func owns(_ task: TaskItem) -> Bool {
            let pages = [task.url] + task.pullRequestList.compactMap { $0.url?.absoluteString }
            return pages.map(key).contains { page in
                !page.isEmpty && (target == page || target.hasPrefix(page + "/"))
            }
        }
        return tasks.first { !$0.archived && owns($0) } ?? tasks.first(where: owns)
    }

    /// Host and path, lowercased, without scheme, query, fragment or trailing slash.
    static func key(_ text: String) -> String {
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespaces)), let host = parts.host else { return "" }
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        return (host + path).lowercased()
    }
}

/// Answers the operator offers the user on a notification, as buttons. A pick is only words sent
/// back to the operator (`userSays`): it never does anything in the app by itself.
enum OperatorChoices {
    static let most = 3
    /// What fits on a notification button.
    static let length = 40

    struct Problem: Error { var message: String }

    static func clean(_ choices: [String]) -> Result<[String], Problem> {
        let clean = choices.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard clean.count <= most else { return .failure(Problem(message: "At most \(most) options.")) }
        guard clean.allSatisfy({ !$0.isEmpty && $0.count <= length && !$0.contains(where: \.isNewline) }) else {
            return .failure(Problem(message: "Each option is one line of 1 to \(length) characters."))
        }
        guard Set(clean.map { $0.lowercased() }).count == clean.count else {
            return .failure(Problem(message: "The options must differ."))
        }
        return .success(clean)
    }

    /// The line the operator log keeps, with the options offered.
    static func logged(_ choices: [String]) -> String {
        choices.isEmpty ? "" : " Options: " + choices.map { "“\($0)”" }.joined(separator: ", ") + "."
    }

    /// What reaches the operator when one is picked.
    static func picked(_ choice: String, question: String) -> String {
        "Picked “\(choice)” on your notification: \(question)"
    }
}
