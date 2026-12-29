import Foundation
import AppKit
import UserNotifications

/// Which notifications the app sends. Every field has a default, so a file saved before a field
/// existed still loads.
struct NotificationSettings: Codable, Equatable {
    /// An agent stopped, opened a pull request, or the queue could not start one.
    var sessions = true
    /// A pull request of one of the board's tasks was merged or closed, approved, someone
    /// reviewed or commented on it, its checks failed or it cannot be merged for a conflict.
    var pullRequests = true
    /// Somebody commented on the ticket of one of the board's tasks.
    var comments = true
    /// A ticket was assigned to me in a tracker.
    var assigned = true
    /// Somebody asked for my review of a pull request, on any GitHub account gh is signed in to;
    /// and whether one asked of a team I am in counts.
    var reviewRequests = true
    var reviewRequestsTeams = true
    /// Time stopped and not logged yet, once a day from `unloggedHour` on.
    var unlogged = true
    var unloggedHour = 18
    /// A timer that has been running for `longTimerHours`, and again each time that passes.
    var longTimer = true
    var longTimerHours = 2
    /// What the Dock badge shows.
    var badge = DockBadge.waiting
    /// Extra things the waiting count includes, off unless asked for.
    var badgeAssigned = false
    var badgePullRequests = false
    /// At the Mac for `noTimerMinutes` during working hours with no timer running.
    var noTimer = true
    var noTimerMinutes = 10
    var workFrom = 9
    var workTo = 19
    var noTimerWeekends = false
    /// Moving a card to an In progress column starts its timer.
    var autoStartInProgress = true
    /// Moving a card to another column asks whether its ticket's status should change too.
    var askStatusOnMove = true
    /// News on a pull request is sent to its session without the banner's button being pressed:
    /// failed checks, a merge conflict, a review or comment, an approval, a merge.
    var autoAskChecks = false
    var autoAskConflict = false
    var autoAskFeedback = false
    var autoAskApproved = false
    var autoAskMerged = false
    /// The same for a new comment on the task's ticket.
    var autoAskComments = false
    /// The user's own text for a message to a session, by `PullRequestAsk` name or
    /// `TicketCommentAsk.name`, sent by the button and by itself alike. None, or an empty one, is
    /// the `template` of either.
    var askMessages: [String: String] = [:]
    /// The banner's sound: empty for the macOS default, `none` for silence, otherwise the name
    /// of one of the system sounds bundled with the app ("Glass", "Submarine"…).
    var sound = ""
    /// Before a space's daily standup, by the minutes set on that space.
    var standup = true
    /// A task's reminder came due.
    var reminders = true
    /// The channels besides this Mac's banners, by `NotificationChannel.id`: whether each is on
    /// and which kinds go to it.
    var channels: [String: ChannelSettings] = [:]

    enum DockBadge: String, Codable { case waiting, timer, none }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessions = try c.decodeIfPresent(Bool.self, forKey: .sessions) ?? true
        pullRequests = try c.decodeIfPresent(Bool.self, forKey: .pullRequests) ?? true
        comments = try c.decodeIfPresent(Bool.self, forKey: .comments) ?? true
        assigned = try c.decodeIfPresent(Bool.self, forKey: .assigned) ?? true
        reviewRequests = try c.decodeIfPresent(Bool.self, forKey: .reviewRequests) ?? true
        reviewRequestsTeams = try c.decodeIfPresent(Bool.self, forKey: .reviewRequestsTeams) ?? true
        unlogged = try c.decodeIfPresent(Bool.self, forKey: .unlogged) ?? true
        unloggedHour = try c.decodeIfPresent(Int.self, forKey: .unloggedHour) ?? 18
        longTimer = try c.decodeIfPresent(Bool.self, forKey: .longTimer) ?? true
        longTimerHours = try c.decodeIfPresent(Int.self, forKey: .longTimerHours) ?? 2
        badge = try c.decodeIfPresent(DockBadge.self, forKey: .badge) ?? .waiting
        badgeAssigned = try c.decodeIfPresent(Bool.self, forKey: .badgeAssigned) ?? false
        badgePullRequests = try c.decodeIfPresent(Bool.self, forKey: .badgePullRequests) ?? false
        noTimer = try c.decodeIfPresent(Bool.self, forKey: .noTimer) ?? true
        noTimerMinutes = try c.decodeIfPresent(Int.self, forKey: .noTimerMinutes) ?? 10
        workFrom = try c.decodeIfPresent(Int.self, forKey: .workFrom) ?? 9
        workTo = try c.decodeIfPresent(Int.self, forKey: .workTo) ?? 19
        noTimerWeekends = try c.decodeIfPresent(Bool.self, forKey: .noTimerWeekends) ?? false
        autoStartInProgress = try c.decodeIfPresent(Bool.self, forKey: .autoStartInProgress) ?? true
        askStatusOnMove = try c.decodeIfPresent(Bool.self, forKey: .askStatusOnMove) ?? true
        autoAskChecks = try c.decodeIfPresent(Bool.self, forKey: .autoAskChecks) ?? false
        autoAskConflict = try c.decodeIfPresent(Bool.self, forKey: .autoAskConflict) ?? false
        autoAskFeedback = try c.decodeIfPresent(Bool.self, forKey: .autoAskFeedback) ?? false
        autoAskApproved = try c.decodeIfPresent(Bool.self, forKey: .autoAskApproved) ?? false
        autoAskMerged = try c.decodeIfPresent(Bool.self, forKey: .autoAskMerged) ?? false
        autoAskComments = try c.decodeIfPresent(Bool.self, forKey: .autoAskComments) ?? false
        askMessages = try c.decodeIfPresent([String: String].self, forKey: .askMessages) ?? [:]
        sound = try c.decodeIfPresent(String.self, forKey: .sound) ?? ""
        standup = try c.decodeIfPresent(Bool.self, forKey: .standup) ?? true
        reminders = try c.decodeIfPresent(Bool.self, forKey: .reminders) ?? true
        channels = try c.decodeIfPresent([String: ChannelSettings].self, forKey: .channels) ?? [:]
    }

    /// Whether this ask is sent to the session by itself.
    func autoAsks(_ ask: PullRequestAsk) -> Bool {
        switch ask {
        case .checks: return autoAskChecks
        case .conflict: return autoAskConflict
        case .feedback: return autoAskFeedback
        case .approved: return autoAskApproved
        case .merged: return autoAskMerged
        }
    }
}

extension AppStore {
    /// Orca is only asked in the background when a notification depends on the answer.
    var watchesSessionsInBackground: Bool {
        queueNeedsAttention || notify.sessions || notify.pullRequests || notify.badge == .waiting
            // The operator waits for sessions to stop, and watches its own.
            || operatorState.session != nil || operatorWaits > 0 || !runningScouts.isEmpty
            // Or the Mac would stay awake, or fall asleep, on what a session was doing when the app was last in front.
            || KeepAwake.Prefs.current.watchesSessions
    }

    /// One thing waiting for me: what the Dock badge counts and the toolbar's list shows.
    struct WaitingItem: Identifiable {
        enum Kind { case yourTurn, pullRequest, ticketComment, repository, notStarted, assigned, reminder, reviewRequest }
        let id: String
        let kind: Kind
        /// Nil for a ticket assigned to me that is not on the board: it has no task yet.
        var task: TaskItem?
        /// The space of a ticket or a review request, which have no task to say it.
        var ownSpace: UUID?
        var space: UUID? { task?.projectId ?? ownSpace }
        /// What to show in the task's place when there is none: the ticket's reference and title.
        var title: String?
        var session: AgentSession?
        var detail: String
        /// What the session asks for or last said, under the detail.
        var note: String?
        /// The page of a pull request or ticket. Where a click on the row goes is in `click`.
        var link: URL?
    }

    /// What the bell and the Dock badge show: everything waiting, less what was cleared by hand.
    /// Nor what one of the operator's notices listed there already says (`OperatorHold`).
    var waitingItems: [WaitingItem] {
        let covered = OperatorHold.coveredRows(operatorState.notices)
        return uncleared.filter { !covered.contains($0.id) }
    }

    /// The same with those rows, for a list that does not have the operator's notices.
    var uncleared: [WaitingItem] { everythingWaiting.filter { !clearedWaiting.contains($0.id) } }

    /// Takes items off the list without dealing with them. Each comes back the next time it
    /// happens: a session that works again and stops again, a queue start that fails again.
    func clearWaiting(_ ids: [String]) {
        // A reminder does not happen again, so clearing one removes it rather than noting it.
        let reminders = Set(ids.filter { $0.hasPrefix(Self.reminderPrefix) }.map { String($0.dropFirst(Self.reminderPrefix.count)) })
        if !reminders.isEmpty {
            for i in tasks.indices where tasks[i].reminders != nil {
                tasks[i].reminders?.removeAll { reminders.contains($0.id.uuidString) }
            }
        }
        // A request told once is not told again, so there is nothing to note for it either.
        let reviews = Set(ids.filter { $0.hasPrefix(Self.reviewPrefix) })
        if !reviews.isEmpty { reviewRequests.open.removeAll { reviews.contains(Self.reviewPrefix + $0.id) } }
        // Comments are marked on their task, so a Mac that syncs later does not list them again.
        let comments = ids.filter { $0.hasPrefix(Self.commentPrefix) }
        settleComments(Set(comments.compactMap { UUID(uuidString: String($0.dropFirst(Self.commentPrefix.count))) }))
        clearedWaiting.formUnion(ids.filter { id in
            ![Self.reminderPrefix, Self.reviewPrefix, Self.commentPrefix].contains { id.hasPrefix($0) }
        })
        save()
    }

    /// Drops the note of a cleared item once the thing itself is gone, so the next occurrence shows.
    func forgetCleared() {
        // Without Orca's answer the sessions are unknown, not gone.
        guard !clearedWaiting.isEmpty, sessionStatuses != nil else { return }
        let still = clearedWaiting.intersection(everythingWaiting.map(\.id))
        if still != clearedWaiting {
            clearedWaiting = still
            save()
        }
    }

    /// Whether a session is listed as waiting for me: its turn is over and its task is not finished.
    /// On a finished task it stopped because the work is over, and only waits to be cleaned up.
    func waitsForMe(_ status: SessionStatus, on task: TaskItem) -> Bool { status.kind == .yourTurn && !isDone(task) }

    /// Everything waiting for me, most pressing first: each one is cleared by acting on it.
    private var everythingWaiting: [WaitingItem] {
        var items: [WaitingItem] = []
        let queue = queueColumn?.id
        for task in tasks where !task.archived {
            if task.status == queue, let note = task.queueNote {
                // A queued task that needs a repository or could not be started.
                items.append(note == TaskItem.needsRepository
                    ? WaitingItem(id: "repo-\(task.id)", kind: .repository, task: task, detail: "Pick a repository")
                    : WaitingItem(id: "queue-\(task.id)", kind: .notStarted, task: task, detail: "Agent not started: \(note)"))
            }
            for reminder in task.reminderList where reminder.firedAt != nil {
                items.append(WaitingItem(id: Self.reminderPrefix + reminder.id.uuidString, kind: .reminder, task: task,
                                         detail: "Reminder from \(Reminders.label(reminder.at))",
                                         note: reminder.note.isEmpty ? nil : reminder.note))
            }
            for session in sessions(of: task) {
                guard let status = status(of: session) else { continue }
                if waitsForMe(status, on: task) {
                    items.append(WaitingItem(id: Self.turnRow(session), kind: .yourTurn, task: task, session: session,
                                             detail: "Your turn in \(session.name)", note: status.summary))
                }
            }
            if let news = task.commentMarks?.waiting {
                items.append(WaitingItem(id: Self.commentPrefix + task.id.uuidString, kind: .ticketComment, task: task,
                                         detail: news.count == 1 ? "\(news.author) commented on the ticket"
                                             : "\(news.count) new comments on the ticket, the last by \(news.author)",
                                         note: news.text.isEmpty ? nil : news.text, link: URL(string: task.url)))
            }
            for pr in task.pullRequestList {
                guard let attention = pr.attention else { continue }
                items.append(WaitingItem(id: Self.pullRequestPrefix + pr.id, kind: .pullRequest, task: task,
                                         session: session(of: pr, task: task), detail: "\(pr.label): \(attention)", note: pr.title,
                                         link: pr.page(for: PullRequestAsk.fitting(pr))))
            }
        }
        // One line per ticket, whatever the Dock badge counts: these are what "ticket assigned to
        // you" notifications are about, so they have to be findable here afterwards.
        for ticket in assignedPending {
            items.append(WaitingItem(id: "assigned-\(ticket.id)", kind: .assigned, ownSpace: ticket.projectId,
                                     title: "\(ticket.displayRef) \(ticket.title)",
                                     detail: "Assigned to you, not on the board"))
        }
        for request in reviewRequestsPending {
            items.append(WaitingItem(id: Self.reviewPrefix + request.id, kind: .reviewRequest,
                                     ownSpace: projects.first { $0.owns(slug: request.slug) }?.id,
                                     title: "\(request.pullRequest.ref) \(request.title)",
                                     detail: request.asks, link: request.link))
        }
        return items
    }

    /// The Dock badge's number. Assigned tickets and pull requests, review requests included, count only when the setting
    /// asks for them; the bell lists them either way.
    var waitingCount: Int {
        waitingItems.filter {
            ($0.kind != .assigned || notify.badgeAssigned) && (($0.kind != .pullRequest && $0.kind != .reviewRequest) || notify.badgePullRequests)
        }.count + operatorState.notices.filter(\.open).count
    }

    static let reminderPrefix = "reminder-"

    func label(_ task: TaskItem) -> String {
        let text = "\(task.displayRef) \(task.title)".trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? "(untitled)" : text
    }

    /// Compares each session with the last look: an agent that stopped working. The first look
    /// after launch only takes note. What happens to a pull request is noticed from GitHub's
    /// answers instead, in `noticePullRequest`.
    func noticeSessionChanges() {
        // No answer from Orca says nothing about the sessions, so the last look is kept.
        guard sessionStatuses != nil else { return }
        var seen: [String: SessionStatus.Kind] = [:]
        for task in tasks where !task.archived {
            // Only this Mac's sessions: another Mac notifies about its own, so each stop is told once.
            for session_ in sessions(of: task) where !session_.isRemote {
                guard let id = session_.worktreeId, let status = status(of: session_) else { continue }
                seen[id] = status.kind
                if status.isBusy { toldTurns.remove(Self.turnRow(session_)) }
                if let before = sessionKinds[id], Self.wasAnswered(from: before, to: status.kind) { noticeAnswered(task) }
                // From monitoring too: the agent may end there without working again. Going
                // into it is no stop, the agent carries on by itself.
                guard let before = sessionKinds[id], before != status.kind,
                      before == .working || before == .monitoring else { continue }
                switch status.kind {
                case .yourTurn, .prOpen, .idle:
                    guard notify.sessions else { break }
                    let title = status.kind == .prOpen ? "Pull request opened"
                        : status.kind == .yourTurn ? "Your turn" : "Agent stopped"
                    // The banner says what the agent wants, so the session need not be opened
                    // to find out whether it can wait. A click goes to where it is answered: the
                    // pull request once there is one, otherwise the session in its runner.
                    let link = status.kind == .prOpen ? status.prURL : nil
                    let session = link == nil ? id : nil
                    let reply = canReply(to: session_, status: status) ? id : nil
                    let name = label(task), summary = status.summary
                    let row = Self.turnRow(session_)
                    let post = { [weak self] in
                        // Only a banner with the agent's words stands for what the operator would say.
                        if summary != nil { self?.toldTurns.insert(row) }
                        Notifier.send(kind: .sessions, title: title, subtitle: summary == nil ? nil : name, body: summary ?? name,
                                      session: session, link: link, reply: reply, task: task.id)
                    }
                    if status.kind == .yourTurn, status.ask != nil {
                        // Only the user answers these, so there is nothing to wait for.
                        uncover(Self.turnRow(session_))
                        post()
                    } else {
                        sendUnlessOperatorDoes(task: task.id, row: Self.turnRow(session_), post: post)
                    }
                case .working, .monitoring, .gone, .prMerged, .prClosed:
                    break
                }
            }
        }
        sessionKinds = seen
    }

    /// A stopped session that works again was given a message: somebody is working on its task.
    /// Not from monitoring, which the agent leaves by itself.
    nonisolated static func wasAnswered(from before: SessionStatus.Kind, to now: SessionStatus.Kind) -> Bool {
        now == .working && (before == .yourTurn || before == .idle || before == .prOpen)
    }

    /// Offers to start the task's timer when its session was just answered and no timer runs on
    /// it. At most every half hour per task: a conversation with the agent is many answers.
    private func noticeAnswered(_ task: TaskItem) {
        guard notify.noTimer, !task.isRunning else { return }
        let now = Date()
        if let last = answeredRemindedAt[task.id], now.timeIntervalSince(last) < 1800 { return }
        answeredRemindedAt[task.id] = now
        Notifier.send(kind: .time, title: "No timer running", subtitle: label(task),
                      body: "Its session is working again, and no timer is running on it.",
                      startTask: task.id, since: now)
    }

    /// Whether a stopped session can be answered from its banner: its runner takes messages, and
    /// it is not stopped on a question with choices or a permission, where typed text would pick one.
    func canReply(to session: AgentSession, status: SessionStatus) -> Bool {
        Runners.of(session)?.capabilities.contains(.message) == true && !status.isBusy && status.takesReply && status.ask == nil
    }

    /// Sends `text` to a session through its runner. A session that carries on under a new id
    /// (Claude Code resumes it as a new one) is followed there, so its task keeps it.
    func deliver(_ text: String, to session: AgentSession, runner: any SessionRunner) async throws {
        guard let moved = try await runner.send(text, to: session), let old = session.worktreeId, moved != old else { return }
        var changed = false
        for t in tasks.indices {
            guard var sessions = tasks[t].sessions, let s = sessions.firstIndex(where: { $0.worktreeId == old }) else { continue }
            sessions[s].worktreeId = moved
            tasks[t].sessions = sessions
            changed = true
        }
        if changed { save() }
    }

    /// Sends what was typed in a session's banner to that session. The session is looked at
    /// again first: the banner may be hours old. With `report` (a reply from a phone), the outcome
    /// goes there rather than to a banner.
    func reply(_ text: String, toSession worktree: String, report: ((Error?) -> Void)? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let task = tasks.first(where: { sessions(of: $0).contains { $0.worktreeId == worktree && !$0.isRemote } }),
              let session = sessions(of: task).first(where: { $0.worktreeId == worktree && !$0.isRemote }),
              let runner = Runners.of(session) else {
            report?(ToolFailure.failed("That session is no longer on this Mac's board."))
            return
        }
        Task {
            await refreshSessionStatuses(force: true)
            do {
                guard let status = status(of: session), canReply(to: session, status: status) else {
                    throw ToolFailure.failed("\(session.name) is no longer waiting for a message. Open it to answer there.")
                }
                try await deliver(text, to: session, runner: runner)
                await refreshSessionStatuses(force: true)
                report?(nil)
            } catch {
                if let report { return report(error) }
                Notifier.send(kind: .sessions, title: "Reply not sent", subtitle: label(task),
                              body: error.localizedDescription, session: worktree, task: task.id)
            }
        }
    }

    /// Works out what is news in GitHub's answer about a pull request, marks it on `pr` as said,
    /// and sends it when `announce`. The first answer only takes note of what is already there,
    /// except an end: a pull request Orca reported as open and GitHub now says is merged is news.
    /// News a session can act on goes through `tellPullRequest`, which sends it to the session
    /// too when the settings say so, with or without banners.
    func noticePullRequest(_ report: GitHub.PullRequestReport, old: TaskPullRequest, new pr: inout TaskPullRequest,
                           task: TaskItem, announce: Bool) {
        let tell = announce && notify.pullRequests
        var said = Set(old.announced ?? [])

        if let seen = old.feedbackSeenAt {
            let fresh = report.feedback.items.filter { $0.at > seen }
            if let newest = fresh.last {
                if announce, let page = pr.url { announceFeedback(fresh, on: report.feedback, task: task, page: page, pr: pr) }
                pr.feedbackSeenAt = newest.at
            }
        } else {
            pr.feedbackSeenAt = report.feedback.items.last?.at ?? .distantPast
        }

        if let state = pr.state, state == "merged" || state == "closed" {
            if said.insert(state).inserted, announce, old.state == "open" {
                // Moving to Done is offered once nothing else of the task is open. Never archiving:
                // that is always the user's own doing.
                let last = state == "merged" && !task.archived && role(of: task.status) != .done
                    && !task.pullRequestList.contains { $0.id != pr.id && $0.isOpen && $0.hidden != true }
                if state == "merged" {
                    tellPullRequest(.merged, pr, task, title: "Pull request #\(pr.number) merged", body: label(task),
                                    done: last ? task.id : nil)
                } else if tell {
                    let number = pr.number, link = pr.url, name = label(task)
                    sendUnlessOperatorDoes(task: task.id, row: Self.pullRequestPrefix + pr.id) {
                        Notifier.send(kind: .pullRequests, title: "Pull request #\(number) closed without merging",
                                      body: name, link: link, task: task.id)
                    }
                }
            }
        } else {
            // Reopened: its next end is news again.
            said.subtract(["merged", "closed"])
        }

        // Once per push: a failure that is still there five minutes later is the same failure.
        if pr.isOpen, let sha = pr.headSha {
            said = said.filter { !$0.contains(":") || $0.hasSuffix(":" + sha) }
            let first = old.checkedAt == nil
            if pr.checks == "failing", said.insert("checks:" + sha).inserted, announce, !first {
                tellPullRequest(.checks, pr, task, title: "Checks failed on pull request #\(pr.number)", body: label(task))
            }
            if pr.conflict == true, said.insert("conflict:" + sha).inserted, announce, !first {
                tellPullRequest(.conflict, pr, task, title: "Pull request #\(pr.number) has a merge conflict", body: label(task))
            }
        }
        pr.announced = said.isEmpty ? nil : said.sorted()
    }

    /// New reviews or comments on a session's pull request, in one banner: the weightiest first
    /// (changes asked for, then an approval, then a comment), with who wrote it and how it starts.
    func announceFeedback(_ fresh: [GitHub.PullRequestFeedback.Item], on feedback: GitHub.PullRequestFeedback,
                          task: TaskItem, page: URL, pr: TaskPullRequest? = nil) {
        guard !fresh.isEmpty else { return }
        let lead = fresh.last { $0.kind == .changesRequested } ?? fresh.last { $0.kind == .approved } ?? fresh.last!
        let title: String
        switch lead.kind {
        case .changesRequested: title = "Changes requested on #\(feedback.number)"
        case .approved: title = "Pull request #\(feedback.number) approved"
        case .comment: title = "New comment on #\(feedback.number)"
        }
        let text = lead.plain
        var body = text.isEmpty ? lead.author : "\(lead.author): \(text.count > 200 ? String(text.prefix(199)) + "…" : text)"
        if fresh.count > 1 { body += " (and \(fresh.count - 1) more)" }
        guard let pr else {
            if notify.pullRequests { Notifier.send(kind: .pullRequests, title: title, subtitle: label(task), body: body, link: page, task: task.id) }
            return
        }
        // Approvals alone are their own news: there is nothing to read and fix.
        tellPullRequest(fresh.contains { $0.kind != .approved } ? .feedback : .approved, pr, task,
                        title: title, subtitle: label(task), body: body)
    }

    /// Shortly before each space's standup, once a day: has the update written, then reminds. Called
    /// every few seconds, so a reminder held back for the writing goes out in a later round.
    func noticeStandups() {
        // One Mac writes and reminds.
        guard notify.standup, isLead else { return }
        let now = Date()
        for space in standupSpaces {
            guard let meeting = space.standup?.reminderDue(now: now, lastReminded: standupRemindedAt[space.id]) else { continue }
            // Also while the user is away from this Mac: the text is there when they are back.
            if currentStandup(space, now: now) == nil, standupWriting[space.id] == nil, standupTried[space.id] != meeting {
                standupTried[space.id] = meeting
                standupWriting[space.id] = now
                Task { await prepareStandup(space.id) }
            }
            // Asleep or locked, a banner would arrive late or unseen; the menu bar still offers the
            // update. Leading while the user is at no Mac, it goes to the phone.
            guard !isAway || leadsInTheirAbsence else { continue }
            let writing = standupWriting[space.id]
            if let writing, StandupSettings.reminderWaits(writingSince: writing, meeting: meeting, now: now) { continue }
            standupRemindedAt[space.id] = now
            save()
            let body: String
            if currentStandup(space, now: now) != nil {
                body = "Your update is written. Click to open and copy it."
            } else if writing != nil {
                body = "Your update is still being written. Click to open it."
            } else if let failure = standupFailure[space.id] {
                body = "Your update could not be written: \(failure) Click to try again."
            } else {
                body = "Click to have the update written."
            }
            let time = meeting.formatted(date: .omitted, time: .shortened)
            Notifier.send(kind: .standup, title: "Standup at \(time) · \(space.name)", body: body, standup: space.id)
        }
    }

    /// The two reminders about time: stopped time not logged at the end of the day, and a timer that
    /// has been running for hours. Called every few seconds; each sends at most once per occasion.
    func noticeTimers() {
        let now = Date()
        // Away from the Mac, the question asked on return covers the running timer.
        if notify.longTimer, awaySince == nil {
            let step = TimeInterval(max(1, notify.longTimerHours)) * 3600
            for task in tasks where task.isRunning {
                // Only this Mac's timers: another Mac tells about the ones it runs.
                for entry in task.entries where entry.end == nil && entry.isLocal {
                    let times = Int(entry.duration(now: now) / step)
                    guard times >= 1, times > (longTimerReminders[entry.id] ?? 0) else { continue }
                    longTimerReminders[entry.id] = times
                    Notifier.send(kind: .time, title: "Timer still running",
                                  body: "\(label(task)) has been running for \(Fmt.short(entry.duration(now: now))).",
                                  opens: [.time], stopTimer: task.id)
                }
            }
        }
        if notify.unlogged, isLead, Calendar.current.component(.hour, from: now) >= notify.unloggedHour,
           !(unloggedRemindedAt.map { Calendar.current.isDate($0, inSameDayAs: now) } ?? false) {
            let pending = pendingLogTasks
            let seconds = pending.reduce(0) { $0 + $1.unloggedSeconds }
            guard seconds >= 60 else { return }
            unloggedRemindedAt = now
            save()
            let where_ = pending.count == 1 ? label(pending[0]) : "\(pending.count) tasks"
            Notifier.send(kind: .time, title: "Time not logged yet", body: "\(Fmt.short(seconds)) on \(where_) is not on Redmine yet.",
                          opens: [.unlogged])
        }
    }
}

/// Notification Centre banners. They need the signed app bundle; a bare binary has none to send from.
enum Notifier {
    private static var available: Bool { Bundle.main.bundleIdentifier != nil }
    private static let delegate = Presenter()

    /// macOS shows no banner for the app in front unless it is told to, and the app is often in
    /// front when something it watches changes.
    private final class Presenter: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
            completionHandler([.banner, .list, .sound])
        }

        func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                    withCompletionHandler completionHandler: @escaping () -> Void) {
            let info = response.notification.request.content.userInfo
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                let click = NoticeClick(info: info)
                Task { @MainActor in Notifier.onOpen?(click) }
            }
            if let task = (info["reminderTask"] as? String).flatMap(UUID.init(uuidString:)),
               let id = (info["reminder"] as? String).flatMap(UUID.init(uuidString:)) {
                let snooze: Notifier.Snooze
                switch response.actionIdentifier {
                case Notifier.snoozeHourAction: snooze = .hour
                case Notifier.snoozeTomorrowAction: snooze = .tomorrow
                // Clicked or dismissed: it stays in the bell's list.
                default: completionHandler(); return
                }
                Task { @MainActor in Notifier.onReminder?(task, id, snooze) }
            }
            if let ask = PullRequestAsk.allCases.first(where: { Notifier.askPrefix + $0.rawValue == response.actionIdentifier }),
               let task = (info["askTask"] as? String).flatMap(UUID.init(uuidString:)), let pr = info["askPullRequest"] as? String {
                Task { @MainActor in Notifier.onAsk?(ask, pr, task) }
            }
            if response.actionIdentifier == Notifier.askTicketAction, let task = (info["askTask"] as? String).flatMap(UUID.init(uuidString:)) {
                Task { @MainActor in Notifier.onAskTicket?(task) }
            }
            if response.actionIdentifier == Notifier.replyAction, let session = info["reply"] as? String,
               let text = (response as? UNTextInputNotificationResponse)?.userText {
                Task { @MainActor in Notifier.onReply?(text, session) }
            }
            if response.actionIdentifier == Notifier.reviewAction, let link = info["review"] as? String {
                Task { @MainActor in Notifier.onReview?(link) }
            }
            if response.actionIdentifier == Notifier.reviewNowAction, let link = info["review"] as? String {
                Task { @MainActor in Notifier.onReviewNow?(link) }
            }
            if response.actionIdentifier == Notifier.cleanReviewAction,
               let id = (info["cleanReview"] as? String).flatMap(UUID.init(uuidString:)) {
                Task { @MainActor in Notifier.onCleanReview?(id) }
            }
            if response.actionIdentifier == Notifier.stopAction, let id = (info["stopTimer"] as? String).flatMap(UUID.init(uuidString:)) {
                Task { @MainActor in Notifier.onStopTimer?(id) }
            }
            if response.actionIdentifier == Notifier.doneAction, let id = (info["moveToDone"] as? String).flatMap(UUID.init(uuidString:)) {
                Task { @MainActor in Notifier.onMoveToDone?(id) }
            }
            if response.actionIdentifier.hasPrefix("operator-pick-"),
               let index = Int(response.actionIdentifier.dropFirst("operator-pick-".count)),
               let choices = info["operatorChoices"] as? [String], choices.indices.contains(index),
               let kind = (info["operatorNotice"] as? String).flatMap(Notifier.OperatorNotice.init(rawValue:)) {
                let notice = Notifier.OperatorButtons(
                    kind: kind, task: (info["operatorTask"] as? String).flatMap(UUID.init(uuidString:)),
                    space: (info["operatorSpace"] as? String).flatMap(UUID.init(uuidString:)),
                    link: (info["link"] as? String).flatMap(URL.init(string:)), session: info["session"] as? String,
                    record: (info["operatorRecord"] as? String).flatMap(UUID.init(uuidString:)))
                let question = info["operatorQuestion"] as? String ?? ""
                Task { @MainActor in Notifier.onOperatorChoice?(choices[index], question, notice) }
            }
            if let action = Notifier.OperatorAction(rawValue: response.actionIdentifier),
               let kind = (info["operatorNotice"] as? String).flatMap(Notifier.OperatorNotice.init(rawValue:)) {
                let notice = Notifier.OperatorButtons(
                    kind: kind, task: (info["operatorTask"] as? String).flatMap(UUID.init(uuidString:)),
                    space: (info["operatorSpace"] as? String).flatMap(UUID.init(uuidString:)),
                    link: (info["link"] as? String).flatMap(URL.init(string:)), session: info["session"] as? String,
                    record: (info["operatorRecord"] as? String).flatMap(UUID.init(uuidString:)))
                let text = (response as? UNTextInputNotificationResponse)?.userText
                Task { @MainActor in Notifier.onOperator?(action, notice, text) }
            }
            if response.actionIdentifier == Notifier.startAction,
               let id = (info["task"] as? String).flatMap(UUID.init(uuidString:)), let since = info["since"] as? Double {
                Task { @MainActor in Notifier.onStart?(id, Date(timeIntervalSince1970: since)) }
            }
            completionHandler()
        }
    }

    /// Set by the store from `NotificationSettings.sound`.
    static var sound = ""
    /// Set by the store: a notification was sent, to keep in the history.
    @MainActor static var onSent: ((SentNotice) -> Void)?
    /// Set by the store from `NotificationSettings.channels`.
    static var channelSettings: [String: ChannelSettings] = [:]

    /// Where notifications go besides this Mac's banners.
    static let channels: [any NotificationChannel] = [PushoverChannel(), TelegramChannel()]

    /// The sounds that can be picked: the system's alert sounds that build.sh copied into the
    /// bundle. Empty when running without the bundle.
    static var sounds: [String] {
        (Bundle.main.urls(forResourcesWithExtension: "aiff", subdirectory: nil) ?? [])
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted()
    }

    private static var notificationSound: UNNotificationSound? {
        switch sound {
        case "": return .default
        case "none": return nil
        // A sound no longer in the bundle would play nothing at all; the default is better.
        case let name where sounds.contains(name): return UNNotificationSound(named: UNNotificationSoundName(name + ".aiff"))
        default: return .default
        }
    }

    static let startAction = "start-timer"
    private static let startCategory = "no-timer"
    /// Set by the store: the reminder's "Start Timer" button.
    @MainActor static var onStart: ((UUID, Date) -> Void)?
    enum Snooze { case hour, tomorrow }
    static let snoozeHourAction = "snooze-hour"
    static let snoozeTomorrowAction = "snooze-tomorrow"
    private static let reminderCategory = "reminder"
    /// Set by the store: a task reminder was put off with one of its buttons.
    @MainActor static var onReminder: ((UUID, UUID, Snooze) -> Void)?
    /// Each is both the action's and its category's identifier.
    static let replyAction = "reply-session"
    static let stopAction = "stop-timer"
    static let doneAction = "move-to-done"
    static let reviewAction = "start-review"
    static let reviewNowAction = "start-review-now"
    static let cleanReviewAction = "clean-review"
    /// Set by the store: text typed in a session's banner, and the session's worktree id.
    @MainActor static var onReply: ((String, String) -> Void)?
    /// Set by the store: "Stop Timer" on the banner of a timer that has run for hours.
    @MainActor static var onStopTimer: ((UUID) -> Void)?
    /// Set by the store: "Move to Done" on the banner of a merged pull request.
    @MainActor static var onMoveToDone: ((UUID) -> Void)?
    /// Set by the store: "Choose Options…" on a review request's banner, with the pull request's link.
    @MainActor static var onReview: ((String) -> Void)?
    /// "Start Review" beside it, which starts the review without the sheet.
    @MainActor static var onReviewNow: ((String) -> Void)?
    /// "Clean Up" on the banner of a review whose pull request was merged or closed, with its task.
    @MainActor static var onCleanReview: ((UUID) -> Void)?
    /// A pull request banner's button: what to ask, and of which pull request's session.
    struct Ask {
        var ask: PullRequestAsk
        var task: UUID
        var pullRequest: String
    }
    /// Both the action's and the category's identifier, followed by the ask's name.
    static let askPrefix = "ask-session-"
    /// Set by the store: the button on a pull request's banner was pressed.
    @MainActor static var onAsk: ((PullRequestAsk, String, UUID) -> Void)?
    /// Both the action's and the category's identifier: the button on a ticket comment's banner.
    static let askTicketAction = "ask-about-ticket"
    /// Set by the store: that button was pressed, with the task's id.
    @MainActor static var onAskTicket: ((UUID) -> Void)?
    /// The operator's notices and the buttons each carries. Where the banner's own
    /// click goes is in `opens`.
    enum OperatorNotice: String, CaseIterable {
        case escalate, mergeable, answered, failed
    }
    /// Each is both an action's identifier and what the store does with it.
    enum OperatorAction: String, CaseIterable {
        case reply = "operator-reply"
        case openTask = "operator-open-task"
        case openOperator = "operator-open"
        case openLink = "operator-open-link"
        case openSession = "operator-open-session"
        case stopAnswering = "operator-stop-answering"

        var action: UNNotificationAction {
            switch self {
            case .reply:
                return UNTextInputNotificationAction(identifier: rawValue, title: "Reply to Operator…", options: [],
                                                     textInputButtonTitle: "Send", textInputPlaceholder: "Your answer to the operator")
            case .openTask: return UNNotificationAction(identifier: rawValue, title: "Open Task", options: [.foreground])
            case .openOperator: return UNNotificationAction(identifier: rawValue, title: "Open Operator", options: [])
            case .openLink: return UNNotificationAction(identifier: rawValue, title: "Open Pull Request", options: [])
            case .openSession: return UNNotificationAction(identifier: rawValue, title: "Open Session", options: [])
            case .stopAnswering: return UNNotificationAction(identifier: rawValue, title: "Stop Answering Sessions in This Space", options: [.destructive])
            }
        }
    }
    struct OperatorButtons {
        var kind: OperatorNotice
        var task: UUID?
        var space: UUID?
        var link: URL?
        var session: String?
        /// The saved notice (`OperatorNoticeRecord`) an answer is marked on.
        var record: UUID?

        /// The buttons, the first one shown on the banner and the others under Options. Open Task
        /// only with a task and Open Pull Request only with a link, so no button does nothing.
        /// `session`: the notice names a session of this Mac, the task's that the news is about.
        static func actions(_ kind: OperatorNotice, task: Bool, link: Bool, session: Bool = false) -> [OperatorAction] {
            let all: [OperatorAction]
            switch kind {
            case .escalate: all = [.reply, .openSession, .openTask, .openOperator]
            case .mergeable, .failed: all = [.openLink, .openSession, .openTask, .reply]
            case .answered: return [.openSession, .reply, .stopAnswering]
            }
            return all.filter { ($0 != .openTask || task) && ($0 != .openLink || link) && ($0 != .openSession || session) }
        }

        static func category(_ kind: OperatorNotice, task: Bool, link: Bool, session: Bool = false) -> String {
            "operator-\(kind.rawValue)\(task ? "-task" : "")\(link ? "-link" : "")\(session && kind != .answered ? "-session" : "")"
        }

        static let choicePrefix = "operator-choice-"
        /// How many notices with answers of their own keep their buttons.
        static let choiceCategoriesKept = 20
        static func choiceAction(_ index: Int) -> String { "operator-pick-\(index)" }

        /// The operator's own answers first, then the notice's usual buttons. Named by time, so
        /// the oldest are the first to go.
        static func choiceCategory(_ kind: OperatorNotice, choices: [String], task: Bool, link: Bool,
                                   session: Bool = false) -> UNNotificationCategory {
            let picks = choices.enumerated().map { index, choice in
                UNNotificationAction(identifier: choiceAction(index), title: choice, options: [])
            }
            let stamp = String(format: "%015.3f", Date().timeIntervalSince1970)
            return UNNotificationCategory(identifier: choicePrefix + stamp + "-" + UUID().uuidString.prefix(8),
                                          actions: picks + actions(kind, task: task, link: link, session: session).map(\.action),
                                          intentIdentifiers: [])
        }

        static var categories: [UNNotificationCategory] {
            OperatorNotice.allCases.flatMap { kind in
                [false, true].flatMap { task in
                    [false, true].flatMap { link in
                        [false, true].map { session in
                            UNNotificationCategory(identifier: category(kind, task: task, link: link, session: session),
                                                   actions: actions(kind, task: task, link: link, session: session).map(\.action),
                                                   intentIdentifiers: [])
                        }
                    }
                }
            }
        }
    }
    /// Set by the store: a button on one of the operator's notices, with the text typed for Reply.
    @MainActor static var onOperator: ((OperatorAction, OperatorButtons, String?) -> Void)?
    /// Set by the store: one of the answers the operator offered was picked, with its question.
    @MainActor static var onOperatorChoice: ((String, String, OperatorButtons) -> Void)?
    /// Set by the store: a click on a banner itself, with where it goes.
    @MainActor static var onOpen: ((NoticeClick) -> Void)?

    static func setUp() {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = delegate
        // .badge is needed for the Dock badge too: once an app asks for notifications, macOS hides
        // its Dock badge unless badges were part of the request.
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        let start = UNNotificationAction(identifier: startAction, title: "Start Timer", options: [])
        let hour = UNNotificationAction(identifier: snoozeHourAction, title: "Snooze 1 Hour", options: [])
        let tomorrow = UNNotificationAction(identifier: snoozeTomorrowAction, title: "Tomorrow Morning", options: [])
        let asks = PullRequestAsk.allCases.map { ask in
            UNNotificationCategory(identifier: askPrefix + ask.rawValue, actions: [
                UNNotificationAction(identifier: askPrefix + ask.rawValue, title: ask.button, options: [])], intentIdentifiers: [])
        }
        let reply = UNTextInputNotificationAction(identifier: replyAction, title: "Reply…", options: [],
                                                  textInputButtonTitle: "Send", textInputPlaceholder: "Message to the session")
        let stop = UNNotificationAction(identifier: stopAction, title: "Stop Timer", options: [])
        let done = UNNotificationAction(identifier: doneAction, title: "Move to Done", options: [])
        // It opens a sheet to confirm, so the app has to come forward. The one without the dots
        // starts the review as the sheet would have filled it in, and stays in the background.
        let review = UNNotificationAction(identifier: reviewAction, title: CodeReview.optionsButton, options: [.foreground])
        let reviewNow = UNNotificationAction(identifier: reviewNowAction, title: "Start Review", options: [])
        let cleanReview = UNNotificationAction(identifier: cleanReviewAction, title: "Clean Up", options: [])
        let askTicket = UNNotificationAction(identifier: askTicketAction, title: TicketCommentAsk.button, options: [])
        center.setNotificationCategories(Set([
            UNNotificationCategory(identifier: askTicketAction, actions: [askTicket], intentIdentifiers: []),
            UNNotificationCategory(identifier: reviewAction, actions: [reviewNow, review], intentIdentifiers: []),
            UNNotificationCategory(identifier: cleanReviewAction, actions: [cleanReview], intentIdentifiers: []),
            UNNotificationCategory(identifier: replyAction, actions: [reply], intentIdentifiers: []),
            UNNotificationCategory(identifier: stopAction, actions: [stop], intentIdentifiers: []),
            UNNotificationCategory(identifier: doneAction, actions: [done], intentIdentifiers: []),
            UNNotificationCategory(identifier: startCategory, actions: [start], intentIdentifiers: []),
            UNNotificationCategory(identifier: reminderCategory, actions: [hour, tomorrow], intentIdentifiers: [])]
            + asks + OperatorButtons.categories))
    }

    /// Shows a banner on this Mac and hands the same text to every channel that is on and takes
    /// `kind`. Whether `kind` is wanted at all is decided by the caller, from `NotificationSettings`.
    /// With `reminder`, it carries the snooze buttons and a click opens that task.
    /// With `startTask`, the notification carries a "Start Timer" button for that task, counting
    /// from `since`. With `ask`, it carries the button that sends that ask to the pull request's
    /// session, and with `askTicket` (a task) the one that asks its session to read the ticket's new
    /// comment; with `reply` (a worktree id), a text field whose text goes to that session; with
    /// `stopTimer`, the button that stops the task's timer, with `done`, the one that moves it to Done, and with `review` (a pull
    /// request's link), the two that start its review, at once or from the review sheet; with `cleanReview`
    /// (a review's task), the one that removes its worktree and archives it; with `operatorNotice`, the
    /// buttons of that operator notice (`OperatorButtons`), about `task` in `space`. Any notice about
    /// a task names it in `task`, unless one of the others does: the history opens it.
    /// A click goes to the first of `opens` that is still there: the standup, the agent session
    /// (a worktree id), the link, then the task, unless the caller says otherwise. With none, or
    /// an empty list, it only brings the app forward.
    static func send(kind: Notice.Kind, title: String, subtitle: String? = nil, body: String, startTask: UUID? = nil,
                     since: Date? = nil, standup: UUID? = nil, session: String? = nil, link: URL? = nil,
                     opens: [NoticeTarget]? = nil, reminder: (task: UUID, id: UUID)? = nil, ask: Ask? = nil, askTicket: UUID? = nil, reply: String? = nil,
                     stopTimer: UUID? = nil, done: UUID? = nil, review: String? = nil, cleanReview: UUID? = nil,
                     operatorNotice: OperatorNotice? = nil, task: UUID? = nil, space: UUID? = nil, choices: [String] = [],
                     operatorRecord: UUID? = nil) {
        // The operator's buttons and answers stay on the Mac: a channel gets its text only. So do
        // Start Review, which starts an agent on somebody else's code, and a review's Clean Up.
        var actions: [Notice.Action] = []
        if let startTask, let since { actions.append(.startTimer(task: startTask, since: since)) }
        if let reminder {
            actions += [.snoozeHour(task: reminder.task, reminder: reminder.id), .snoozeTomorrow(task: reminder.task, reminder: reminder.id)]
        }
        if let ask { actions.append(.ask(ask.ask.rawValue, task: ask.task, pullRequest: ask.pullRequest)) }
        if let askTicket { actions.append(.askTicket(task: askTicket)) }
        if let stopTimer { actions.append(.stopTimer(stopTimer)) }
        if let done { actions.append(.moveToDone(done)) }
        forward(Notice(kind: kind, title: title, subtitle: subtitle, body: body, link: link, actions: actions,
                       reply: operatorNotice == nil ? reply : nil))
        let about = task ?? reminder?.task ?? ask?.task ?? startTask ?? stopTimer ?? done
        let click = NoticeClick(targets: opens ?? NoticeTarget.usual, task: about, session: session, link: link,
                                standup: standup, space: space)
        // Kept even when macOS shows no banner. An operator's notice is kept with its answers instead.
        if kind != .test, operatorRecord == nil {
            let sent = SentNotice(kind: kind.rawValue, title: title, subtitle: subtitle, body: body, task: about,
                                  session: session, link: link, standup: standup, opens: click.targets.map(\.rawValue))
            Task { @MainActor in onSent?(sent) }
        }
        guard available else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        if let subtitle { content.subtitle = subtitle }
        content.body = body
        // The list of what was sent has one text per notification.
        let body = [subtitle, body].compactMap { $0 }.joined(separator: "\n")
        content.sound = notificationSound
        var info = click.info
        if let startTask, let since {
            content.categoryIdentifier = startCategory
            info["task"] = startTask.uuidString
            info["since"] = since.timeIntervalSince1970
        }
        if let reminder {
            content.categoryIdentifier = reminderCategory
            info["reminderTask"] = reminder.task.uuidString
            info["reminder"] = reminder.id.uuidString
        }
        if let ask {
            content.categoryIdentifier = askPrefix + ask.ask.rawValue
            info["askTask"] = ask.task.uuidString
            info["askPullRequest"] = ask.pullRequest
        }
        if let askTicket {
            content.categoryIdentifier = askTicketAction
            info["askTask"] = askTicket.uuidString
        }
        if let reply {
            content.categoryIdentifier = replyAction
            info["reply"] = reply
        }
        if let stopTimer {
            content.categoryIdentifier = stopAction
            info["stopTimer"] = stopTimer.uuidString
        }
        if let done {
            content.categoryIdentifier = doneAction
            info["moveToDone"] = done.uuidString
        }
        if let review {
            content.categoryIdentifier = reviewAction
            info["review"] = review
        }
        if let cleanReview {
            content.categoryIdentifier = cleanReviewAction
            info["cleanReview"] = cleanReview.uuidString
        }
        var choiceCategory: UNNotificationCategory?
        if let operatorNotice {
            content.categoryIdentifier = OperatorButtons.category(operatorNotice, task: task != nil, link: link != nil,
                                                                  session: session != nil)
            info["operatorNotice"] = operatorNotice.rawValue
            if let task { info["operatorTask"] = task.uuidString }
            if let space { info["operatorSpace"] = space.uuidString }
            if let operatorRecord { info["operatorRecord"] = operatorRecord.uuidString }
            if !choices.isEmpty {
                // A notice's own answers need a category of their own, made for it.
                let category = OperatorButtons.choiceCategory(operatorNotice, choices: choices, task: task != nil, link: link != nil,
                                                              session: session != nil)
                content.categoryIdentifier = category.identifier
                info["operatorChoices"] = choices
                info["operatorQuestion"] = String(content.body.prefix(300))
                choiceCategory = category
            }
        }
        content.userInfo = info
        record(title: title, body: body, problem: nil)
        let post = {
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { error in
                    if let error { record(title: title, body: body, problem: "macOS refused it: " + error.localizedDescription) }
                }
        }
        guard let choiceCategory else { post(); return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationCategories { existing in
            // The last few notices' answers stay pickable; older ones fall back to the fixed buttons.
            let kept = existing.filter { !$0.identifier.hasPrefix(OperatorButtons.choicePrefix) }
            let recent = existing.filter { $0.identifier.hasPrefix(OperatorButtons.choicePrefix) }
                .sorted { $0.identifier < $1.identifier }.suffix(OperatorButtons.choiceCategoriesKept - 1)
            center.setNotificationCategories(kept.union(recent).union([choiceCategory]))
            post()
        }
    }

    /// Hands the notice to the channels that are on, set up and take its kind. Each one on its own:
    /// a slow or failing service holds up nothing else. A failure goes in the list of what was sent.
    private static func forward(_ notice: Notice) {
        for channel in channels where channelSettings[channel.id]?.sends(notice.kind) == true && channel.isConfigured {
            Task {
                do {
                    try await channel.deliver(notice)
                } catch {
                    record(title: notice.title, body: notice.text, problem: "\(channel.label) did not take it: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: What was sent

    /// The last notifications the app handed to macOS. Whether macOS showed them is not ours to
    /// know, so this is how to tell "never sent" from "sent and not shown".
    struct Sent: Identifiable {
        let id = UUID()
        let date: Date
        let title: String
        let body: String
        let problem: String?
    }

    private static let logKey = "sentNotifications"

    private static func record(title: String, body: String, problem: String?) {
        var list = UserDefaults.standard.array(forKey: logKey) as? [[String: Any]] ?? []
        var entry: [String: Any] = ["date": Date().timeIntervalSince1970, "title": title, "body": body]
        if let problem { entry["problem"] = problem }
        list.append(entry)
        UserDefaults.standard.set(Array(list.suffix(30)), forKey: logKey)
    }

    static func recent() -> [Sent] {
        (UserDefaults.standard.array(forKey: logKey) as? [[String: Any]] ?? []).reversed().compactMap { entry in
            guard let date = entry["date"] as? Double, let title = entry["title"] as? String else { return nil }
            return Sent(date: Date(timeIntervalSince1970: date), title: title,
                        body: entry["body"] as? String ?? "", problem: entry["problem"] as? String)
        }
    }

    /// What macOS allows this app to show, in words. Nil when everything is allowed.
    static func blocked() async -> String? {
        guard available else { return nil }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .denied: return "macOS is blocking TaskDeck's notifications."
        case .notDetermined: return "macOS has not been asked to allow TaskDeck's notifications yet."
        default: break
        }
        if settings.alertSetting != .enabled || settings.alertStyle == .none {
            return "TaskDeck's notifications are allowed, but their style is set to None, so nothing appears on screen."
        }
        return nil
    }
}
