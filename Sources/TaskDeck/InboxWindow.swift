import SwiftUI

/// The tabs of the Inbox window: the full view of each of the toolbar's four popups.
enum InboxTab: CaseIterable {
    case notifications, pullRequests, reviews, assigned

    var label: String {
        switch self {
        case .notifications: return "Notifications"
        case .pullRequests: return "Pull Requests"
        case .reviews: return "Reviews"
        case .assigned: return "Assigned to Me"
        }
    }
}

extension AppStore {
    /// Picks what the Inbox window shows; the caller opens the window (`inbox`). A space with no
    /// tracker has no assigned tickets to list, so that tab opens on every space instead.
    func showInbox(_ tab: InboxTab, space: UUID?) {
        inboxTab = tab
        inboxSpace = tab == .assigned && project(space)?.kind == .other ? nil : space
    }
}

/// Notifications, pull requests, reviews and assigned tickets in one window, a tab each. They share
/// one layout (`InboxPage`, `InboxRow`) and the space picked, so moving between them changes only
/// what is listed.
struct InboxWindow: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Group {
            switch store.inboxTab {
            case .notifications: NotificationsInbox()
            case .pullRequests: PullRequestsInbox()
            case .reviews: ReviewsInbox()
            case .assigned: AssignedInbox()
            }
        }
        .frame(minWidth: 720, minHeight: 400)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $store.inboxTab) {
                    ForEach(InboxTab.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
    }
}

/// One way of narrowing a page, with how many it would list.
struct InboxChoice<Value: Hashable> {
    let value: Value
    let label: String
    let count: Int
}

/// The layout the Inbox's tabs share: what to show, the space and a search on top; the list; and
/// below it how fresh it is, with what can be done to all of it.
struct InboxPage<Value: Hashable, Rows: View, Actions: View>: View {
    @Environment(AppStore.self) private var store
    let choices: [InboxChoice<Value>]
    @Binding var choice: Value
    @Binding var search: String
    /// The search field's placeholder, which is also how the keyboard finds it.
    let searchPrompt: String
    /// What to say instead of the list when nothing is in it.
    let empty: (title: String, icon: String, text: String)?
    let note: String
    /// The row the keyboard is on, kept in sight.
    var cursor: String?
    @ViewBuilder let actions: Actions
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(spacing: 0) {
            filters
            Divider()
            if let empty {
                ContentUnavailableView {
                    Label { Text(empty.title) } icon: { RowIcon(name: empty.icon, pullRequest: PullRequestIcon.large) }
                } description: {
                    Text(empty.text)
                }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { list in
                    List { rows }
                        .environment(\.wideRows, true)
                        .softScrollEdges()
                        .onChange(of: cursor) { _, new in
                            if let new { list.scrollTo(new) }
                        }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 10) {
                Text(note).font(.caption).foregroundStyle(.secondary)
                Spacer()
                actions
            }
            .actionBar()
            // A solid bar: rows under floating buttons are unreadable, and the last ones could
            // not be reached.
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
    }

    private var filters: some View {
        @Bindable var store = store
        return HStack(spacing: 10) {
            Picker("Show", selection: $choice) {
                ForEach(choices, id: \.value) { Text("\($0.label) (\($0.count))").tag($0.value) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            if store.projects.count > 1 {
                Picker("Space", selection: $store.inboxSpace) {
                    Text("All spaces").tag(UUID?.none)
                    ForEach(store.projects) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                .labelsHidden()
                .fixedSize()
            }
            TextField(searchPrompt, text: $search)
                .textFieldStyle(.roundedBorder)
        }
        .tint(nil)
        .padding(12)
    }
}

/// The button that reads a page's list again, with a spinner while it does.
struct InboxRefresh: View {
    let loading: Bool
    let action: () -> Void

    var body: some View {
        if loading { ProgressView().controlSize(.small) }
        Button("Refresh", action: action)
            .tint(nil)
            .disabled(loading)
    }
}

enum WordSearch {
    /// Whether every word typed is somewhere in the texts, in any order, ignoring case.
    static func matches(_ search: String, in texts: [String?]) -> Bool {
        let words = search.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let text = texts.compactMap { $0 }.joined(separator: "\n")
        return words.allSatisfy { text.localizedCaseInsensitiveContains($0) }
    }
}

extension EnvironmentValues {
    /// Rows have a window's width, not a popup's: their actions go beside the text, not under it.
    @Entry var wideRows = false
}
