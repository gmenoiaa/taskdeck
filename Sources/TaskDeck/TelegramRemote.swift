import Foundation

/// Remote control: what the connected Telegram chat may ask of this Mac beyond a notification's
/// own reply and buttons, so work can carry on with nobody at it. A fixed list of commands
/// (`TelegramInbox.Command`) and buttons (`TelegramOffer.Kind`), and that list is the limit: text
/// typed in the chat only ever reaches a session as its next message. Nothing here runs a
/// command, merges, writes to a tracker or GitHub, answers a permission, or changes a setting.
enum TelegramRemote {
    /// How far the chat may go on this Mac. A build that does not know a level reads it as off.
    enum Level: String, CaseIterable, Identifiable {
        case off, read, work
        var id: String { rawValue }

        var label: String {
            switch self {
            case .off: return "Off"
            case .read: return "Read and reply"
            case .work: return "Read, reply, start and stop work"
            }
        }

        var reads: Bool { self != .off }
        var works: Bool { self == .work }
    }

    /// Per Mac, in `UserDefaults`: each Mac has a bot of its own, and a laptop may allow less
    /// than the Mac that stays at home.
    static let key = "telegramRemote"
    static var level: Level { Level(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .off }

    /// `SentNotice.kind` of what was done from Telegram, in the Inbox's list.
    static let noticeKind = "telegram"
    /// Tasks or sessions in one list: a message holds 4096 characters and a phone a few rows.
    static let listed = 20

    /// What the phone offers when "/" is typed, and the help's list.
    static func commands(_ level: Level) -> [(name: String, what: String)] {
        let always = [(name: "waiting", what: "What is waiting for you")]
        guard level.reads else { return always }
        return always + [(name: "tasks", what: "Tasks on the board; add words to narrow it"),
                         (name: "task", what: "One task: its reference or words from its title"),
                         (name: "sessions", what: "This Mac's agent sessions"),
                         (name: "status", what: "This Mac: sessions, queue, awake or not")]
    }

    static func refusal(work: Bool, mac: String) -> String {
        work ? "\(TelegramMark.locked) Starting, stopping and moving work from Telegram is off on \(mac) (Settings, Notifications, Telegram, Remote control)."
            : "\(TelegramMark.locked) Remote control is off on \(mac). Turn it on in Settings, Notifications, Telegram."
    }

    // MARK: Text

    /// Whether every word typed is somewhere in the task's reference, title, space or column.
    static func matches(_ task: BoardTask, words: String) -> Bool {
        let hay = [task.ref, task.title, task.space, task.columnName].joined(separator: " ").lowercased()
        return words.lowercased().split(whereSeparator: \.isWhitespace).allSatisfy { hay.contains($0) }
    }

    static func name(_ task: BoardTask) -> String {
        let text = "\(task.ref) \(task.title)".trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? "(untitled)" : text
    }

    static func state(_ session: BoardSession) -> String {
        SessionStatus.Kind(rawValue: session.state).map { SessionStatus(kind: $0).label } ?? "Not known"
    }

    /// The session a list's line names: one waiting for the user, else one at work, else the newest.
    private static func headline(_ task: BoardTask) -> BoardSession? {
        let live = task.sessions.filter { $0.state != SessionStatus.Kind.gone.rawValue }
        return live.last { $0.state == SessionStatus.Kind.yourTurn.rawValue }
            ?? live.last { $0.state == SessionStatus.Kind.working.rawValue } ?? live.last
    }

    /// What the queue is doing with a task, in words; nil when it has nothing to say.
    static func queueText(_ note: String?) -> String? {
        guard let note else { return nil }
        return note == TaskItem.needsRepository ? "Waiting for a repository to be chosen" : "Agent not started: \(note)"
    }

    /// A text short enough for one or two lines on a phone.
    static func clip(_ text: String, to size: Int) -> String {
        text.count > size ? String(text.prefix(size - 1)).trimmingCharacters(in: .whitespaces) + "…" : text
    }

    /// The tasks under their columns, numbered as their buttons are, each led by the mark of its
    /// session's state; the last line says what the marks used stand for. `tasks` is already in
    /// the order to show and cut to what fits; `total` is how many there were.
    static func listing(_ tasks: [BoardTask], total: Int, words: String, mac: String) -> String {
        let narrowed = words.trimmingCharacters(in: .whitespaces)
        guard !tasks.isEmpty else {
            return narrowed.isEmpty ? "\(TelegramMark.list) No open task on \(mac)'s board." : "🔍 No task matches “\(narrowed)”."
        }
        var lines = ["\(TelegramMark.list) " + (narrowed.isEmpty ? "Tasks on \(mac) (\(total))" : "Tasks matching “\(narrowed)” on \(mac) (\(total))")]
        var column: String?
        var states: [String] = [], bare = false
        for (index, task) in tasks.enumerated() {
            if task.column != column {
                column = task.column
                lines.append("")
                lines.append("\(TelegramMark.column(role: task.role)) \(task.columnName)")
            }
            // The session's state, else why the queue holds the task, else that it has neither.
            let session = headline(task)
            let held = session == nil ? task.queueNote : nil
            if let session, !states.contains(session.state) { states.append(session.state) }
            if session == nil, held == nil { bare = true }
            let mark = session.map { TelegramMark.state(raw: $0.state) } ?? held.map(TelegramMark.queue) ?? TelegramMark.noSession
            lines.append("\(mark) \(index + 1). \(clip(name(task), to: 64))")
            if let queue = queueText(held) { lines.append("      \(clip(queue, to: 90))") }
        }
        if total > tasks.count {
            lines.append("")
            lines.append("\(TelegramMark.more) \(total - tasks.count) more. Send /tasks with words to narrow it.")
        }
        // In a fixed order, so the same list always explains itself the same way.
        let order: [SessionStatus.Kind?] = [.yourTurn, .working, .monitoring, .prOpen, .prMerged, .prClosed, .idle, nil]
        var legend = order.filter { kind in states.contains { SessionStatus.Kind(rawValue: $0) == kind } }
            .map { "\(TelegramMark.state($0)) \(TelegramMark.meaning($0))" }
        if bare { legend.append("\(TelegramMark.noSession) no session") }
        if !legend.isEmpty { lines += ["", legend.joined(separator: " · ")] }
        return lines.joined(separator: "\n")
    }

    /// One task, without its sessions' answers: those follow, a message each.
    static func card(_ task: BoardTask) -> String {
        var lines = ["\(TelegramMark.task) \(name(task))"]
        let place = [task.space.isEmpty ? nil : "\(TelegramMark.space) \(task.space)",
                     task.columnName.isEmpty ? nil : "\(TelegramMark.column(role: task.role)) \(task.columnName)"].compactMap { $0 }
        if !place.isEmpty { lines.append(place.joined(separator: " · ")) }
        let tracker = [task.trackerStatus, task.assignee.map { "assigned to \($0)" }].compactMap { $0 }.filter { !$0.isEmpty }
        if !tracker.isEmpty { lines.append("\(TelegramMark.ticket) Ticket: " + tracker.joined(separator: ", ")) }
        if let url = task.url { lines.append("\(TelegramMark.link) \(url)") }
        if let note = task.queueNote, let queue = queueText(note) {
            lines.append("\(TelegramMark.queue(note)) " + queue + (task.runOn.map { " (\($0))" } ?? ""))
        }
        if !task.pullRequests.isEmpty {
            lines.append("")
            lines.append("\(TelegramMark.pullRequests) Pull requests")
            for pr in task.pullRequests {
                let state = [(pr.draft == true ? "draft" : nil), pr.state, pr.attention].compactMap { $0 }.joined(separator: ", ")
                lines.append("• \(pr.repository)#\(pr.number)" + (state.isEmpty ? "" : " — \(state)"))
            }
        }
        let live = task.sessions.filter { $0.state != SessionStatus.Kind.gone.rawValue }
        lines.append("")
        if live.isEmpty {
            lines.append("\(TelegramMark.sessions) No session.")
        } else {
            lines.append("\(TelegramMark.sessions) Sessions")
            for session in live { lines.append("\(TelegramMark.state(raw: session.state)) \(session.name) (\(session.mac)) — \(state(session))") }
        }
        return lines.joined(separator: "\n")
    }

    /// A session's own message: a reply to it is that session's next message, when it takes one.
    static func sessionText(mark: String, name: String, state: String, note: String?, takesReply: Bool, why: String?) -> String {
        var lines = ["\(mark) \(name) — \(state)"]
        if let note, !note.isEmpty { lines.append(note) }
        if takesReply {
            lines += ["", "\(TelegramMark.reply) Reply to this message to write to the session."]
        } else if let why {
            lines += ["", "\(TelegramMark.note) \(why)"]
        }
        return lines.joined(separator: "\n")
    }

    /// Why a session cannot be written to from here, in a few words.
    static func whyNoReply(messages: Bool, status: SessionStatus?) -> String {
        guard messages else { return "Its runner takes no messages from here." }
        guard let status else { return "Its runner did not answer, so it cannot be written to now." }
        if status.isBusy { return "It is working: it takes a message once its turn is over." }
        if status.ask != nil { return "It waits on a question or a permission, answered on the Mac." }
        return "It takes no message now."
    }

    /// A long text in pieces a message can hold, cut at line ends where there is one.
    static func pieces(_ text: String, size: Int = 3800, most: Int = 3) -> [String] {
        var rest = Substring(text), out: [String] = []
        while !rest.isEmpty, out.count < most {
            guard rest.count > size else { out.append(String(rest)); rest = ""; break }
            let head = rest.prefix(size)
            let cut = head.lastIndex(of: "\n").map { head.distance(from: head.startIndex, to: $0) }.flatMap { $0 > size / 2 ? $0 : nil } ?? size
            out.append(String(rest.prefix(cut)))
            rest = rest.dropFirst(cut)
        }
        if !rest.isEmpty, let last = out.popLast() { out.append(last + "\n…cut here. The rest is in the session on the Mac.") }
        return out.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// The offers as rows of buttons; each press sends back only its place among them.
    static func rows(_ offers: [TelegramOffer], perRow: Int) -> [[TelegramAPI.Button]] {
        let buttons = offers.enumerated().map { index, offer in
            TelegramAPI.Button(title: offer.title.count > 40 ? String(offer.title.prefix(39)) + "…" : offer.title,
                               data: TelegramInbox.offerData(index))
        }
        let width = max(perRow, 1)
        return stride(from: 0, to: buttons.count, by: width).map { Array(buttons[$0..<min($0 + width, buttons.count)]) }
    }
}

/// The marks the bot's messages start their lines with, so a phone shows at a glance what a line
/// is about. In one place, so a state has the same mark in every message. Only for the chat:
/// what is kept for the Mac's own lists (`keepFromTelegram`) stays plain.
enum TelegramMark {
    static let done = "✅", refused = "⚠️", locked = "🔒", question = "❓", stopped = "🛑", cancelled = "✖️"
    static let reply = "↩️", note = "ℹ️", more = "➕", link = "🔗", comment = "💬"
    static let list = "📋", task = "📌", space = "📂", ticket = "🎫", pullRequests = "🔀", sessions = "🤖"
    static let mac = "🖥", remote = "🎛", repository = "📁", waiting = "⏳", noSession = "▫️", move = "↪️", answer = "📄"

    static func state(_ kind: SessionStatus.Kind?) -> String {
        switch kind {
        case .working: return "⚙️"
        case .monitoring: return "👀"
        case .yourTurn: return "🔔"
        case .prOpen: return "🔀"
        case .prMerged: return "✅"
        case .prClosed: return "🚫"
        case .idle: return "💤"
        case .gone: return "🗑"
        case nil: return "❔"
        }
    }

    /// A state as `BoardSession` carries it, "unknown" included.
    static func state(raw: String) -> String { state(SessionStatus.Kind(rawValue: raw)) }

    /// What a state's mark stands for, for the line under a list that explains the marks used.
    static func meaning(_ kind: SessionStatus.Kind?) -> String {
        switch kind {
        case .working: return "working"
        case .monitoring: return "monitoring"
        case .yourTurn: return "your turn"
        case .prOpen: return "PR open"
        case .prMerged: return "merged"
        case .prClosed: return "PR closed"
        case .idle: return "idle"
        case .gone: return "removed"
        case nil: return "not known"
        }
    }

    /// A column, by its role's raw name.
    static func column(role: String) -> String {
        switch ColumnRole(rawValue: role) {
        case .backlog: return "📥"
        case .agents: return "🤖"
        case .inProgress: return "🔨"
        case .watching: return "🔭"
        case .done: return "🏁"
        case .normal, nil: return "🗂"
        }
    }

    static func queue(_ note: String) -> String { note == TaskItem.needsRepository ? repository : refused }

    static func notice(_ kind: Notice.Kind) -> String {
        switch kind {
        case .sessions: return sessions
        case .pullRequests: return pullRequests
        case .comments: return comment
        case .assigned: return ticket
        case .reminders: return "⏰"
        case .standup: return "🗓"
        case .time: return "⏱"
        case .operator: return "🧭"
        case .test: return "🧪"
        }
    }

    static func waiting(_ kind: AppStore.WaitingItem.Kind) -> String {
        switch kind {
        case .yourTurn: return "🔔"
        case .pullRequest: return pullRequests
        case .reviewRequest: return "🔍"
        case .ticketComment: return comment
        case .repository: return repository
        case .notStarted: return refused
        case .assigned: return ticket
        case .reminder: return "⏰"
        }
    }

    static func command(_ name: String) -> String {
        switch name {
        case "waiting": return "🔔"
        case "tasks": return list
        case "task": return task
        case "sessions": return sessions
        case "status": return mac
        default: return "•"
        }
    }
}

/// A button on one of remote control's messages. Kept with the message it was on
/// (`TelegramInbox.Sent.offers`), so a press names only its place there. The kind is saved by its
/// raw name: one from a newer version still loads, and is refused when pressed.
struct TelegramOffer: Codable, Equatable {
    enum Kind: String, CaseIterable {
        /// Reads: a task's card, a session's last answer.
        case showTask, fullAnswer
        /// Asks before changing: the message that follows has the button that does it.
        case queue, stop
        /// Lists what to pick from: the space's repositories, the board's columns.
        case repositories, columns
        /// A pick, which is the change.
        case repository, move
        case cancel
    }

    var kind: String
    var title: String
    var task: UUID?
    /// A session, by its worktree id.
    var session: String?
    var column: String?
    /// A repository, by the runner's id for it.
    var repo: String?
    /// On the message that asked "are you sure": this press does it.
    var confirmed: Bool?

    init(_ kind: Kind, _ title: String, task: UUID? = nil, session: String? = nil, column: String? = nil,
         repo: String? = nil, confirmed: Bool = false) {
        self.kind = kind.rawValue
        self.title = title
        self.task = task
        self.session = session
        self.column = column
        self.repo = repo
        self.confirmed = confirmed ? true : nil
    }

    var known: Kind? { Kind(rawValue: kind) }

    /// The press itself changes something (or calls it off), so its message is used up by it.
    var changes: Bool {
        switch known {
        case .repository, .move, .cancel: return true
        case .queue, .stop: return confirmed == true
        case .showTask, .fullAnswer, .repositories, .columns, nil: return false
        }
    }

    /// Needs the level that starts and stops work, not only the one that reads.
    var needsWork: Bool {
        switch known {
        case .showTask, .fullAnswer, .cancel: return false
        case .queue, .stop, .repositories, .columns, .repository, .move, nil: return true
        }
    }

    static let cancel = TelegramOffer(.cancel, "\(TelegramMark.cancelled) Cancel")
}

// MARK: What the store answers

extension AppStore {
    /// Kept in the notice history, so what was done away from the Mac can be read at it.
    func keepFromTelegram(_ text: String, task: UUID? = nil, session: String? = nil) {
        let about = task ?? session.flatMap { localSession(worktree: $0)?.task.id }
        keepSentNotice(SentNotice(kind: TelegramRemote.noticeKind, title: "From Telegram",
                                  subtitle: about.flatMap { self.task($0) }.map(label),
                                  body: String(text.prefix(1000)), task: about, session: session))
    }

    /// One of this Mac's own sessions, by its worktree id, and its task.
    func localSession(worktree: String) -> (task: TaskItem, session: AgentSession)? {
        for task in tasks where !task.archived {
            if let session = sessions(of: task).first(where: { $0.worktreeId == worktree && !$0.isRemote }) { return (task, session) }
        }
        return nil
    }

    /// Open tasks in the order a phone wants them: what is under way first, not-started last.
    /// Done only when words were typed, since a search may be for something finished.
    func remoteTasks(matching words: String) -> [BoardTask] {
        let narrowed = !words.trimmingCharacters(in: .whitespaces).isEmpty
        let order = columns.filter { $0.role != .backlog && $0.role != .done } + columns.filter { $0.role == .backlog }
            + (narrowed ? columns.filter { $0.role == .done } : [])
        return order.flatMap { column in
            tasks(in: column.id, project: nil).map { boardTask($0, detailed: false) }
        }
        .filter { TelegramRemote.matches($0, words: words) }
    }

    /// What a card offers besides reading, for a Mac that lets Telegram start and move work.
    func remoteOffers(for task: TaskItem) -> [TelegramOffer] {
        guard TelegramRemote.level.works, !task.archived else { return [] }
        var offers: [TelegramOffer] = []
        if let queue = queueColumn {
            if task.status == queue.id, task.queueNote == TaskItem.needsRepository {
                offers.append(TelegramOffer(.repositories, "\(TelegramMark.repository) Choose Repository…", task: task.id))
            } else if role(of: task.status) == .backlog {
                offers.append(TelegramOffer(.queue, "\(TelegramMark.sessions) Queue for Agents", task: task.id))
            }
        }
        offers.append(TelegramOffer(.columns, "\(TelegramMark.move) Move…", task: task.id))
        return offers
    }

    /// Puts a not-started task in the agents' column, where the queue starts it like any other.
    /// Returns what to say, and whether it was queued.
    func remoteQueue(_ id: UUID) -> (text: String, queued: Bool) {
        guard let task = task(id), !task.archived else { return ("\(TelegramMark.refused) That task is no longer on the board.", false) }
        guard let column = queueColumn else {
            return ("\(TelegramMark.refused) The board has no agents' column, so there is no queue. Add one on the Mac first.", false)
        }
        guard task.status != column.id else { return ("\(TelegramMark.note) “\(label(task))” is already in the agents' queue.", false) }
        // Only work not started yet: a task further along has, or had, someone on it already.
        guard role(of: task.status) == .backlog else {
            return ("\(TelegramMark.refused) Only a task that is not started can be queued; “\(label(task))” is in \(self.column(task.status)?.displayName ?? task.status).", false)
        }
        if let busy = sessions(of: task).first(where: { status(of: $0)?.isBusy == true }) {
            return ("\(TelegramMark.note) Session \(busy.name) is already working on “\(label(task))”.", false)
        }
        operatorMove(id, to: column.id)
        keepFromTelegram("Queued for the agents.", task: id)
        return ("\(TelegramMark.done) Queued “\(label(task))” for the agents.", true)
    }

    /// Where a queued task stands once the queue had its round.
    func remoteQueueReport(_ id: UUID) -> String {
        guard let task = task(id) else { return "\(TelegramMark.refused) The task went away." }
        if let host = task.runOn, host != Machine.id {
            return "\(TelegramMark.mac) It is given to \(hosts[host]?.name ?? "another Mac"): that Mac's queue starts it once the two have synced."
        }
        if let session = (task.sessions ?? []).last(where: { $0.queued == true && Date().timeIntervalSince($0.startedAt) < 600 }) {
            return "🚀 Started \(session.name) in \(session.repoName) (\(Runners.label(of: session)))."
        }
        if task.queueNote == TaskItem.needsRepository { return "\(TelegramMark.repository) It needs a repository before it can start." }
        if let note = task.queueNote { return "\(TelegramMark.refused) Not started: \(note)" }
        guard task.status == queueColumn?.id else { return "\(TelegramMark.note) It is no longer in the queue." }
        return "\(TelegramMark.waiting) It waits its turn: \(queueBusy) of \(agentQueueLimit) agents are busy."
    }

    /// The repositories a queued task can be given: the space's own first, as its card lists them.
    func remoteRepositories(for id: UUID) async -> (text: String, offers: [TelegramOffer]) {
        guard let task = task(id), task.status == queueColumn?.id, task.queueNote == TaskItem.needsRepository else {
            return ("\(TelegramMark.refused) That task is not waiting for a repository.", [])
        }
        let project = project(task.projectId)
        let runner = runner(for: project)
        guard let repos = try? await runner.repos() else { return ("\(TelegramMark.refused) \(runner.label) did not list its repositories.", []) }
        let own = spaceRepos(project, among: repos)
        let others = repos.filter { repo in !own.contains { $0.id == repo.id } }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let listed = Array((own + others).prefix(TelegramRemote.listed))
        guard !listed.isEmpty else { return ("\(TelegramMark.refused) \(runner.label) has no repository to choose from. Add one on the Mac.", []) }
        return ("\(TelegramMark.repository) Which repository is “\(label(task))” about?",
                listed.map { TelegramOffer(.repository, $0.name, task: id, repo: $0.id) } + [.cancel])
    }

    /// Gives a queued task its repository, without starting the queue: the caller runs it and
    /// reports. Returns why not, when the task no longer waits for one or the repository is gone.
    func remoteChoose(repository repoId: String, for id: UUID) async -> String? {
        guard let task = task(id), task.status == queueColumn?.id, task.queueNote == TaskItem.needsRepository else {
            return "\(TelegramMark.refused) That task is not waiting for a repository any more."
        }
        guard let repo = (try? await runner(for: project(task.projectId)).repos())?.first(where: { $0.id == repoId }) else {
            return "\(TelegramMark.refused) That repository is no longer listed on this Mac."
        }
        guard noteQueueRepository(repo.id, for: id) else { return "\(TelegramMark.refused) The task went away." }
        keepFromTelegram("Chose \(repo.name) for the agents' queue.", task: id)
        return nil
    }

    /// The columns a task can be moved to. Not the agents': that one is entered with Queue for
    /// Agents, which checks that the task has not been started.
    func remoteColumns(for id: UUID) -> (text: String, offers: [TelegramOffer]) {
        guard let task = task(id), !task.archived else { return ("\(TelegramMark.refused) That task is no longer on the board.", []) }
        let targets = columns.filter { $0.id != task.status && $0.role != .agents }
        guard !targets.isEmpty else { return ("\(TelegramMark.refused) The board has no other column to move it to.", []) }
        return ("\(TelegramMark.move) Move “\(label(task))” from \(column(task.status)?.displayName ?? task.status) to:",
                targets.map { TelegramOffer(.move, "\(TelegramMark.column(role: $0.role.rawValue)) \($0.displayName)", task: id, column: $0.id) } + [.cancel])
    }

    /// A move like the ones the app makes itself: no status question, nothing sent to the tracker,
    /// no timer started, since nobody is at the Mac to answer or to be working.
    func remoteMove(_ id: UUID, to columnId: String) -> String {
        guard let task = task(id), !task.archived else { return "\(TelegramMark.refused) That task is no longer on the board." }
        guard let target = column(columnId), target.role != .agents else { return "\(TelegramMark.refused) That column is no longer there." }
        guard task.status != target.id else { return "\(TelegramMark.note) “\(label(task))” is already in \(target.displayName)." }
        let from = column(task.status)?.displayName ?? task.status
        operatorMove(id, to: target.id)
        keepFromTelegram("Moved from \(from) to \(target.displayName).", task: id)
        return "\(TelegramMark.done) Moved “\(label(task))” from \(from) to \(target.displayName).\n\(TelegramMark.note) Nothing was sent to the ticket and no timer was started."
    }

    /// Stops a session's agent, keeping its conversation and its worktree.
    func remoteStop(worktree: String) async -> String {
        guard let (task, session) = localSession(worktree: worktree) else { return "\(TelegramMark.refused) That session is no longer on this Mac's board." }
        guard Runners.of(session)?.capabilities.contains(.stop) == true else {
            return "\(TelegramMark.refused) \(Runners.label(of: session)) cannot stop a session from here. Stop it on the Mac."
        }
        if let refused = await stop(session) { return "\(TelegramMark.refused) Not stopped: \(refused)" }
        keepFromTelegram("Stopped \(session.name).", task: task.id, session: worktree)
        return "\(TelegramMark.stopped) Stopped \(session.name). Its conversation and its worktree are kept."
    }

    /// This Mac in a few lines: what remote control can count on right now.
    func remoteStatus() -> String {
        let here = tasks.filter { !$0.archived }.flatMap { $0.sessions ?? [] }.filter { !$0.isRemote }
        let kinds = here.compactMap { status(of: $0)?.kind }
        func count(_ wanted: SessionStatus.Kind...) -> Int { kinds.filter(wanted.contains).count }
        var lines = ["\(TelegramMark.mac) \(machineName) · TaskDeck \(AppVersion.current)",
                     "\(TelegramMark.remote) Remote control: \(TelegramRemote.level.label)", ""]
        if sessionStatuses == nil {
            lines.append("\(TelegramMark.sessions) Sessions here: the runners have not answered yet.")
        } else {
            lines += ["\(TelegramMark.sessions) Sessions here",
                      "\(TelegramMark.state(.working)) \(count(.working, .monitoring)) working",
                      "\(TelegramMark.state(.yourTurn)) \(count(.yourTurn)) waiting for you",
                      "\(TelegramMark.state(.idle)) \(count(.idle, .prOpen)) stopped"]
        }
        lines.append("")
        if queueColumn != nil {
            lines.append("\(TelegramMark.column(role: ColumnRole.agents.rawValue)) Agent queue: \(queueWaiting.count) waiting, \(queueBusy) of \(agentQueueLimit) agents busy")
        }
        lines.append("\(TelegramMark.state(.yourTurn)) Waiting for you: \(uncleared.count) (/waiting)")
        switch keepAwake {
        case .awake(let reason): lines.append("☕️ Kept awake: \(reason).")
        case .refused: lines.append("😴 macOS refused to keep this Mac awake: it may fall asleep, and then answers nothing.")
        case .idle: lines.append("😴 Not kept awake: this Mac may fall asleep when left alone, and then answers nothing (Settings, General).")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: What the bot sends

extension TelegramBot {
    func sendTasks(matching words: String, token: String) async {
        guard let store else { return }
        let all = store.remoteTasks(matching: words)
        let shown = Array(all.prefix(TelegramRemote.listed))
        let offers = shown.enumerated().map { index, task in
            TelegramOffer(.showTask, task.ref.isEmpty ? "\(index + 1)" : "\(index + 1). \(task.ref)", task: task.id)
        }
        await post(TelegramRemote.listing(shown, total: all.count, words: words, mac: macName), offers: offers, perRow: 3, token: token)
    }

    /// `/task`: a ticket reference first, as the board command reads one, then words.
    func sendTask(named words: String, token: String) async {
        guard let store else { return }
        let words = words.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else {
            await post("\(TelegramMark.note) Send /task with a ticket reference or words from the title, such as /task 1234 or /task login.", token: token)
            return
        }
        if case .one(let task) = BoardMatch.task(words, in: store.tasks.filter { !$0.archived }) {
            return await sendCard(task.id, token: token)
        }
        let found = store.remoteTasks(matching: words)
        if found.count == 1 { return await sendCard(found[0].id, token: token) }
        await sendTasks(matching: words, token: token)
    }

    /// The task, then each of this Mac's sessions in a message of its own, so a reply to it is
    /// that session's next message.
    func sendCard(_ id: UUID, token: String) async {
        guard let store, let task = store.task(id), !task.archived else {
            await post("\(TelegramMark.refused) That task is no longer on the board.", token: token)
            return
        }
        // The runners are asked again, since the last look may be a minute old; not GitHub, which
        // the session loop asks at its own pace.
        await store.refreshSessionStatuses()
        await post(TelegramRemote.card(store.boardTask(task, detailed: true)), offers: store.remoteOffers(for: task), token: token)
        let here = store.sessions(of: task).filter { !$0.isRemote && $0.worktreeId != nil && store.status(of: $0)?.kind != .gone }
        for session in here.suffix(5) { await sendSession(session, token: token) }
    }

    private func sendSession(_ session: AgentSession, token: String) async {
        guard let store, let worktree = session.worktreeId else { return }
        let status = store.status(of: session)
        let runner = Runners.of(session)
        let takes = status.map { store.canReply(to: session, status: $0) } ?? false
        var offers: [TelegramOffer] = []
        if let message = status?.lastMessage, !message.isEmpty { offers.append(TelegramOffer(.fullAnswer, "\(TelegramMark.answer) Full Answer", session: worktree)) }
        if TelegramRemote.level.works, status?.isBusy == true, runner?.capabilities.contains(.stop) == true {
            offers.append(TelegramOffer(.stop, "\(TelegramMark.stopped) Stop Session", session: worktree))
        }
        let text = TelegramRemote.sessionText(
            mark: TelegramMark.state(status?.kind), name: session.name, state: status?.label ?? "Not known", note: status?.summary ?? status?.tool.map { "Running \($0)." },
            takesReply: takes,
            why: TelegramRemote.whyNoReply(messages: runner?.capabilities.contains(.message) == true, status: status))
        await post(text, offers: offers, perRow: 2, reply: takes ? worktree : nil, token: token)
    }

    func sendSessions(token: String) async {
        guard let store else { return }
        await store.refreshSessionStatuses()
        let rank: [SessionStatus.Kind: Int] = [.yourTurn: 0, .working: 1, .monitoring: 2, .prOpen: 3, .idle: 4]
        var rows: [(rank: Int, task: TaskItem, session: AgentSession, status: SessionStatus)] = []
        var elsewhere = 0
        for task in store.tasks where !task.archived {
            for session in store.sessions(of: task) {
                if session.isRemote { elsewhere += 1; continue }
                guard let status = store.status(of: session), let place = rank[status.kind] else { continue }
                rows.append((place, task, session, status))
            }
        }
        rows.sort { $0.rank != $1.rank ? $0.rank < $1.rank : $0.session.startedAt > $1.session.startedAt }
        let other = elsewhere == 0 ? "" : "\n\n\(TelegramMark.mac) \(elsewhere) more on your other Macs: ask their bots."
        guard !rows.isEmpty else {
            await post("\(TelegramMark.sessions) No session on \(macName)." + other, token: token)
            return
        }
        let shown = Array(rows.prefix(TelegramRemote.listed))
        var lines = ["\(TelegramMark.sessions) Sessions on \(macName) (\(rows.count))"]
        for (index, row) in shown.enumerated() {
            lines.append("")
            lines.append("\(TelegramMark.state(row.status.kind)) \(index + 1). \(row.session.name) — \(row.status.label)")
            lines.append("      \(TelegramMark.task) \(TelegramRemote.clip(store.label(row.task), to: 64))")
            if row.status.kind == .yourTurn, let summary = row.status.summary {
                lines.append("      \(TelegramMark.comment) \(TelegramRemote.clip(summary, to: 140))")
            }
        }
        if rows.count > shown.count { lines += ["", "\(TelegramMark.more) \(rows.count - shown.count) more."] }
        let offers = shown.enumerated().map { index, row in
            TelegramOffer(.showTask, "\(index + 1). \(row.session.name)", task: row.task.id)
        }
        await post(lines.joined(separator: "\n") + other, offers: offers, perRow: 2, token: token)
    }

    func sendStatus(token: String) async {
        guard let store else { return }
        await store.refreshSessionStatuses()
        await post(store.remoteStatus(), token: token)
    }

    /// Does what a pressed button offers. The level and the button's age were checked already;
    /// whether it still makes sense is checked by what does it.
    func perform(_ offer: TelegramOffer, token: String) async {
        guard let store, let kind = offer.known else { return }
        switch kind {
        case .cancel:
            await post("\(TelegramMark.cancelled) Cancelled.", token: token)

        case .showTask:
            if let task = offer.task { await sendCard(task, token: token) }

        case .fullAnswer:
            guard let worktree = offer.session, let (_, session) = store.localSession(worktree: worktree) else {
                await post("\(TelegramMark.refused) That session is no longer on this Mac's board.", token: token)
                return
            }
            await store.refreshSessionStatuses()
            let status = store.status(of: session)
            let whole = [status?.lastMessage, status?.ask].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
            guard !whole.isEmpty else {
                await post("\(TelegramMark.note) \(session.name) has no answer to show.", token: token)
                return
            }
            let takes = status.map { store.canReply(to: session, status: $0) } ?? false
            let pieces = TelegramRemote.pieces("\(TelegramMark.answer) \(session.name)\n\n\(whole)")
            for (index, piece) in pieces.enumerated() {
                // The last piece is the one a reply answers, as the end of the answer is what is answered.
                await post(piece, reply: takes && index == pieces.count - 1 ? worktree : nil, token: token)
            }

        case .queue:
            guard let task = offer.task else { return }
            guard offer.confirmed == true else {
                guard let found = store.task(task), !found.archived else {
                    await post("\(TelegramMark.refused) That task is no longer on the board.", token: token)
                    return
                }
                let runner = store.runner(for: store.project(found.projectId))
                await post("\(TelegramMark.question) Queue “\(store.label(found))” for the agents?\n\(TelegramMark.note) A session starts in \(runner.label) with nobody at the Mac.",
                           offers: [TelegramOffer(.queue, "\(TelegramMark.done) Queue It", task: task, confirmed: true), .cancel], perRow: 2, token: token)
                return
            }
            let (text, queued) = store.remoteQueue(task)
            await post(text, token: token)
            guard queued else { return }
            // The queue reads the ticket and starts the agent, which can take a while: the chat
            // is read on meanwhile, and the outcome follows in a message of its own.
            Task { [weak self] in
                await store.runAgentQueue()
                await self?.reportQueued(task, token: token)
            }

        case .repositories:
            guard let task = offer.task else { return }
            let (text, offers) = await store.remoteRepositories(for: task)
            await post(text, offers: offers, perRow: 2, token: token)

        case .repository:
            guard let task = offer.task, let repo = offer.repo else { return }
            if let refused = await store.remoteChoose(repository: repo, for: task) {
                await post(refused, token: token)
                return
            }
            await post("\(TelegramMark.done) Chosen: \(offer.title).", token: token)
            Task { [weak self] in
                await store.runAgentQueue()
                await self?.reportQueued(task, token: token)
            }

        case .columns:
            guard let task = offer.task else { return }
            let (text, offers) = store.remoteColumns(for: task)
            await post(text, offers: offers, perRow: 2, token: token)

        case .move:
            guard let task = offer.task, let column = offer.column else { return }
            await post(store.remoteMove(task, to: column), token: token)

        case .stop:
            guard let worktree = offer.session else { return }
            guard offer.confirmed == true else {
                guard let (task, session) = store.localSession(worktree: worktree) else {
                    await post("\(TelegramMark.refused) That session is no longer on this Mac's board.", token: token)
                    return
                }
                await post("\(TelegramMark.question) Stop \(session.name), working on “\(store.label(task))”?\n\(TelegramMark.note) The agent stops where it is; its conversation and worktree are kept.",
                           offers: [TelegramOffer(.stop, "\(TelegramMark.stopped) Stop It", session: worktree, confirmed: true), .cancel], perRow: 2, token: token)
                return
            }
            await post(await store.remoteStop(worktree: worktree), token: token)
        }
    }

    /// What became of a task after the queue's round, with the repositories to pick from when
    /// that is what it waits for.
    private func reportQueued(_ id: UUID, token: String) async {
        guard let store else { return }
        if store.task(id)?.queueNote == TaskItem.needsRepository, TelegramRemote.level.works {
            let (text, offers) = await store.remoteRepositories(for: id)
            await post(text, offers: offers, perRow: 2, token: token)
        } else {
            await post(store.remoteQueueReport(id), token: token)
        }
    }
}
