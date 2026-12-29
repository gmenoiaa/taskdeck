import SwiftUI

/// Every worktree no task needs any more, in all of this Mac's runners, to remove in one go.
/// The removal itself is the same as from a card: asked first, refused with uncommitted changes.
struct CleanupView: View {
    @Environment(AppStore.self) private var store
    @State private var unticked: Set<String> = []
    @State private var removing: [TaskWorktree] = []
    @State private var refreshing = false

    var body: some View {
        let all = store.cleanupWorktrees
        let ticked = all.filter { !unticked.contains($0.id) }
        VStack(spacing: 0) {
            if all.isEmpty {
                ContentUnavailableView(
                    "Nothing to clean up",
                    systemImage: "checkmark.circle",
                    description: Text("Worktrees show up here once their task is archived or moved to Done, or their review is finished. "
                                      + "A merged pull request alone is not enough for a task."))
                    .frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(CleanupReason.allCases, id: \.self) { reason in
                        let rows = all.filter { $0.reason == reason }
                        if !rows.isEmpty {
                            Section {
                                ForEach(rows) { row($0) }
                            } header: {
                                HStack {
                                    Text(reason.heading)
                                    Spacer()
                                    let ids = Set(rows.map(\.id))
                                    Button(ids.isSubset(of: unticked) ? "Tick All" : "Untick All") {
                                        if ids.isSubset(of: unticked) { unticked.subtract(ids) } else { unticked.formUnion(ids) }
                                    }
                                    .buttonStyle(.link).font(.caption)
                                }
                            }
                        }
                    }
                }
                .softScrollEdges()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 10) {
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if !store.removingWorktrees.isEmpty || refreshing {
                    ProgressView().controlSize(.small)
                }
                Button("Look Again") {
                    refreshing = true
                    Task {
                        await store.refreshSessionStatuses(force: true)
                        refreshing = false
                    }
                }
                .tint(nil)
                .disabled(refreshing)
                Button(ticked.count == 1 ? "Remove 1 Worktree…" : "Remove \(ticked.count) Worktrees…") {
                    removing = ticked.map(\.item)
                }
                .disabled(ticked.isEmpty || !store.removingWorktrees.isEmpty)
            }
            .actionBar()
        }
        .frame(minWidth: 560, minHeight: 360)
        // A finished review has nothing left to list once its worktree is gone.
        .removingWorktrees($removing) { store.archiveCleanedReviews($0.map(\.taskId)) }
    }

    private var note: String {
        var text = "Worktrees an agent is working in, sessions on other Macs, and worktrees a task "
            + "still in progress also uses are left out."
        let silent = store.silentRunners
        if !silent.isEmpty {
            text += " \(ListFormatter.localizedString(byJoining: silent)) did not answer, so its worktrees are not listed."
        }
        return text
    }

    private func row(_ entry: CleanupWorktree) -> some View {
        let session = entry.item.session
        let task = store.tasks.first { $0.id == entry.item.taskId }
        return Toggle(isOn: Binding(get: { !unticked.contains(entry.id) },
                                    set: { on in if on { unticked.remove(entry.id) } else { unticked.insert(entry.id) } })) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("\(session.repoName) · \(session.name)").font(.body.weight(.medium)).lineLimit(1)
                    Text(Runners.label(of: session))
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                        .foregroundStyle(.secondary)
                }
                if let task {
                    Text([task.displayRef, task.title].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Text("Started \(session.startedAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .toggleStyle(.checkbox)
        .disabled(store.removingWorktrees.contains(entry.id))
        .padding(.vertical, 2)
    }
}
