import Foundation

/// What a pull request's session can be asked to do about news on it, from the notification's
/// button or the task's pull request list.
enum PullRequestAsk: String, CaseIterable {
    case conflict, checks, feedback

    /// The button's text.
    var button: String {
        switch self {
        case .conflict: return "Ask Session to Resolve"
        case .checks: return "Ask Session to Fix"
        case .feedback: return "Ask Session to Check"
        }
    }

    /// The message typed into the session. One line, and nothing from GitHub in it: a review's
    /// text is somebody else's words, and the agent reads them from the pull request itself.
    func message(slug: String, number: Int) -> String {
        let page = "https://github.com/\(slug)/pull/\(number)"
        switch self {
        case .conflict:
            return "Pull request #\(number) (\(page)) has a merge conflict with its base branch. Resolve the conflict and push."
        case .checks:
            return "Checks failed on pull request #\(number) (\(page)). Find out what failed, fix it and push."
        case .feedback:
            return "There are new reviews or comments on pull request #\(number) (\(page)). Read them and check whether anything needs fixing."
        }
    }

    /// The asks that make sense for the pull request as GitHub last described it.
    static func fitting(_ pr: TaskPullRequest) -> [PullRequestAsk] {
        guard pr.isOpen else { return [] }
        var asks: [PullRequestAsk] = []
        if pr.conflict == true { asks.append(.conflict) }
        if pr.checks == "failing" { asks.append(.checks) }
        if pr.changesRequested == true || pr.approved == true || (pr.waiting ?? 0) > 0 { asks.append(.feedback) }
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

    /// Sends the ask to the pull request's session. A failure is told in a banner: the button
    /// that started this may have been pressed with the app out of sight.
    func ask(_ ask: PullRequestAsk, pullRequest id: String, task taskId: UUID) {
        guard let task = tasks.first(where: { $0.id == taskId }),
              let pr = task.pullRequestList.first(where: { $0.id == id }) else { return }
        guard let session = sessionToAsk(about: pr, task: task), let runner = Runners.of(session) else {
            Notifier.send(kind: .sessions, title: "Message not sent", subtitle: label(task),
                          body: "No session on this Mac can be asked about pull request #\(pr.number).", link: pr.url)
            return
        }
        let text = ask.message(slug: pr.slug, number: pr.number)
        Task {
            do {
                try await runner.send(text, to: session)
                await refreshSessionStatuses(force: true)
            } catch {
                Notifier.send(kind: .sessions, title: "Message not sent", subtitle: label(task),
                              body: error.localizedDescription, session: session.worktreeId)
            }
        }
    }
}
