import SwiftUI

/// Every pull request in one window, by where each stands: those of the tasks, archived ones too,
/// and the user's open ones on GitHub that no task lists.
struct PullRequestsWindow: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var shown = Shown.all
    @State private var space: UUID?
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
        let everything = PullRequestOverview.entries(tasks: store.tasks, loose: store.loosePullRequests, spaces: store.projects)
        let matching = everything.filter { (space == nil || $0.spaces.contains(space!)) && $0.matches(search) }
        let listed = matching.filter { shown.takes($0.group) }
        VStack(spacing: 0) {
            filters(matching)
            Divider()
            if listed.isEmpty {
                ContentUnavailableView(
                    everything.isEmpty ? "No pull requests yet" : "Nothing to show",
                    systemImage: "arrow.triangle.pull",
                    description: Text(everything.isEmpty
                                      ? "Pull requests of your tasks, and your open ones on GitHub, show up here."
                                      : "No pull request matches what is picked above."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(PullRequestGroup.allCases, id: \.self) { group in
                        let rows = listed.filter { $0.group == group }
                        if !rows.isEmpty {
                            Section("\(group.heading) (\(rows.count))") {
                                ForEach(rows) { row($0) }
                            }
                        }
                    }
                }
                .softScrollEdges()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 10) {
                Text("Open pull requests are read from GitHub every five minutes.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if refreshing { ProgressView().controlSize(.small) }
                Button("Refresh") { Task { await refresh(force: true) } }
                    .tint(nil)
                    .disabled(refreshing)
            }
            .actionBar()
        }
        .frame(minWidth: 620, minHeight: 360)
        // Ends with the window, so nothing more is asked of GitHub once it is closed.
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

    private func filters(_ matching: [PullRequestEntry]) -> some View {
        HStack(spacing: 10) {
            Picker("Show", selection: $shown) {
                ForEach(Shown.allCases, id: \.self) { choice in
                    Text("\(choice.rawValue) (\(matching.filter { choice.takes($0.group) }.count))").tag(choice)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            if store.projects.count > 1 {
                Picker("Space", selection: $space) {
                    Text("All spaces").tag(UUID?.none)
                    ForEach(store.projects) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                .labelsHidden()
                .fixedSize()
            }
            TextField("Search", text: $search, prompt: Text("Search pull requests"))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
        }
        .tint(nil)
        .padding(12)
    }

    private func row(_ entry: PullRequestEntry) -> some View {
        let pr = entry.pr
        let space = store.project(entry.spaces.first)
        let asked = entry.tasks.first { store.sessionToAsk(about: pr, task: $0) != nil }
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    PullRequestBadge(pr)
                    Text(pr.title ?? "\(pr.slug)#\(pr.number)").font(.body.weight(.medium)).lineLimit(1)
                }
                if entry.tasks.isEmpty {
                    Text("On no task").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(entry.tasks) { task in
                    HStack(spacing: 6) {
                        if let space = store.project(task.projectId) {
                            Text(space.name).foregroundStyle(space.color)
                        }
                        Button { open(task) } label: {
                            Text([task.displayRef, task.title].filter { !$0.isEmpty }.joined(separator: " · "))
                        }
                        .buttonStyle(.link)
                        .help("Show the task")
                        if task.archived { Text("archived").foregroundStyle(.secondary) }
                    }
                    .font(.caption).lineLimit(1)
                }
                Text(PullRequestFacts.line(pr)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                PullRequestChips(pr: pr)
            }
            Spacer(minLength: 8)
            Group {
                if let asked { AskSessionMenu(pr: pr, task: asked) }
                if let page = pr.url {
                    Button("Open") { Browser.open(page, space: space) }
                        .help("Open the pull request in the browser")
                }
            }
            .controlSize(.small)
            .tint(nil)
        }
        .padding(.vertical, 4)
    }

    private func open(_ task: TaskItem) {
        store.openTask = task.id
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
