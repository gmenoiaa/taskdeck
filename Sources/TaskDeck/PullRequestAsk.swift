import Foundation

/// What a pull request's session can be asked to do about news on it, from the notification's
/// button or the task's pull request list.
enum PullRequestAsk: String, CaseIterable {
    case conflict, checks, feedback, approved, merged

    /// The button's text.
    var button: String {
        switch self {
        case .conflict: return "Ask Session to Resolve"
        case .checks: return "Ask Session to Fix"
        case .feedback: return "Ask Session to Check"
        case .approved, .merged: return "Tell Session"
        }
    }

    /// The message sent unless the settings give another (`NotificationSettings.askMessages`).
    /// `{number}` and `{url}` stand for the pull request's.
    var template: String {
        switch self {
        case .conflict:
            return "Pull request #{number} ({url}) has a merge conflict with its base branch. Resolve the conflict and push."
        case .checks:
            return "Checks failed on pull request #{number} ({url}). Find out what failed, fix it and push."
        case .feedback:
            return "There are new reviews or comments on pull request #{number} ({url}). Read them and check whether anything needs fixing."
        case .approved:
            return "Pull request #{number} ({url}) was approved. Check whether anything is left to do before it is merged. Do not merge it yourself."
        case .merged:
            return "Pull request #{number} ({url}) was merged. Finish anything that was waiting for the merge."
        }
    }

    /// The message typed into the session: `custom` when it says anything, else `template`. One
    /// line, and nothing from GitHub in it: a review's text is somebody else's words, and the
    /// agent reads them from the pull request itself. A text of the user's that does not say
    /// which pull request gets its address at the end, or the session could not tell.
    func message(slug: String, number: Int, custom: String? = nil) -> String {
        let page = "https://github.com/\(slug)/pull/\(number)"
        let own = (custom ?? "").replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        var text = own.isEmpty ? template : own
        if !text.contains("{url}"), !text.contains("{number}") { text += " Pull request: {url}" }
        return text.replacingOccurrences(of: "{number}", with: String(number)).replacingOccurrences(of: "{url}", with: page)
    }

    /// The message about `pr` as GitHub last described it. The reviews' one also names the open
    /// SonarQube issues, after the user's own text too: they are in no review, so a session told
    /// to read those would stop at "nothing new". With only those issues left, it speaks of them alone,
    /// unless `news`: a review just came in, even if nothing waits for an answer any more.
    func message(for pr: TaskPullRequest, news: Bool = false, custom: String? = nil) -> String {
        let text = message(slug: pr.slug, number: pr.number, custom: custom)
        guard self == .feedback, let sonar = pr.sonarLabel else { return text }
        let rest = "has \(sonar), linked from SonarQube's last comment there. Fix what is right and push, and say why for anything you leave."
        guard news || pr.changesRequested == true || pr.hasFeedbackToAnswer else {
            return "Pull request #\(pr.number) (https://github.com/\(pr.slug)/pull/\(pr.number)) \(rest)"
        }
        return "\(text) It also \(rest)"
    }

    /// What the banner says in place of its button once the message went by itself.
    var sent: String {
        switch self {
        case .conflict: return "Its session was asked to resolve it."
        case .checks: return "Its session was asked to fix them."
        case .feedback: return "Its session was asked to check."
        case .approved, .merged: return "Its session was told."
        }
    }

    /// The asks that make sense for the pull request as GitHub last described it. Not `merged`:
    /// that is told when it happens, and a merged pull request would offer it for ever.
    static func fitting(_ pr: TaskPullRequest) -> [PullRequestAsk] {
        guard pr.isOpen else { return [] }
        var asks: [PullRequestAsk] = []
        if pr.conflict == true { asks.append(.conflict) }
        if pr.checks == "failing" { asks.append(.checks) }
        if pr.changesRequested == true || pr.hasOpenRemarks { asks.append(.feedback) }
        if pr.approved == true { asks.append(.approved) }
        return asks
    }
}

extension AppStore {
    /// The session on this Mac that can be told about a pull request: the one whose worktree it
    /// was found in, or the task's only one when it was added by its link. Nil when that session
    /// is on another Mac or its runner takes no messages.
    func sessionToAsk(about pr: TaskPullRequest, task: TaskItem) -> AgentSession? {
        let able = sessions(of: task).filter { Runners.of($0)?.capabilities.contains(.message) == true }
        if let worktree = pr.worktreeId { return able.first { $0.worktreeId == worktree } }
        return able.count == 1 ? able[0] : nil
    }

    /// How many messages a pull request's session gets by itself within `autoAskWindow`. Each
    /// fix is a push, and each push can fail again: past this, somebody should look.
    nonisolated static let autoAskLimit = 3
    nonisolated static let autoAskWindow: TimeInterval = 2 * 3600

    /// Whether a session is stopped at a permission prompt or a list of choices, where typed text
    /// would pick an option.
    nonisolated static func waitsOnChoice(_ status: SessionStatus) -> Bool {
        status.ask != nil || (!status.isBusy && !status.takesReply)
    }

    /// Why a message is not sent to a session by itself, or nil when it can be. `status` is the
    /// session as just read, `earlier` when its pull request's session was last sent one this way.
    nonisolated static func autoAskHeld(status: SessionStatus?, earlier: [Date], now: Date) -> String? {
        guard let status else { return "Its session did not answer, so it was not asked." }
        if waitsOnChoice(status) {
            return "Its session waits on an answer of yours, so it was not asked."
        }
        if earlier.filter({ now.timeIntervalSince($0) < autoAskWindow }).count >= autoAskLimit {
            return "Its session was asked \(autoAskLimit) times already, so not again."
        }
        return nil
    }

    /// Tells news of a pull request its session could act on. With that ask set to go by itself
    /// (`NotificationSettings.autoAsks`) the message is sent first and the banner says so; when
    /// it could not be sent, or the setting is off, the banner carries the button instead.
    /// `done` is the task the banner offers to move to Done, which takes the button's place.
    func tellPullRequest(_ ask: PullRequestAsk, _ pr: TaskPullRequest, _ task: TaskItem, title: String,
                         subtitle: String? = nil, body: String, done: UUID? = nil) {
        let session = sessionToAsk(about: pr, task: task)
        let button = session == nil ? nil : Notifier.Ask(ask: ask, task: task.id, pullRequest: pr.id)
        let banners = notify.pullRequests
        guard notify.autoAsks(ask), let session, let runner = Runners.of(session) else {
            guard banners else { return }
            sendUnlessOperatorDoes(task: task.id, row: Self.pullRequestPrefix + pr.id) {
                Notifier.send(kind: .pullRequests, title: title, subtitle: subtitle, body: body, session: self.session(of: pr, task: task)?.worktreeId,
                              link: pr.page(for: [ask]), opens: ask.opens(asked: false), ask: button, done: done, task: task.id)
            }
            return
        }
        let text = ask.message(for: pr, news: true, custom: notify.askMessages[ask.rawValue])
        Task {
            // Read again: what is known of the session may be minutes old.
            await refreshSessionStatuses(force: true)
            let now = Date()
            var note = Self.autoAskHeld(status: status(of: session), earlier: autoAsked[pr.id] ?? [], now: now)
            if note == nil {
                do {
                    try await deliver(text, to: session, runner: runner)
                    autoAsked[pr.id] = (autoAsked[pr.id] ?? []).filter { now.timeIntervalSince($0) < Self.autoAskWindow } + [now]
                    await refreshSessionStatuses(force: true)
                } catch {
                    note = "Its session could not be asked: \(error.localizedDescription)"
                }
            }
            guard banners else { return }
            let text = "\(note ?? ask.sent) \(body)", button = note == nil ? nil : button
            sendUnlessOperatorDoes(task: task.id, row: Self.pullRequestPrefix + pr.id) {
                // By its own id: Claude Code carries on a session it was sent something under a new worktree id.
                let now = self.task(task.id).flatMap { self.sessions(of: $0).first { $0.id == session.id } } ?? session
                Notifier.send(kind: .pullRequests, title: title, subtitle: subtitle, body: text, session: now.worktreeId,
                              link: pr.page(for: [ask]), opens: ask.opens(asked: true), ask: button, done: done, task: task.id)
            }
        }
    }

    /// Sends the ask to the pull request's session. A failure is told in a banner: the button
    /// that started this may have been pressed with the app out of sight.
    func ask(_ ask: PullRequestAsk, pullRequest id: String, task taskId: UUID) {
        guard let task = tasks.first(where: { $0.id == taskId }),
              let pr = task.pullRequestList.first(where: { $0.id == id }) else { return }
        guard let session = sessionToAsk(about: pr, task: task), let runner = Runners.of(session) else {
            Notifier.send(kind: .sessions, title: "Message not sent", subtitle: label(task),
                          body: "No session on this Mac can be asked about pull request #\(pr.number).", link: pr.url, task: task.id)
            return
        }
        let text = ask.message(for: pr, custom: notify.askMessages[ask.rawValue])
        Task {
            do {
                try await deliver(text, to: session, runner: runner)
                await refreshSessionStatuses(force: true)
            } catch {
                Notifier.send(kind: .sessions, title: "Message not sent", subtitle: label(task),
                              body: error.localizedDescription, session: session.worktreeId, task: task.id)
            }
        }
    }

    /// Sends a pull request's session what the user typed for it, as it is. Unlike a reply it may
    /// go to a session at work, where the runner takes one then. One that was not sent is kept as
    /// the session's draft, and a banner says why: the field it was typed in is gone by then.
    func write(_ text: String, to session: AgentSession, task: TaskItem) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        sessionDrafts[session.id] = nil
        Task {
            // Read again: what is known of the session may be minutes old.
            await refreshSessionStatuses(force: true)
            do {
                guard let runner = Runners.of(session), let status = status(of: session) else {
                    throw ToolFailure.failed("\(session.name) did not answer.")
                }
                guard !Self.waitsOnChoice(status) else {
                    throw ToolFailure.failed("\(session.name) waits on a permission or a choice, where a message would pick an option. Open it to answer there.")
                }
                try await deliver(text, to: session, runner: runner)
                await refreshSessionStatuses(force: true)
            } catch {
                if (sessionDrafts[session.id] ?? "").isEmpty { sessionDrafts[session.id] = text }
                Notifier.send(kind: .sessions, title: "Message not sent", subtitle: label(task),
                              body: error.localizedDescription, session: session.worktreeId, task: task.id)
            }
        }
    }
}
