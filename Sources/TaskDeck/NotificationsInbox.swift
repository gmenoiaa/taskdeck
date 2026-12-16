import SwiftUI

/// Every notification: what still waits for the user, as the bell lists it, then the ones this
/// Mac sent and the operator's, day by day.
struct NotificationsInbox: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var shown = Shown.all
    @State private var search = ""

    private enum Shown: String, CaseIterable { case all = "All", waiting = "Waiting", earlier = "Earlier" }

    var body: some View {
        let asking = store.operatorState.notices.reversed().filter { $0.open && takes(.fromOperator($0)) }
        let items = store.waitingItems.filter(takes)
        let earlier = EarlierNotice.merged(store.operatorState.notices, store.noticeHistory).filter(takes)
        let waiting = asking.count + items.count
        let listed = (shown == .earlier ? 0 : waiting) + (shown == .waiting ? 0 : earlier.count)
        InboxPage(choices: [InboxChoice(value: .all, label: "All", count: waiting + earlier.count),
                            InboxChoice(value: .waiting, label: "Waiting", count: waiting),
                            InboxChoice(value: .earlier, label: "Earlier", count: earlier.count)],
                  choice: $shown, search: $search, searchPrompt: "Search notifications",
                  empty: listed > 0 ? nil : ("Nothing to show", "bell", "No notification matches what is picked above."),
                  note: "This Mac keeps the last \(NoticeHistory.kept) notifications it sent.") {
            Button("Clear Waiting") {
                store.clearWaiting(items.map(\.id))
                for notice in asking { store.settleOperatorNotice(notice.id, answer: nil) }
            }
            .tint(nil)
            .disabled(waiting == 0 || shown == .earlier)
            .help("Take everything listed as waiting off the list. Each item comes back if it happens again; the operator is not told.")
        } rows: {
            if shown != .earlier, waiting > 0 {
                Section("Waiting for you (\(waiting))") {
                    ForEach(asking) { OperatorNoticeRow(notice: $0) }
                    ForEach(items) { WaitingRow(item: $0, open: open) }
                }
            }
            if shown != .waiting {
                ForEach(EarlierNotice.byDay(earlier), id: \.day) { group in
                    Section("\(Self.day.string(from: group.day)) (\(group.notices.count))") {
                        ForEach(group.notices) { notice in
                            switch notice {
                            case .fromOperator(let record): OperatorNoticeRow(notice: record)
                            case .sent(let sent): SentNoticeRow(notice: sent)
                            }
                        }
                    }
                }
            }
        }
    }

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        f.doesRelativeDateFormatting = true
        return f
    }()

    private func takes(_ item: AppStore.WaitingItem) -> Bool {
        (store.inboxSpace == nil || item.space == store.inboxSpace)
            && WordSearch.matches(search, in: [item.task?.displayRef, item.task?.title, item.title, item.detail, item.note])
    }

    /// A notice about no task, and about no space's standup, is only under "All spaces".
    private func takes(_ notice: EarlierNotice) -> Bool {
        let space: UUID?, texts: [String?]
        switch notice {
        case .fromOperator(let n):
            space = n.space ?? store.task(n.task ?? UUID())?.projectId
            texts = [n.title, n.subtitle, n.body, n.answer]
        case .sent(let n):
            space = n.standup ?? store.task(n.task ?? UUID())?.projectId
            texts = [n.title, n.subtitle, n.body]
        }
        return (store.inboxSpace == nil || space == store.inboxSpace) && WordSearch.matches(search, in: texts)
    }

    /// Where the bell's rows go too (`BoardView.open`), from this window.
    private func open(_ item: AppStore.WaitingItem) {
        switch item.kind {
        case .assigned: store.inboxTab = .assigned
        case .yourTurn:
            if let session = item.session { Task { await Runners.reveal(session) } }
        case .pullRequest:
            if let link = item.link { Browser.open(link, space: store.project(item.space)) }
        case .reviewRequest:
            if let link = item.link { store.openNoticeLink(link, space: nil) }
        case .ticketComment:
            store.openTaskTab = .comments
            store.openTask = item.task?.id
        case .reminder: store.openTask = item.task?.id
        case .repository, .notStarted:
            openWindow(id: "main")
            store.showOnBoard = item.task?.id
        }
    }
}
