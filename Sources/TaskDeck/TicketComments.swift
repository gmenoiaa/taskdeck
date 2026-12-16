import Foundation

/// New comments other people wrote on a task's ticket, as the notice and the bell tell them.
struct TicketCommentNews: Codable, Hashable {
    /// How many came since the user last cleared or answered them.
    var count: Int
    /// The newest one: who wrote it, how it starts, and when.
    var author: String
    var text: String
    var at: Date
}

/// Which of a ticket's comments were already told, saved on its task and synced with it. Only the
/// lead Mac moves `seenAt` on; `readAt` any Mac.
struct TicketCommentMarks: Codable, Hashable {
    /// The ticket they are about: a task pointed at another ticket starts with a first look.
    var ticket: String
    /// When the newest comment already looked at was written, by the tracker's clock.
    var seenAt: Date
    /// Up to when the user dealt with them: cleared, answered, or read before they were told.
    var readAt: Date?
    /// The last ones told, kept after they are cleared: the operator compares them.
    var news: TicketCommentNews?

    /// What still waits for the user.
    var waiting: TicketCommentNews? {
        news.flatMap { $0.at > (readAt ?? .distantPast) ? $0 : nil }
    }

    /// These marks with whatever `local` was further on with, so a newer copy of the task from
    /// another Mac does not bring back comments already told or cleared here.
    func keepingLater(of local: TicketCommentMarks?) -> TicketCommentMarks {
        guard let local, local.ticket == ticket else { return self }
        var out = self
        out.seenAt = max(seenAt, local.seenAt)
        out.readAt = [readAt, local.readAt].compactMap { $0 }.max()
        if let mine = local.news, mine.at > (news?.at ?? .distantPast) { out.news = mine }
        return out
    }
}

enum TicketComments {
    /// Compares a ticket just read with the marks of its task. `mine` are the user's ids in that
    /// tracker, lowercased. Returns the marks to save and the comments that are news, oldest
    /// first; nil when nothing changed, or when a comment has no date to compare.
    static func look(at comments: [TicketDetail.Comment], ticket: String, marks: TicketCommentMarks?,
                     mine: Set<String>) -> (marks: TicketCommentMarks, fresh: [TicketDetail.Comment])? {
        // Redmine lists every change of the ticket here too, with no text.
        let written = comments.filter { !$0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !written.contains(where: { $0.at == nil }) else { return nil }
        let newest = written.compactMap(\.at).max() ?? .distantPast
        // The first look only takes note, or every old ticket would be news.
        guard var out = marks, out.ticket == ticket else {
            return (TicketCommentMarks(ticket: ticket, seenAt: newest), [])
        }
        guard newest > out.seenAt else { return nil }
        let fresh = written.filter { comment in
            (comment.at ?? .distantPast) > out.seenAt && comment.automated != true
                && !(comment.authorId.map { mine.contains($0.lowercased()) } ?? false)
        }
        out.seenAt = newest
        if let last = fresh.last, let at = last.at {
            out.news = TicketCommentNews(count: fresh.count + (out.waiting?.count ?? 0), author: last.author,
                                         text: excerpt(last.body), at: at)
        }
        return (out, fresh)
    }

    static func excerpt(_ body: String) -> String {
        let text = GitHub.plain(body)
        return text.count > 200 ? String(text.prefix(199)) + "…" : text
    }
}

/// The message that asks a task's session to read a new comment on its ticket. Like
/// `PullRequestAsk`, it is fixed text with the ticket's address, never the comment's words: those
/// are somebody else's, and the agent reads them from the tracker itself.
enum TicketCommentAsk {
    /// Its name in `NotificationSettings.askMessages` and in `board ask`.
    static let name = "comment"
    static let button = "Ask Session to Check"
    static let sent = "Its session was asked to check."
    static let template = "There is a new comment on ticket {ref} ({url}). Read it in the tracker and check whether it changes anything for your work here. Ask me before doing anything the ticket itself does not ask for. If you cannot read the ticket, say so."

    static func message(ref: String, url: String, custom: String? = nil) -> String {
        let own = (custom ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var text = own.isEmpty ? template : own
        if !text.contains("{url}"), !text.contains("{ref}") { text += " Ticket: {ref} ({url})" }
        if url.isEmpty { text = text.replacingOccurrences(of: " ({url})", with: "") }
        // One line: a line break would send a terminal only the first part.
        return text.replacingOccurrences(of: "{ref}", with: ref).replacingOccurrences(of: "{url}", with: url)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }
}

extension AppStore {
    static let commentPrefix = "comment-"
    /// More tickets than this with news at once come as one banner.
    private static let commentBanners = 3

    /// The ticket a task is about, as its comment marks name it.
    nonisolated static func commentTicket(_ task: TaskItem) -> String {
        "\(task.projectId?.uuidString ?? "")|\(task.ref.lowercased())"
    }

    /// Looks for new comments in tickets just read, and tells about them. Only on the lead Mac;
    /// the others get the marks with the tasks. With the notification off the session and the
    /// operator still hear of them, and nothing is listed for the user.
    func noticeTicketComments(_ read: [(task: TaskItem, detail: TicketDetail)]) async {
        guard isLead, !read.isEmpty else { return }
        // Who the user is in each tracker, or their own comments would be news. A space that does
        // not say keeps its marks, so the next look finds the same comments.
        var mine: [UUID: Set<String>] = [:]
        for (id, some) in Dictionary(grouping: read, by: { $0.task.projectId }) {
            guard let id, let space = project(id), let url = some.first?.task.url,
                  let ids = try? await TicketFetcher.myIds(project: space, url: url) else { continue }
            mine[id] = ids
        }
        await waitForFirstSync()
        // Both took a while: another Mac may lead now, or have told some of these.
        guard isLead else { return }
        var told: [(task: TaskItem, news: TicketCommentNews, fresh: Int)] = []
        var changed = false
        for (asked, detail) in read {
            guard let space = asked.projectId, let ids = mine[space], let i = tasks.firstIndex(where: { $0.id == asked.id }) else { continue }
            let ticket = Self.commentTicket(asked)
            // Pointed at another ticket while this one was read.
            guard ticket == Self.commentTicket(tasks[i]), !tasks[i].archived else { continue }
            // Comments on one of the task's own pull requests are told as pull request news.
            if let pr = CodeReview.pullRequest(asked.url),
               (tasks[i].pullRequests ?? []).contains(where: { $0.id == "\(pr.slug.lowercased())#\(pr.number)" }) { continue }
            guard let (found, fresh) = TicketComments.look(at: detail.comments, ticket: ticket, marks: tasks[i].commentMarks, mine: ids)
            else { continue }
            var marks = found
            let news = fresh.isEmpty ? nil : marks.news
            // Already read in the task's details, or not wanted: nothing to list or to show.
            let show = notify.comments && marks.waiting != nil
            if !notify.comments, let news { marks.readAt = max(marks.readAt ?? .distantPast, news.at) }
            tasks[i].commentMarks = marks
            changed = true
            if let news { tellSession(of: tasks[i], news: news, fresh: fresh.count, show: show, told: &told) }
        }
        if changed { save() }
        bannerComments(told)
    }

    /// One ticket's news: to its session by itself when the settings say so, the banner after that
    /// so it can say how it went; otherwise it joins `told`, for a banner with the button.
    private func tellSession(of task: TaskItem, news: TicketCommentNews, fresh: Int, show: Bool,
                             told: inout [(task: TaskItem, news: TicketCommentNews, fresh: Int)]) {
        guard notify.autoAskComments, sessionForTicket(task) != nil else {
            if show { told.append((task, news, fresh)) }
            return
        }
        Task {
            let problem = await askAboutComment(task, held: true)
            if show { bannerComment(task, news: news, fresh: fresh, note: problem ?? TicketCommentAsk.sent, button: problem != nil) }
        }
    }

    private func bannerComments(_ told: [(task: TaskItem, news: TicketCommentNews, fresh: Int)]) {
        guard told.count > Self.commentBanners else {
            for item in told { bannerComment(item.task, news: item.news, fresh: item.fresh, note: nil, button: true) }
            return
        }
        let lines = told.prefix(4).map { "\($0.news.author) on \(label($0.task))" }.joined(separator: "\n")
        Notifier.send(kind: .comments, title: "New comments on \(told.count) tickets", body: lines + (told.count > 4 ? "\n…" : ""),
                      opens: [.notifications])
    }

    private func bannerComment(_ task: TaskItem, news: TicketCommentNews, fresh: Int, note: String?, button: Bool) {
        let body = (news.text.isEmpty ? news.author : "\(news.author): \(news.text)") + (fresh > 1 ? " (and \(fresh - 1) more)" : "")
        let asks = button && sessionForTicket(task) != nil
        sendUnlessOperatorDoes(task: task.id, row: Self.commentPrefix + task.id.uuidString) {
            Notifier.send(kind: .comments, title: "New comment on \(task.displayRef)", subtitle: task.title.isEmpty ? nil : task.title,
                          body: [note, body].compactMap { $0 }.joined(separator: " "), link: URL(string: task.url),
                          opens: [.comments, .link], askTicket: asks ? task.id : nil, task: task.id)
        }
    }

    /// The session on this Mac to ask about a task's ticket: among those that take messages, the
    /// one waiting on the user, else the one working, else the newest. A ticket belongs to the whole
    /// task, so unlike a pull request it names no session of its own.
    func sessionForTicket(_ task: TaskItem) -> AgentSession? {
        let able = sessions(of: task)
            .filter { !$0.isRemote && $0.worktreeId != nil && Runners.of($0)?.capabilities.contains(.message) == true }
            .map { (session: $0, status: status(of: $0)) }
            .filter { $0.status?.kind != .gone }
        return Self.noticeSession(among: able, link: nil)
    }

    /// Sends the task's session the message about its ticket's new comment, and returns why it
    /// could not be sent, or nil. `held`: nobody pressed a button, so the same limits as for pull
    /// requests hold (`autoAskHeld`), counted per task.
    func askAboutComment(_ task: TaskItem, held: Bool) async -> String? {
        await refreshSessionStatuses(force: true)
        guard let session = sessionForTicket(task), let runner = Runners.of(session) else {
            return "No session of this task on this Mac takes messages."
        }
        let key = "ticket:\(task.id.uuidString)"
        let now = Date()
        if held, let reason = Self.autoAskHeld(status: status(of: session), earlier: autoAsked[key] ?? [], now: now) { return reason }
        let text = TicketCommentAsk.message(ref: task.displayRef, url: task.url, custom: notify.askMessages[TicketCommentAsk.name])
        do {
            try await deliver(text, to: session, runner: runner)
        } catch {
            return "Its session could not be asked: \(error.localizedDescription)"
        }
        if held {
            autoAsked[key] = (autoAsked[key] ?? []).filter { now.timeIntervalSince($0) < Self.autoAskWindow } + [now]
        }
        await refreshSessionStatuses(force: true)
        return nil
    }

    /// The button on a comment's banner, or on its row in the bell: handing it to the session deals with it.
    func askAboutComment(task id: UUID) {
        guard let task = task(id) else { return }
        Task {
            if let problem = await askAboutComment(task, held: false) {
                Notifier.send(kind: .sessions, title: "Message not sent", subtitle: label(task), body: problem,
                              session: sessionForTicket(task)?.worktreeId, link: URL(string: task.url),
                              opens: [.session, .task], task: id)
            } else if let news = task.commentMarks?.waiting {
                settleComments([id], upTo: news.at)
            }
        }
    }

    /// Takes comments off the bell's list. `upTo` leaves one that came meanwhile.
    func settleComments(_ ids: Set<UUID>, upTo: Date? = nil) {
        var changed = false
        for i in tasks.indices where ids.contains(tasks[i].id) {
            guard let news = tasks[i].commentMarks?.waiting else { continue }
            tasks[i].commentMarks?.readAt = min(news.at, upTo ?? news.at)
            changed = true
        }
        if changed { save() }
    }

    /// The Comments tab shows a ticket up to `newest`: what was not told yet needs no banner. One
    /// already told stays in the bell until it is cleared or answered, like everything else there.
    func sawComments(task id: UUID, newest: Date?) {
        guard let newest, let i = tasks.firstIndex(where: { $0.id == id }), let marks = tasks[i].commentMarks,
              marks.ticket == Self.commentTicket(tasks[i]), marks.waiting == nil,
              newest > marks.seenAt, newest > (marks.readAt ?? .distantPast) else { return }
        tasks[i].commentMarks?.readAt = newest
        save()
    }
}
