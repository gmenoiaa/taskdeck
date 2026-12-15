import SwiftUI

/// The bell's list: everything waiting for the user and the operator's notices, in one list,
/// each row with the buttons its banner had. The operator's notices stay after they are
/// answered, under "Earlier", so a missed banner can still be read.
struct WaitingList: View {
    @Environment(AppStore.self) private var store
    let open: (AppStore.WaitingItem) -> Void
    @State private var showEarlier = false
    @State private var height: CGFloat = 0

    var body: some View {
        let items = store.waitingItems
        let notices = Array(store.operatorState.notices.reversed())
        let asking = notices.filter(\.open)
        let earlier = notices.filter { !$0.open }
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
                        } label: {
                            Label(showEarlier ? "Earlier from the operator" : "Earlier from the operator (\(earlier.count))",
                                  systemImage: showEarlier ? "chevron.down" : "chevron.right")
                                .font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 6)
                        if showEarlier {
                            ForEach(earlier) { notice in
                                OperatorNoticeRow(notice: notice)
                                if notice.id != earlier.last?.id { Divider() }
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
/// thing), its buttons under it, and a cross to take it off the list.
private struct BellRow<Text_: View, Actions: View>: View {
    let icon: String
    let color: Color
    let clearHelp: String?
    let onOpen: () -> Void
    let onClear: () -> Void
    @ViewBuilder let text: Text_
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 18).padding(.top, 1)
            VStack(alignment: .leading, spacing: 5) {
                Button(action: onOpen) {
                    text.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                actions
            }
            if let clearHelp {
                Button(action: onClear) {
                    Image(systemName: "xmark").font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(clearHelp)
            }
        }
        .padding(.vertical, 7)
    }
}

/// A row's buttons: small, wrapping onto a second line when they do not fit.
private struct RowButtons<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        FlowLayout(spacing: 6) { content }
            .controlSize(.small)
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
            VStack(alignment: .leading, spacing: 1) {
                if let task = item.task {
                    Text("\(task.displayRef) \(task.title)".trimmingCharacters(in: .whitespaces)).lineLimit(1)
                } else if let title = item.title {
                    Text(title).lineLimit(1)
                }
                let alone = item.task == nil && item.title == nil
                Text(item.detail).font(alone ? .body : .caption)
                    .foregroundStyle(alone ? .primary : .secondary).lineLimit(2)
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

    @ViewBuilder private var actions: some View {
        switch item.kind {
        case .yourTurn:
            RowButtons {
                Button("Open Session") { open(item) }
                if canReply { Button("Reply…") { replying = true } }
            }
            .tint(nil)
        case .pullRequest:
            RowButtons {
                ForEach(asks, id: \.self) { ask in
                    Button(ask.button) {
                        if let task = item.task, let pr = pullRequest { store.ask(ask, pullRequest: pr.id, task: task.id) }
                    }
                }
                Button("Open Pull Request") { open(item) }.tint(nil)
            }
        case .reminder:
            RowButtons {
                Button("Open Task") { open(item) }
                Button("In an Hour") { snooze(.hour) }
                Button("Tomorrow") { snooze(.tomorrow) }
            }
            .tint(nil)
        case .repository, .notStarted:
            RowButtons {
                Button("Open Task") { if let task = item.task { store.openTask = task.id } }
                Button("Show on Board") { open(item) }
            }
            .tint(nil)
        case .assigned:
            RowButtons {
                Button("Add to Board…") { open(item) }
            }
            .tint(nil)
        case .reviewRequest:
            RowButtons {
                if Runners.anyAvailable, let link = item.link {
                    Button("Start Review…") { store.openReview = link.absoluteString }
                }
                Button("Open Pull Request") { open(item) }.tint(nil)
            }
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
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline) {
                    Text(notice.title).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(notice.at, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if let subtitle = notice.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(notice.body).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let answer = notice.answer {
                    Label("You answered: \(answer)", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.green).lineLimit(3)
                } else if notice.dismissed == true {
                    Text("Cleared without an answer").font(.caption).foregroundStyle(.secondary)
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
                RowButtons {
                    if notice.answer == nil {
                        ForEach(notice.choices ?? [], id: \.self) { choice in
                            Button(choice) {
                                if let buttons = notice.buttons { store.pickOperatorChoice(choice, question: notice.body, buttons) }
                            }
                        }
                        Button("Reply…") { replying = true }.tint(nil)
                    }
                    if notice.task != nil { Button("Open Task") { act(.openTask) }.tint(nil) }
                    if notice.link != nil {
                        Button(notice.notice == .escalate ? "Open Ticket" : "Open Pull Request") { act(.openLink) }.tint(nil)
                    }
                    if notice.session != nil || store.noticeSession(of: notice.task) != nil {
                        Button("Open Session") { act(.openSession) }.tint(nil)
                    }
                }
            }
        }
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
