import SwiftUI

/// The frame of a toolbar popup: a title with one button beside it, and a list under them that
/// grows with its rows up to a limit, then scrolls.
struct PopupList<Trailing: View, Rows: View>: View {
    let title: String
    @ViewBuilder let trailing: Trailing
    @ViewBuilder let rows: Rows
    @State private var height: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                trailing
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { rows }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(GeometryReader { Color.clear.preference(key: ContentHeight.self, value: $0.size.height) })
            }
            .onPreferenceChange(ContentHeight.self) { height = $0 }
            // A scroll view has no height of its own in a popover: it takes its content's, up to a limit.
            .frame(height: min(460, height))
        }
        .padding(14)
        .frame(width: 360)
    }
}

private struct ContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Beside a popup's title: the way to the full view, and a spinner while its list is read again.
struct ShowAll: View {
    let loading: Bool
    let help: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if loading { ProgressView().controlSize(.small) }
            Button("Show All…", action: action)
                .buttonStyle(.borderless).font(.callout)
                .help(help)
        }
    }
}

/// The toolbar's one popup for pull requests: the user's own, and the reviews of other people's,
/// a tab each. It opens on the one with something waiting, the user's own first.
struct PullRequestsAndReviewsPopup: View {
    /// What each tab counts, as the button adds them up.
    let attention: Int
    let reviews: Int
    let close: () -> Void
    let showAll: (InboxTab) -> Void
    let openTask: (UUID) -> Void
    @State private var showsReviews: Bool

    init(attention: Int, reviews: Int, close: @escaping () -> Void, showAll: @escaping (InboxTab) -> Void,
         openTask: @escaping (UUID) -> Void) {
        self.attention = attention
        self.reviews = reviews
        self.close = close
        self.showAll = showAll
        self.openTask = openTask
        _showsReviews = State(initialValue: attention == 0 && reviews > 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $showsReviews) {
                Text(attention == 0 ? "Mine" : "Mine (\(attention))").tag(false)
                Text(reviews == 0 ? "Reviews" : "Reviews (\(reviews))").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .tint(nil)
            .padding([.top, .horizontal], 14)
            if showsReviews {
                ReviewsPopup(close: close, showAll: { showAll(.reviews) }, openTask: openTask)
            } else {
                PullRequestsPopup(showAll: { showAll(.pullRequests) }, openTask: openTask)
            }
        }
    }
}

/// The toolbar's pull requests: the open ones of every space, what needs the user first. Merged
/// and closed ones, the search and the filters are in the Inbox (`PullRequestsInbox`).
struct PullRequestsPopup: View {
    @Environment(AppStore.self) private var store
    let showAll: () -> Void
    let openTask: (UUID) -> Void
    @State private var refreshing = false

    var body: some View {
        let open = PullRequestOverview.entries(tasks: store.tasks, loose: store.loosePullRequests, spaces: store.projects)
            .filter { !$0.group.isEnded }
        PopupList(title: "Pull requests") {
            ShowAll(loading: refreshing, help: "Open the Inbox, with merged and closed pull requests too (⇧⌘P)", action: showAll)
        } rows: {
            if open.isEmpty {
                Text("No open pull requests.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(PullRequestGroup.allCases, id: \.self) { group in
                let entries = open.filter { $0.group == group }
                if !entries.isEmpty {
                    Text("\(group.heading) (\(entries.count))")
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.top, 6)
                    ForEach(entries) { entry in
                        PullRequestRow(entry: entry, openTask: openTask)
                        Divider()
                    }
                }
            }
        }
        // As the Inbox does when it shows them: the ones on no task are read at no other time.
        .task {
            refreshing = true
            await store.refreshAllPullRequests(force: false)
            refreshing = false
        }
    }
}

/// The toolbar's assigned tickets: the ones that still need a decision, neither on the board nor
/// ignored, to add or ignore one at a time. The others, and adding several at once, are in the
/// Inbox (`AssignedInbox`).
struct AssignedPopup: View {
    @Environment(AppStore.self) private var store
    /// The space the main window shows; nil for all of them.
    let space: UUID?
    let showAll: () -> Void
    /// Drawn at once at most: a long backlog is worked through in the Inbox.
    private static let limit = 30

    var body: some View {
        let pending = store.assignedPending(in: space)
        let sources = store.assignedSources(in: space)
        PopupList(title: "Assigned to me") {
            ShowAll(loading: store.refreshingAssigned, help: "Open the Inbox, with tickets on the board and ignored ones too (⌘I)", action: showAll)
        } rows: {
            ForEach(sources.filter { store.assignedErrors[$0.id] != nil }) { source in
                // What is listed of it, if anything, is the last answer that could be read.
                Label("\(source.name): \(store.assignedErrors[source.id] ?? "")", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.red).lineLimit(3)
                    .padding(.vertical, 4)
            }
            if pending.isEmpty {
                Text(sources.isEmpty ? "No space with a tracker integration configured."
                     : "Nothing new: everything assigned to you is on the board or ignored.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(pending.prefix(Self.limit)) { ticket in
                AssignedRow(ticket: ticket, state: .new, naming: sources.count > 1)
                Divider()
            }
            if pending.count > Self.limit {
                Button("Show \(pending.count - Self.limit) More…", action: showAll)
                    .buttonStyle(.borderless).font(.caption)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
        }
        .onAppear { Task { await store.refreshAssigned() } }
    }
}
