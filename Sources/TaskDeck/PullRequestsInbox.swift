import SwiftUI

/// Every pull request, by where each stands: those of the tasks, archived ones too, and the
/// user's open ones on GitHub that no task lists.
struct PullRequestsInbox: View {
    @Environment(AppStore.self) private var store
    @State private var shown = Shown.all
    @State private var search = ""
    @State private var refreshing = false

    private enum Shown: String, CaseIterable {
        case all = "All", open = "Open", merged = "Merged", closed = "Closed"

        func takes(_ group: PullRequestGroup) -> Bool {
            switch self {
            case .all: return true
            case .open: return !group.isEnded
            case .merged: return group == .merged
            case .closed: return group == .closed
            }
        }
    }

    var body: some View {
        let space = store.inboxSpace
        let everything = PullRequestOverview.entries(tasks: store.tasks, loose: store.loosePullRequests, spaces: store.projects)
        let matching = everything.filter { (space == nil || $0.spaces.contains(space!)) && $0.matches(search) }
        let listed = matching.filter { shown.takes($0.group) }
        InboxPage(choices: Shown.allCases.map { choice in
                      InboxChoice(value: choice, label: choice.rawValue, count: matching.filter { choice.takes($0.group) }.count)
                  },
                  choice: $shown, search: $search, searchPrompt: "Search pull requests",
                  empty: !listed.isEmpty ? nil : everything.isEmpty
                      ? ("No pull requests yet", "arrow.triangle.pull", "Pull requests of your tasks, and your open ones on GitHub, show up here.")
                      : ("Nothing to show", "arrow.triangle.pull", "No pull request matches what is picked above."),
                  note: "Open pull requests are read from GitHub every five minutes.") {
            InboxRefresh(loading: refreshing) { Task { await refresh(force: true) } }
        } rows: {
            ForEach(PullRequestGroup.allCases, id: \.self) { group in
                let rows = listed.filter { $0.group == group }
                if !rows.isEmpty {
                    Section("\(group.heading) (\(rows.count))") {
                        ForEach(rows) { PullRequestRow(entry: $0) { store.openTask = $0 } }
                    }
                }
            }
        }
        // Ends with the tab, so nothing more is asked of GitHub once it is not looked at.
        .task {
            while !Task.isCancelled {
                await refresh(force: false)
                try? await Task.sleep(for: .seconds(5 * 60))
            }
        }
    }

    private func refresh(force: Bool) async {
        guard !refreshing else { return }
        refreshing = true
        await store.refreshAllPullRequests(force: force)
        refreshing = false
    }
}

/// A pull request in the toolbar's popup and in the Inbox, where there is room for more of it.
/// A click opens it on GitHub.
struct PullRequestRow: View {
    @Environment(AppStore.self) private var store
    @Environment(\.wideRows) private var wide
    let entry: PullRequestEntry
    let openTask: (UUID) -> Void
    @State private var writing = false

    private var pr: TaskPullRequest { entry.pr }
    private var space: Project? { store.project(entry.spaces.first) }

    var body: some View {
        InboxRow(icon: "arrow.triangle.pull", color: entry.group == .attention ? .orange : .secondary, clearHelp: nil,
                 onOpen: open, onClear: {}) {
            Text(verbatim: pr.title ?? "\(pr.slug)#\(pr.number)").lineLimit(1)
        } text: {
            VStack(alignment: .leading, spacing: wide ? 3 : 1) {
                if wide {
                    ForEach(entry.tasks) { task in
                        Text(verbatim: [store.project(task.projectId)?.name ?? "", store.label(task), task.archived ? "archived" : ""]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Text(verbatim: "#\(pr.number) · \(PullRequestFacts.line(pr))" + (entry.tasks.isEmpty ? " · on no task" : ""))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    PullRequestChips(pr: pr)
                } else {
                    Text(verbatim: ["\(pr.slug)#\(pr.number)", space?.name ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    let standing = pr.attention ?? PullRequestStanding.summary(pr)
                    Text(standing.prefix(1).uppercased() + standing.dropFirst())
                        .font(.caption).foregroundStyle(entry.group == .attention ? .orange : .secondary).lineLimit(2)
                }
            }
            .help(entry.tasks.first.map { store.label($0) } ?? "On no task")
        } actions: {
            if writing, let task = asked {
                SessionMessageField(pr: pr, task: task) { writing = false }
            } else {
                RowActions([asks, [RowAction("Open Pull Request", run: open)] + entry.tasks.map { task in
                    RowAction(entry.tasks.count == 1 ? "Open Task" : "Open Task \(store.label(task))") { openTask(task.id) }
                }])
            }
        }
    }

    /// The task with a session on this Mac to ask about it.
    private var asked: TaskItem? { entry.tasks.first { store.sessionToAsk(about: pr, task: $0) != nil } }

    private var asks: [RowAction] {
        guard pr.isOpen, let task = asked else { return [] }
        return PullRequestAsk.fitting(pr).map { ask in
            RowAction(ask.button) { store.ask(ask, pullRequest: pr.id, task: task.id) }
        } + [RowAction(SessionMessageField.button) { writing = true }]
    }

    private func open() {
        if let page = pr.url { Browser.open(page, space: space) }
    }
}
