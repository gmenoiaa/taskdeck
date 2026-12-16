import SwiftUI

/// The bell's list: everything waiting for the user and the operator's notices, in one list,
/// each row with the actions its banner had, under one button as on the banner. The operator's
/// notices stay after they are answered or cleared, under "Earlier notifications", with every other
/// notification this Mac sent, so a missed banner can still be read. Opening a row never clears it:
/// that takes its cross, Clear all, or dealing with the thing itself.
struct WaitingList: View {
    @Environment(AppStore.self) private var store
    let open: (AppStore.WaitingItem) -> Void
    @State private var showEarlier = false
    /// How many earlier ones are drawn: all of them at once would slow the list down.
    @State private var earlierShown = Self.earlierStep
    private static let earlierStep = 30
    @State private var height: CGFloat = 0

    var body: some View {
        let items = store.waitingItems
        let notices = Array(store.operatorState.notices.reversed())
        let asking = notices.filter(\.open)
        let earlier = EarlierNotice.merged(store.operatorState.notices, store.noticeHistory)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Waiting for you").font(.headline)
                Spacer()
                if !items.isEmpty || !asking.isEmpty {
                    Button("Clear all") {
                        store.clearWaiting(items.map(\.id))
                        for notice in asking { store.settleOperatorNotice(notice.id, answer: nil) }
                    }
                    .buttonStyle(.borderless).font(.callout)
                    .help("Take everything off this list. Each item comes back if it happens again; the operator is not told.")
                }
            }
            if items.isEmpty && asking.isEmpty {
                Text("Nothing is waiting for you.").font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(asking) { notice in
                        OperatorNoticeRow(notice: notice)
                        Divider()
                    }
                    ForEach(items) { item in
                        WaitingRow(item: item, open: open)
                        Divider()
                    }
                    if !earlier.isEmpty {
                        Button {
                            showEarlier.toggle()
                            earlierShown = Self.earlierStep
                        } label: {
                            Label("Earlier notifications",
                                  systemImage: showEarlier ? "chevron.down" : "chevron.right")
                                .font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 6)
                        if showEarlier {
                            let shown = earlier.prefix(earlierShown)
                            ForEach(shown) { notice in
                                switch notice {
                                case .fromOperator(let record): OperatorNoticeRow(notice: record)
                                case .sent(let sent): SentNoticeRow(notice: sent)
                                }
                                if notice.id != shown.last?.id { Divider() }
                            }
                            if earlier.count > shown.count {
                                Button("Show Older") { earlierShown += Self.earlierStep }
                                    .buttonStyle(.borderless).font(.caption)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                        }
                    }
                }
                .background(GeometryReader { Color.clear.preference(key: ContentHeight.self, value: $0.size.height) })
            }
            .onPreferenceChange(ContentHeight.self) { height = $0 }
            // A scroll view has no height of its own in a popover: it takes its content's, up to a limit.
            .frame(height: min(460, height))
        }
        .padding(14)
        .frame(width: 360)
    }

    private struct ContentHeight: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }
}

/// The layout every row of the bell's list shares: an icon, the text (a click opens the
/// thing), its actions under it, and a cross to take it off the list. Only the heading makes
/// room for the cross: the rest runs to the edge of the list.
private struct BellRow<Heading: View, Text_: View, Actions: View>: View {
    let icon: String
    let color: Color
    let clearHelp: String?
    let onOpen: () -> Void
    let onClear: () -> Void
    @ViewBuilder let heading: Heading
    @ViewBuilder let text: Text_
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 18).padding(.top, 1)
            VStack(alignment: .leading, spacing: 5) {
                Button(action: onOpen) {
                    VStack(alignment: .leading, spacing: 1) {
                        heading.padding(.trailing, clearHelp == nil ? 0 : 24)
                        text
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                actions
            }
            .overlay(alignment: .topTrailing) {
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
        .padding(.vertical, 7)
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
private struct RowAction {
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
private struct RowActions: View {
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
            .frame(maxWidth: .infinity, alignment: .trailing)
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
private struct ReplyField: View {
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
    }

    private func go() {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        send(words)
    }
}

/// Something waiting for the user: a session's turn, a pull request, a reminder, a task the
/// queue could not start, a ticket assigned to them, a review asked of them.
private struct WaitingRow: View {
    @Environment(AppStore.self) private var store
    let item: AppStore.WaitingItem
    let open: (AppStore.WaitingItem) -> Void
    @State private var replying = false
    @State private var text = ""

    var body: some View {
        BellRow(icon: icon, color: color, clearHelp: "Clear this one. It comes back if it happens again.",
                onOpen: { open(item) }, onClear: { store.clearWaiting([item.id]) }) {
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
                               [RowAction("Open Session") { open(item) }]])
        case .pullRequest:
            let asking = asks.map { ask in
                RowAction(ask.button) {
                    if let task = item.task, let pr = pullRequest { store.ask(ask, pullRequest: pr.id, task: task.id) }
                }
            }
            return RowActions([asking, [RowAction("Open Pull Request") { open(item) }]])
        case .reminder:
            return RowActions([[RowAction("In an Hour") { snooze(.hour) }, RowAction("Tomorrow") { snooze(.tomorrow) }],
                               [RowAction("Open Task") { open(item) }]])
        case .repository, .notStarted:
            return RowActions([[RowAction("Open Task") { if let task = item.task { store.openTask = task.id } },
                                RowAction("Show on Board") { open(item) }]])
        case .assigned:
            return RowActions([[RowAction("Add to Board…") { open(item) }]])
        case .reviewRequest:
            var review: [RowAction] = []
            if Runners.anyAvailable, let link = item.link {
                review.append(RowAction("Start Review…") { store.openReview = link.absoluteString })
            }
            return RowActions([review, [RowAction("Open Pull Request") { open(item) }]])
        }
    }

    /// A session of this Mac stopped where typed text is an answer, not a pick among choices.
    private var canReply: Bool {
        guard let session = item.session, !session.isRemote, let status = store.status(of: session) else { return false }
        return store.canReply(to: session, status: status)
    }

    private var pullRequest: TaskPullRequest? {
        item.task?.pullRequestList.first { "pr-\($0.id)" == item.id }
    }

    /// What its session can be asked, when there is a session on this Mac to ask.
    private var asks: [PullRequestAsk] {
        guard let task = item.task, let pr = pullRequest, store.sessionToAsk(about: pr, task: task) != nil else { return [] }
        return PullRequestAsk.fitting(pr)
    }

    private func snooze(_ snooze: Notifier.Snooze) {
        guard let task = item.task,
              let id = UUID(uuidString: String(item.id.dropFirst(AppStore.reminderPrefix.count))) else { return }
        store.answerReminder(task: task.id, id: id, snooze: snooze)
    }

    private var icon: String {
        switch item.kind {
        case .yourTurn: return "bubble.left.fill"
        case .pullRequest: return "arrow.triangle.pull"
        case .repository: return "questionmark.folder"
        case .notStarted: return "exclamationmark.triangle.fill"
        case .assigned: return "tray.and.arrow.down"
        case .reviewRequest: return "eye"
        case .reminder: return "bell.fill"
        }
    }

    private var color: Color {
        switch item.kind {
        case .yourTurn, .repository, .reminder, .pullRequest, .reviewRequest: return .orange
        case .notStarted: return .red
        case .assigned: return .secondary
        }
    }
}

/// One of the operator's notices, with its banner's buttons: the answers it offered, a reply
/// of one's own, and what it points at.
private struct OperatorNoticeRow: View {
    @Environment(AppStore.self) private var store
    let notice: OperatorNoticeRecord
    @State private var replying = false
    @State private var text = ""

    var body: some View {
        BellRow(icon: icon, color: notice.open ? .orange : .secondary,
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
        if let session = store.noticeSession(named: notice.session, task: notice.task, link: notice.link) {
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

    private func openIt() {
        if notice.task != nil { act(.openTask) } else if notice.link != nil { act(.openLink) } else { act(.openOperator) }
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
        store.answerOperatorNotice(action, buttons, text: nil)
    }
}

/// A notification this Mac sent, as its banner read. It only opens what it was about: what else
/// the banner offered may be out of date by now, and is in the list above while it still holds.
private struct SentNoticeRow: View {
    @Environment(AppStore.self) private var store
    let notice: SentNotice

    var body: some View {
        let opens = self.opens
        BellRow(icon: icon, color: .secondary, clearHelp: nil, onOpen: { opens.first?.run() }, onClear: {}) {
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

    /// What it can still open, what a click on the banner opened first.
    private var opens: [RowAction] {
        var all: [RowAction] = []
        if let space = notice.standup, store.project(space) != nil {
            all.append(RowAction("Open Standup") { store.openStandup = space })
        }
        if let session = store.session(of: notice) {
            all.append(RowAction("Open Session") { Task { await Runners.reveal(session) } })
        }
        if let link = notice.link {
            let space = notice.task.flatMap { store.task($0) }?.projectId
            all.append(RowAction("Open Pull Request") { store.openNoticeLink(link, space: space) })
        }
        if let id = notice.task, store.task(id) != nil {
            all.append(RowAction("Open Task") { store.openTask = id })
        }
        return all
    }

    private var icon: String {
        switch Notice.Kind(rawValue: notice.kind) {
        case .sessions: return "bubble.left"
        case .pullRequests: return "arrow.triangle.pull"
        case .assigned: return "tray.and.arrow.down"
        case .reminders: return "bell"
        case .standup: return "person.3"
        case .time: return "clock"
        case .operator: return "steeringwheel"
        case .test, nil: return "bell"
        }
    }
}
