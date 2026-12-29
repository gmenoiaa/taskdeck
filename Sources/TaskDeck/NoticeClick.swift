import SwiftUI

/// A place a click on a notification can go. Saved by name with each notification sent
/// (`SentNotice.opens`) and in its banner, so never rename one.
enum NoticeTarget: String, CaseIterable {
    case standup
    /// The agent session the news names, in its runner.
    case session
    /// The page in the browser: a pull request, its checks, a ticket.
    case link
    /// The task's details, on the description, the comments or the tracked time.
    case task, comments, time
    /// The task's card on the board, where the agent queue is answered.
    case board
    /// The operator's own session.
    case `operator`
    /// The Inbox, on its tickets, its notifications or its reviews.
    case assigned, notifications, reviews
    /// The window that sends tracked time to the tracker.
    case unlogged

    /// For a notification that does not say where its click goes.
    static let usual: [NoticeTarget] = [.standup, .session, .link, .task]
}

/// Where a click on a notification goes: the first of `targets` that can still be opened. The
/// banner, the bell's row and the Inbox's row of the same news all go through it
/// (`AppStore.openNotice`), so they cannot disagree.
///
/// A click goes to where the news is dealt with. When that is the session, because it waits or was
/// asked to act, it opens the session; when there is something to read or decide first, that.
struct NoticeClick: Equatable {
    var targets: [NoticeTarget] = NoticeTarget.usual
    var task: UUID?
    /// A worktree id.
    var session: String?
    var link: URL?
    var standup: UUID?
    var space: UUID?

    /// What goes in a banner's `userInfo`.
    var info: [String: Any] {
        var info: [String: Any] = ["opens": targets.map(\.rawValue)]
        if let task { info["about"] = task.uuidString }
        if let session { info["session"] = session }
        if let link { info["link"] = link.absoluteString }
        if let standup { info["standup"] = standup.uuidString }
        if let space { info["space"] = space.uuidString }
        return info
    }
}

extension NoticeClick {
    /// Reads a banner back. One sent before banners said where they go opens the usual, and
    /// names its task the way its buttons do.
    init(info: [AnyHashable: Any]) {
        func id(_ keys: String...) -> UUID? {
            keys.lazy.compactMap { (info[$0] as? String).flatMap(UUID.init(uuidString:)) }.first
        }
        self.init(targets: NoticeTarget.named(info["opens"] as? [String]),
                  task: id("about", "operatorTask", "reminderTask", "askTask", "stopTimer", "moveToDone", "task"),
                  session: info["session"] as? String, link: (info["link"] as? String).flatMap(URL.init(string:)),
                  standup: id("standup"), space: id("space", "operatorSpace"))
    }
}

extension NoticeTarget {
    /// The saved names, leaving out any a newer version added. Nil is a notification from before
    /// they were saved; an empty list is one that only brings the app forward.
    static func named(_ names: [String]?) -> [NoticeTarget] {
        names.map { $0.compactMap(NoticeTarget.init(rawValue:)) } ?? usual
    }
}

extension PullRequestAsk {
    /// Where a click on this news goes. `asked`: its session is asked about it without the user
    /// (`NotificationSettings.autoAsks`), so the work, or what holds it up, is in the session.
    func opens(asked: Bool) -> [NoticeTarget] {
        switch self {
        // GitHub only names the files in conflict; it is resolved in the session.
        case .conflict: return [.session, .link]
        // What failed, or what the reviewer wrote, comes first while nobody is on it.
        case .checks, .feedback: return asked ? [.session, .link] : [.link, .task]
        // To merge it.
        case .approved: return [.link, .task]
        // The page has nothing left to do; the task shows what is still open.
        case .merged: return [.task, .link]
        }
    }

    /// The same for the bell's row, which is about everything that holds the pull request up at
    /// once: the session only when all of it is dealt with there.
    static func opens(_ pr: TaskPullRequest, asked: (PullRequestAsk) -> Bool) -> [NoticeTarget] {
        let each = fitting(pr).filter { $0 != .approved }.map { $0.opens(asked: asked($0)) }
        return each.first { $0.first != .session } ?? each.first ?? [.link, .task]
    }
}

extension TaskPullRequest {
    /// Its page on GitHub for this news: the checks tab when checks failed and nothing else is said.
    func page(for asks: [PullRequestAsk]) -> URL? {
        asks.filter { $0 != .approved } == [.checks] ? url?.appendingPathComponent("checks") : url
    }
}

extension Notifier.OperatorNotice {
    /// Where a click on the operator's notice goes.
    var opens: [NoticeTarget] {
        switch self {
        // It asks for something the session needs; with no session, the task, else the operator.
        case .escalate: return [.session, .task, .operator]
        case .mergeable: return [.link, .task]
        // The fix starts in the session that made the change.
        case .failed: return [.session, .link, .task]
        case .answered: return [.session, .task]
        }
    }
}

extension AppStore.WaitingItem {
    /// Where a click on its row goes. `asked` as for `PullRequestAsk.opens`.
    func click(asked: (PullRequestAsk) -> Bool) -> NoticeClick {
        var click = NoticeClick(task: task?.id, session: session?.worktreeId, link: link, space: task?.projectId)
        switch kind {
        case .yourTurn: click.targets = [.session, .task]
        case .pullRequest:
            let pr = task?.pullRequestList.first { AppStore.pullRequestPrefix + $0.id == id }
            click.targets = pr.map { PullRequestAsk.opens($0, asked: asked) } ?? [.link, .task]
        case .reviewRequest: click.targets = [.link]
        case .ticketComment: click.targets = [.comments]
        case .reminder: click.targets = [.task]
        case .repository, .notStarted: click.targets = [.board]
        case .assigned: click.targets = [.assigned]
        }
        return click
    }
}

extension AppStore {
    /// Opens what a notification is about: the first of its targets that can be opened now.
    func openNotice(_ click: NoticeClick) {
        guard let target = click.targets.first(where: { canOpen($0, click) }) else { return }
        open(target, click)
    }

    /// Whether the thing is still there: a session removed or a task deleted since gives way to
    /// the next target. News that names no session never opens one: the task may have several.
    func canOpen(_ target: NoticeTarget, _ click: NoticeClick) -> Bool {
        switch target {
        case .standup: return project(click.standup) != nil
        case .session: return click.session != nil && noticeSession(named: click.session, task: click.task, link: click.link) != nil
        case .link: return click.link != nil
        case .task, .comments, .time, .board: return click.task.flatMap { task($0) } != nil
        case .operator: return operatorState.session != nil
        case .assigned, .notifications, .reviews, .unlogged: return true
        }
    }

    func open(_ target: NoticeTarget, _ click: NoticeClick) {
        switch target {
        case .standup: openStandup = click.standup
        case .session:
            guard let session = noticeSession(named: click.session, task: click.task, link: click.link) else { return }
            Task { await Runners.reveal(session) }
        case .link:
            if let link = click.link { openNoticeLink(link, space: click.space ?? click.task.flatMap { task($0) }?.projectId) }
        case .task, .comments, .time:
            openTaskTab = target == .comments ? .comments : target == .time ? .time : nil
            openTask = click.task
        case .board: showOnBoard = click.task
        case .operator: Task { await openOperator() }
        case .assigned: openInbox = .assigned
        case .notifications: openInbox = .notifications
        case .reviews: openInbox = .reviews
        case .unlogged: openPending = true
        }
    }

    func openWaiting(_ item: WaitingItem) {
        openNotice(item.click { asksByItself($0, item) })
    }

    /// The session a pull request was found in, or the one that can be told about it, when it
    /// opens from here. Another Mac's does only with Claude Code.
    func session(of pr: TaskPullRequest, task: TaskItem) -> AgentSession? {
        let own = pr.worktreeId.flatMap { id in sessions(of: task).first { $0.worktreeId == id } } ?? sessionToAsk(about: pr, task: task)
        return own.flatMap { status(of: $0)?.kind == .gone || ($0.isRemote && $0.runnerId != ClaudeCodeRunner.id) ? nil : $0 }
    }

    /// Whether that news of the item's pull request goes to its session without the user.
    private func asksByItself(_ ask: PullRequestAsk, _ item: WaitingItem) -> Bool {
        guard notify.autoAsks(ask), let task = item.task,
              let pr = task.pullRequestList.first(where: { Self.pullRequestPrefix + $0.id == item.id }) else { return false }
        return sessionToAsk(about: pr, task: task) != nil
    }
}

/// Opens the Inbox a notification asked for. On the main window and on the menu bar's label, like
/// `StandupOpener`: either can be missing, and whichever sees the request first takes it.
private struct InboxOpener: ViewModifier {
    @Environment(AppStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content
            .onAppear { open() }
            .onChange(of: store.openInbox) { open() }
    }

    private func open() {
        guard let tab = store.openInbox else { return }
        store.openInbox = nil
        store.showInbox(tab, space: nil)
        openWindow(id: "inbox")
        NSApp.activate(ignoringOtherApps: true)
    }
}

extension View {
    func opensInbox() -> some View { modifier(InboxOpener()) }
}
