import SwiftUI

/// The bell's popup: everything waiting for the user and the operator's notices, in one list, each
/// row with the actions its banner had, under one button as on the banner. What was answered,
/// cleared or only told is in the Inbox (`NotificationsInbox`), so a missed banner can still be
/// read. Opening a row never clears it: that takes its cross, Clear All, or dealing with the thing
/// itself.
struct WaitingList: View {
    @Environment(AppStore.self) private var store
    /// Closes the popup, which would stay in front of what a row opens.
    let close: () -> Void
    let showAll: () -> Void

    var body: some View {
        let items = store.waitingItems
        let asking = store.operatorState.notices.reversed().filter(\.open)
        PopupList(title: "Waiting for you") {
            if !items.isEmpty || !asking.isEmpty {
                Button("Clear All") {
                    store.clearWaiting(items.map(\.id))
                    for notice in asking { store.settleOperatorNotice(notice.id, answer: nil) }
                }
                .buttonStyle(.borderless).font(.callout)
                .help("Take everything off this list. Each item comes back if it happens again; the operator is not told.")
            }
            ShowAll(loading: false, help: "Open the Inbox, with earlier notifications too (⇧⌘N)", action: showAll)
        } rows: {
            if items.isEmpty && asking.isEmpty {
                Text("Nothing is waiting for you.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(asking) { notice in
                OperatorNoticeRow(notice: notice, close: close)
                Divider()
            }
            ForEach(items) { item in
                WaitingRow(item: item, close: close)
                Divider()
            }
        }
    }
}

/// The layout every row of the toolbar's popups and of the Inbox shares: an icon, the text (a
/// click opens the thing), its actions, and a cross to take it off the list. In a popup the
/// actions go under the text, and only the heading makes room for the cross; in the Inbox both
/// go at the end of the line.
struct InboxRow<Heading: View, Text_: View, Actions: View>: View {
    @Environment(\.wideRows) private var wide
    let icon: String
    let color: Color
    let clearHelp: String?
    /// A checkbox in the icon's place.
    var ticked: Binding<Bool>?
    let onOpen: () -> Void
    let onClear: () -> Void
    @ViewBuilder let heading: Heading
    @ViewBuilder let text: Text_
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if let ticked {
                Toggle("Select", isOn: ticked).labelsHidden().frame(width: 18)
            } else {
                RowIcon(name: icon).foregroundStyle(color).frame(width: 18).padding(.top, 1)
            }
            if wide {
                opener
                actions
                // Its room is kept without one, so the actions of all rows line up.
                ZStack { cross }.frame(width: 20)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    opener
                    actions
                }
                .overlay(alignment: .topTrailing) { cross }
            }
        }
        .padding(.vertical, wide ? 4 : 7)
    }

    private var opener: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: wide ? 3 : 1) {
                heading.padding(.trailing, clearHelp == nil || wide ? 0 : 24)
                text
            }
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var cross: some View {
        if let clearHelp {
            Button(action: onClear) {
                Image(systemName: "xmark").font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 18, alignment: .trailing).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(clearHelp)
        }
    }
}

/// What a notification said first, and when.
private struct NoticeHeading: View {
    let title: String
    let at: Date

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).lineLimit(1)
            Spacer(minLength: 4)
            Text(at, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Something a row offers to do.
struct RowAction {
    let title: String
    let run: () -> Void

    init(_ title: String, run: @escaping () -> Void) {
        self.title = title
        self.run = run
    }
}

/// What a row offers, the way a macOS banner shows it: a single action is the button itself,
/// several go under one "Options" menu, so a row stays the same height whatever it offers.
/// Each inner list is a section of that menu.
struct RowActions: View {
    @Environment(\.wideRows) private var wide
    private let sections: [[RowAction]]

    init(_ sections: [[RowAction]]) {
        self.sections = sections.filter { !$0.isEmpty }
    }

    var body: some View {
        let all = sections.flatMap { $0 }
        if let only = all.first {
            Group {
                if all.count == 1 {
                    Button(action: only.run) { RowPill(title: only.title, opensMenu: false) }
                } else {
                    Menu {
                        ForEach(sections.indices, id: \.self) { section in
                            if section > 0 { Divider() }
                            ForEach(sections[section].indices, id: \.self) { index in
                                Button(sections[section][index].title, action: sections[section][index].run)
                            }
                        }
                    } label: {
                        RowPill(title: "Options", opensMenu: true)
                    }
                    .menuStyle(.button).menuIndicator(.hidden)
                }
            }
            .buttonStyle(.plain)
            .fixedSize()
            .frame(maxWidth: wide ? nil : .infinity, alignment: .trailing)
        }
    }
}

/// The grey capsule of a banner's button, a little darker under the pointer.
private struct RowPill: View {
    let title: String
    let opensMenu: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
            if opensMenu { Image(systemName: "chevron.down").font(.caption2.weight(.semibold)) }
        }
        .font(.callout)
        .padding(.horizontal, 10).padding(.vertical, 3)
        .background(Color.primary.opacity(hovering ? 0.14 : 0.08), in: Capsule())
        .contentShape(Capsule())
        .onHover { hovering = $0 }
    }
}

/// A text field for an answer, under a row whose Reply was pressed.
struct ReplyField: View {
    @Environment(\.wideRows) private var wide
    let placeholder: String
    @Binding var text: String
    let send: (String) -> Void
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            TextField(placeholder, text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder).font(.caption).lineLimit(1...4)
                .onSubmit(go)
            Button("Send", action: go).controlSize(.small)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", action: cancel).controlSize(.small).tint(nil)
        }
        .frame(width: wide ? 360 : nil)
    }

    private func go() {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        send(words)
    }
}

/// Something waiting for the user: a session's turn, a pull request, a ticket's comment, a
/// reminder, a task the queue could not start, a ticket assigned to them, a review asked of them.
struct WaitingRow: View {
    @Environment(AppStore.self) private var store
    let item: AppStore.WaitingItem
    var close: () -> Void = {}
    @State private var replying = false
    /// Writing to a pull request's session, at work or not; `replying` answers one that stopped.
    @State private var writing = false
    @State private var text = ""

    var body: some View {
        InboxRow(icon: icon, color: color, clearHelp: "Clear this one. It comes back if it happens again.",
                onOpen: { close(); store.openWaiting(item) }, onClear: { store.clearWaiting([item.id]) }) {
            if let name {
                Text(name).lineLimit(1)
            } else {
                Text(item.detail).lineLimit(2)
            }
        } text: {
            VStack(alignment: .leading, spacing: 1) {
                if name != nil {
                    Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if let note = item.note {
                    Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            .help(item.note.map { "\(item.detail)\n\($0)" } ?? item.detail)
        } actions: {
            if replying, let worktree = item.session?.worktreeId {
                ReplyField(placeholder: "Your answer to \(item.session?.name ?? "the session")", text: $text,
                           send: { store.reply($0, toSession: worktree); replying = false; text = "" },
                           cancel: { replying = false })
            } else if writing, let task = item.task, let pr = pullRequest {
                SessionMessageField(pr: pr, task: task) { writing = false }
            } else {
                actions
            }
        }
    }

    /// The task or ticket it is about; without one, its detail is the heading.
    private var name: String? {
        item.task.map { "\($0.displayRef) \($0.title)".trimmingCharacters(in: .whitespaces) } ?? item.title
    }

    private var actions: RowActions {
        switch item.kind {
        case .yourTurn:
            return RowActions([canReply ? [RowAction("Reply…") { replying = true }] : [],
                               [RowAction("Open Session") { open(.session) }]])
        case .pullRequest:
            let asking = asks.map { ask in
                RowAction(ask.button) {
                    if let task = item.task, let pr = pullRequest { store.ask(ask, pullRequest: pr.id, task: task.id) }
                }
            }
            let write = canWrite ? [RowAction(SessionMessageField.button) { writing = true }] : []
            let session = item.session == nil ? [] : [RowAction("Open Session") { open(.session) }]
            return RowActions([asking + write, session + [RowAction("Open Pull Request") { open(.link) }]])
        case .ticketComment:
            guard let task = item.task else { return RowActions([]) }
            let ask = store.sessionForTicket(task) == nil ? []
                : [RowAction(TicketCommentAsk.button) { store.askAboutComment(task: task.id) }]
            var opens = [RowAction("Open Comments") { open(.comments) }]
            if item.link != nil { opens.append(RowAction("Open Ticket") { open(.link) }) }
            return RowActions([ask, opens])
        case .reminder:
            return RowActions([[RowAction("In an Hour") { snooze(.hour) }, RowAction("Tomorrow") { snooze(.tomorrow) }],
                               [RowAction("Open Task") { open(.task) }]])
        case .repository, .notStarted:
            return RowActions([[RowAction("Show on Board") { open(.board) }, RowAction("Open Task") { open(.task) }]])
        case .assigned:
            return RowActions([[RowAction("Add to Board…") { open(.assigned) }]])
        case .reviewRequest:
            var review: [RowAction] = []
            if Runners.anyAvailable, let link = item.link {
                review.append(RowAction("Start Review") { close(); Task { await store.startReviewNow(link.absoluteString, show: true) } })
                review.append(RowAction(CodeReview.optionsButton) { close(); store.openReview = link.absoluteString })
            }
            return RowActions([review, [RowAction("Open Pull Request") { open(.link) }]])
        }
    }

    private func open(_ target: NoticeTarget) {
        close()
        store.open(target, item.click { _ in false })
    }

    /// A session of this Mac stopped where typed text is an answer, not a pick among choices.
    private var canReply: Bool {
        guard let session = item.session, !session.isRemote, let status = store.status(of: session) else { return false }
        return store.canReply(to: session, status: status)
    }

    private var pullRequest: TaskPullRequest? {
        item.task?.pullRequestList.first { AppStore.pullRequestPrefix + $0.id == item.id }
    }

    /// What its session can be asked, when there is a session on this Mac to ask.
    private var asks: [PullRequestAsk] {
        guard let task = item.task, let pr = pullRequest, store.sessionToAsk(about: pr, task: task) != nil else { return [] }
        return PullRequestAsk.fitting(pr)
    }

    private var canWrite: Bool {
        guard let task = item.task, let pr = pullRequest, pr.isOpen else { return false }
        return store.sessionToAsk(about: pr, task: task) != nil
    }

    private func snooze(_ snooze: Notifier.Snooze) {
        guard let task = item.task,
              let id = UUID(uuidString: String(item.id.dropFirst(AppStore.reminderPrefix.count))) else { return }
        store.answerReminder(task: task.id, id: id, snooze: snooze)
    }

    private var icon: String {
        switch item.kind {
        case .yourTurn: return "bubble.left.fill"
        case .pullRequest: return PullRequestIcon.name
        case .ticketComment: return "text.bubble"
        case .repository: return "questionmark.folder"
        case .notStarted: return "exclamationmark.triangle.fill"
        case .assigned: return "tray.and.arrow.down"
        case .reviewRequest: return "eye"
        case .reminder: return "bell.fill"
        }
    }

    private var color: Color {
        switch item.kind {
        case .yourTurn, .repository, .reminder, .pullRequest, .ticketComment, .reviewRequest: return .orange
        case .notStarted: return .red
        case .assigned: return .secondary
        }
    }
}

/// One of the operator's notices, with its banner's buttons: the answers it offered, a reply
/// of one's own, and what it points at.
struct OperatorNoticeRow: View {
    @Environment(AppStore.self) private var store
    let notice: OperatorNoticeRecord
    var close: () -> Void = {}
    @State private var replying = false
    @State private var text = ""

    var body: some View {
        InboxRow(icon: icon, color: notice.open ? .orange : .secondary,
                clearHelp: notice.open ? "Clear this one without answering. The operator is not told." : nil,
                onOpen: openIt, onClear: { store.settleOperatorNotice(notice.id, answer: nil) }) {
            NoticeHeading(title: notice.title, at: notice.at)
        } text: {
            VStack(alignment: .leading, spacing: 1) {
                if let subtitle = notice.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(notice.body).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let answer = notice.answer {
                    Label("You answered: \(answer)", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.green).lineLimit(3)
                } else if notice.dismissed == true {
                    Text("Not answered").font(.caption).foregroundStyle(.secondary)
                }
            }
        } actions: {
            if replying {
                ReplyField(placeholder: "Your answer to the operator", text: $text,
                           send: { words in
                               if let buttons = notice.buttons { store.answerOperatorNotice(.reply, buttons, text: words) }
                               replying = false
                               text = ""
                           },
                           cancel: { replying = false })
            } else {
                actions
            }
        }
    }

    /// In the order of the banner's own Options: its answers, a reply, then what it points at.
    private var actions: RowActions {
        var answers: [RowAction] = []
        var reply: [RowAction] = []
        if notice.answer == nil {
            answers = (notice.choices ?? []).map { choice in
                RowAction(choice) {
                    if let buttons = notice.buttons { store.pickOperatorChoice(choice, question: notice.body, buttons) }
                }
            }
            reply = [RowAction("Reply to Operator…") { replying = true }]
        }
        var opens: [RowAction] = []
        if let session {
            // Another Mac's opens in a terminal here, over SSH, so the row says where it runs.
            let place = session.isRemote ? " on \(store.hostName(session.host))" : ""
            opens.append(RowAction("Open Session" + place) { act(.openSession) })
        }
        if notice.task != nil { opens.append(RowAction("Open Task") { act(.openTask) }) }
        if notice.link != nil {
            opens.append(RowAction(notice.notice == .escalate ? "Open Ticket" : "Open Pull Request") { act(.openLink) })
        }
        return RowActions([answers, reply, opens])
    }

    /// The session it is about now: one started since counts, and so does one that got a new id.
    private var session: AgentSession? {
        store.noticeSession(named: notice.session, task: notice.task, link: notice.link)
    }

    private func openIt() {
        close()
        store.openNotice(NoticeClick(targets: notice.notice?.opens ?? NoticeTarget.usual, task: notice.task,
                                     session: session?.worktreeId, link: notice.link, space: notice.space))
    }

    private var icon: String {
        switch notice.notice {
        case .escalate: return "steeringwheel"
        case .mergeable: return "checkmark.seal"
        case .failed: return "xmark.octagon"
        case .answered: return "arrowshape.turn.up.left"
        case nil: return "steeringwheel"
        }
    }

    private func act(_ action: Notifier.OperatorAction) {
        guard let buttons = notice.buttons else { return }
        close()
        store.answerOperatorNotice(action, buttons, text: nil)
    }
}

/// A notification this Mac sent, as its banner read. It only opens what it was about: what else
/// the banner offered may be out of date by now, and is among what waits while it still holds.
struct SentNoticeRow: View {
    @Environment(AppStore.self) private var store
    let notice: SentNotice

    var body: some View {
        let opens = self.opens
        InboxRow(icon: icon, color: .secondary, clearHelp: nil, onOpen: { opens.first?.run() }, onClear: {}) {
            NoticeHeading(title: notice.title, at: notice.at)
        } text: {
            VStack(alignment: .leading, spacing: 1) {
                if let subtitle = notice.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(notice.body).font(.caption).foregroundStyle(.secondary).lineLimit(4)
            }
            .help(notice.body)
        } actions: {
            RowActions([opens])
        }
    }

    /// What it can still open, first what a click on the banner opened.
    private var opens: [RowAction] {
        let click = notice.click
        let others = [NoticeTarget.session, .link, .task].filter { target in
            !click.targets.contains(target)
                // Its details, on another tab.
                && !(target == .task && (click.targets.contains(.comments) || click.targets.contains(.time)))
        }
        return (click.targets + others).filter { store.canOpen($0, click) }.map { target in
            RowAction(title(of: target)) { store.open(target, click) }
        }
    }

    private func title(of target: NoticeTarget) -> String {
        switch target {
        case .standup: return "Open Standup"
        case .session: return "Open Session"
        case .link: return notice.link?.pathComponents.contains("pull") == true ? "Open Pull Request" : "Open Ticket"
        case .task: return "Open Task"
        case .comments: return "Open Comments"
        case .time: return "Open Tracked Time"
        case .board: return "Show on Board"
        case .operator: return "Open Operator"
        case .assigned: return "Open Assigned Tickets"
        case .notifications: return "Show Waiting"
        case .reviews: return "Show Reviews"
        case .unlogged: return "Log Time…"
        }
    }

    private var icon: String {
        // Not a notification: something done from the phone, kept in the same list.
        if notice.kind == TelegramRemote.noticeKind { return "paperplane" }
        switch Notice.Kind(rawValue: notice.kind) {
        case .sessions: return "bubble.left"
        case .pullRequests: return PullRequestIcon.name
        case .comments: return "text.bubble"
        case .assigned: return "tray.and.arrow.down"
        case .reminders: return "bell"
        case .standup: return "person.3"
        case .time: return "clock"
        case .operator: return "steeringwheel"
        case .test, nil: return "bell"
        }
    }
}
