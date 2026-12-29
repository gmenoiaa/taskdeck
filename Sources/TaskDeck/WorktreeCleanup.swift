import SwiftUI

/// A runner's worktree and the task it belongs to.
struct TaskWorktree: Hashable, Identifiable {
    let taskId: UUID
    let session: AgentSession
    var id: String { session.worktreeId ?? session.id.uuidString }
}

/// Asks before removing worktrees in their runner, removes them, and says which ones the runner refused.
/// Those can then be removed anyway, changes and all. Set `pending` to start; it is emptied
/// once the user answers.
private struct RemoveWorktrees: ViewModifier {
    @Environment(AppStore.self) private var store
    @Binding var pending: [TaskWorktree]
    /// Told which ones went, after each try.
    var removed: ([TaskWorktree]) -> Void = { _ in }
    @State private var failures: [(item: TaskWorktree, reason: String)] = []

    private var title: String {
        pending.count == 1 ? "Remove the worktree “\(pending[0].session.name)”?" : "Remove \(pending.count) worktrees?"
    }

    /// The runner's name when every item is in the same one.
    private static func runner(of items: [TaskWorktree]) -> String {
        let names = Set(items.map { Runners.label(of: $0.session) })
        return names.count == 1 ? names.first ?? "its runner" : "its runner"
    }

    private var message: String {
        let runner = Self.runner(of: pending)
        var lines: [String] = []
        if pending.count > 1 {
            lines.append(pending.prefix(6).map { "\($0.session.repoName) · \($0.session.name)" }.joined(separator: "\n")
                         + (pending.count > 6 ? "\n…and \(pending.count - 6) more" : ""))
        }
        lines.append("The checkout is deleted and the worktree leaves \(runner). One with uncommitted changes is kept, "
                     + "and so is any branch \(runner) cannot tell is merged.")
        return lines.joined(separator: "\n\n")
    }

    private var failureMessage: String {
        failures.map { "\($0.item.session.name): \($0.reason)" }.joined(separator: "\n\n")
            + "\n\nRemoving anyway deletes the uncommitted changes with the checkout. "
            + "Committed work stays on its branch, which \(Self.runner(of: failures.map(\.item))) keeps unless it is merged."
    }

    private func remove(_ items: [TaskWorktree], force: Bool) async {
        let failed = await store.removeWorktrees(items, force: force)
        failures = failed
        removed(items.filter { item in !failed.contains { $0.item == item } })
    }

    func body(content: Content) -> some View {
        content
            .confirmationDialog(title, isPresented: Binding(get: { !pending.isEmpty }, set: { if !$0 { pending = [] } }),
                                titleVisibility: .visible) {
                Button(pending.count == 1 ? "Remove Worktree" : "Remove \(pending.count) Worktrees", role: .destructive) {
                    let items = pending
                    pending = []
                    Task { await remove(items, force: false) }
                }
                Button("Cancel", role: .cancel) { pending = [] }
            } message: {
                Text(message)
            }
            .alert(failures.count == 1 ? "A worktree was not removed" : "\(failures.count) worktrees were not removed",
                   isPresented: Binding(get: { !failures.isEmpty }, set: { if !$0 { failures = [] } })) {
                Button("Remove Anyway", role: .destructive) {
                    let items = failures.map(\.item)
                    failures = []
                    // Whatever still fails now (an agent's process holding a file, say) is reported
                    // again, with the same offer.
                    Task { await remove(items, force: true) }
                }
                Button("Keep", role: .cancel) { failures = [] }
            } message: {
                Text(failureMessage)
            }
    }
}

extension View {
    func removingWorktrees(_ pending: Binding<[TaskWorktree]>, removed: @escaping ([TaskWorktree]) -> Void = { _ in }) -> some View {
        modifier(RemoveWorktrees(pending: pending, removed: removed))
    }
}

/// Why a worktree is offered in the cleanup window. In the order the window lists them.
enum CleanupReason: Int, CaseIterable, Comparable {
    case archived, merged, closed, done, review

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    var heading: String {
        switch self {
        case .archived: return "Archived tasks"
        case .merged: return "Done, pull request merged"
        case .closed: return "Done, pull request closed"
        case .done: return "Done, no pull request merged"
        case .review: return "Finished reviews"
        }
    }

    /// Why a session's worktree is no longer needed; nil while its task still needs it. Only an
    /// archived task or one in a Done column lets it go: a merged pull request alone does not, since
    /// a task still in progress or in review may get more work in the same worktree. The pull
    /// request only sorts a Done task's worktree (a finished review has a group of its own): the runner's word first, then the task's saved
    /// pull requests from that worktree, since a runner such as Claude Code does not know them.
    static func of(_ session: AgentSession, in task: TaskItem, status: SessionStatus.Kind?,
                   doneColumns: Set<String>) -> CleanupReason? {
        if task.archived { return .archived }
        // A review is on no column: it is over when its pull request ended or the user said so.
        if task.isReview { return task.reviewEnded == nil ? nil : .review }
        guard doneColumns.contains(task.status) else { return nil }
        if status == .prMerged { return .merged }
        if status == .prClosed { return .closed }
        let own = task.pullRequestList.filter { $0.worktreeId != nil && $0.worktreeId == session.worktreeId }
        if !own.isEmpty, !own.contains(where: \.isOpen) {
            if own.contains(where: { $0.state == "merged" }) { return .merged }
            if own.allSatisfy({ $0.state == "closed" }) { return .closed }
        }
        return .done
    }
}

/// A worktree the cleanup window offers, with the task it belongs to and why it can go.
struct CleanupWorktree: Identifiable, Hashable {
    let item: TaskWorktree
    let reason: CleanupReason
    var id: String { item.id }
}

extension AppStore {
    /// Every worktree this Mac's runners could remove now that no task needs any more. One that
    /// two tasks share is offered only when neither needs it. Sessions on other Macs, busy ones
    /// and those of a runner that did not answer are never here (`removableSessions`).
    var cleanupWorktrees: [CleanupWorktree] {
        let doneColumns = Set(columns.filter { $0.role == .done }.map(\.id))
        var reasons: [String: (item: TaskWorktree, reason: CleanupReason)] = [:]
        var needed = Set<String>()
        for task in tasks {
            let removable = Set(removableSessions(of: task).compactMap(\.worktreeId))
            for session in sessions(of: task) {
                guard let id = session.worktreeId else { continue }
                guard removable.contains(id),
                      let reason = CleanupReason.of(session, in: task, status: status(of: session)?.kind,
                                                    doneColumns: doneColumns) else {
                    needed.insert(id)
                    continue
                }
                // Of two tasks sharing it, the one still on the board names the reason.
                if let known = reasons[id], !(known.reason == .archived && !task.archived) { continue }
                reasons[id] = (TaskWorktree(taskId: task.id, session: session), reason)
            }
        }
        return reasons.filter { !needed.contains($0.key) }
            .map { CleanupWorktree(item: $0.value.item, reason: $0.value.reason) }
            .sorted { ($0.reason, $0.item.session.startedAt) < ($1.reason, $1.item.session.startedAt) }
    }

    /// The runners holding this Mac's sessions that did not answer this time, so their worktrees
    /// could not be looked at.
    var silentRunners: [String] {
        let used = Set(tasks.flatMap { $0.sessions ?? [] }.filter { !$0.isRemote }.map(\.runnerId))
        return Runners.all.filter { used.contains($0.id) && !answeredRunners.contains($0.id) }.map(\.label)
    }
}
