import Foundation

/// A pull request as the Inbox and its popup list it: once, with every task that lists it.
struct PullRequestEntry: Identifiable {
    let pr: TaskPullRequest
    /// The tasks it is on, the ones on the board first; empty for one no task lists.
    let tasks: [TaskItem]
    /// The spaces it belongs to: its tasks', else the ones that work in its repository.
    let spaces: [UUID]

    var id: String { pr.id }
    var group: PullRequestGroup { .of(pr) }

    /// Whether every word of the search is in its title, address, or a task's ticket or title.
    func matches(_ search: String) -> Bool {
        WordSearch.matches(search, in: [pr.title, "\(pr.slug)#\(pr.number)"] + tasks.flatMap { [$0.displayRef, $0.title] })
    }
}

/// Where a pull request stands: the Inbox's sections, in their order.
enum PullRequestGroup: CaseIterable {
    case attention, approved, open, draft, merged, closed

    static func of(_ pr: TaskPullRequest) -> PullRequestGroup {
        switch pr.state {
        case "merged": return .merged
        case "closed": return .closed
        // One GitHub has not answered about yet is taken as open, as its badge does.
        default:
            if pr.attention != nil { return .attention }
            if pr.draft == true { return .draft }
            return pr.approved == true ? .approved : .open
        }
    }

    var heading: String {
        switch self {
        case .attention: return "Needs your attention"
        case .approved: return "Approved"
        case .open: return "Open"
        case .draft: return "Drafts"
        case .merged: return "Merged"
        case .closed: return "Closed without merging"
        }
    }

    var isEnded: Bool { self == .merged || self == .closed }
}

enum PullRequestOverview {
    /// Every pull request of the tasks, archived ones too, and the `loose` ones no task lists,
    /// newest first; an ended one counts from its end.
    static func entries(tasks: [TaskItem], loose: [TaskPullRequest], spaces: [Project]) -> [PullRequestEntry] {
        var order: [String] = []
        var found: [String: (pr: TaskPullRequest, tasks: [TaskItem])] = [:]
        for task in tasks.filter({ !$0.archived }) + tasks.filter(\.archived) {
            for pr in task.pullRequestList {
                if let known = found[pr.id] {
                    // Each task keeps its own copy; the one read last is right.
                    let newer = (pr.checkedAt ?? .distantPast) > (known.pr.checkedAt ?? .distantPast)
                    found[pr.id] = (newer ? pr : known.pr, known.tasks + [task])
                } else {
                    order.append(pr.id)
                    found[pr.id] = (pr, [task])
                }
            }
        }
        for pr in loose where found[pr.id] == nil {
            order.append(pr.id)
            found[pr.id] = (pr, [])
        }
        return order.compactMap { found[$0] }.map { item in
            var ids: [UUID] = []
            for id in item.tasks.compactMap(\.projectId) where !ids.contains(id) { ids.append(id) }
            if item.tasks.isEmpty { ids = spaces.filter { $0.owns(slug: item.pr.slug) }.map(\.id) }
            return PullRequestEntry(pr: item.pr, tasks: item.tasks, spaces: ids)
        }
        .sorted { date($0.pr) > date($1.pr) }
    }

    /// The open ones of a space (every space with nil), what needs the user first, without those
    /// in `shown`, by id.
    static func open(_ entries: [PullRequestEntry], space: UUID?, besides shown: Set<String>) -> [PullRequestEntry] {
        let open = entries.filter { entry in
            !entry.group.isEnded && !shown.contains(entry.id) && (space.map(entry.spaces.contains) ?? true)
        }
        return PullRequestGroup.allCases.flatMap { group in open.filter { $0.group == group } }
    }

    /// The `TaskPullRequest.id` of a pull request's page, to match one a runner reports.
    static func id(of page: URL?) -> String? {
        page.flatMap { CodeReview.pullRequest($0.absoluteString) }.map { TaskPullRequest(slug: $0.slug, number: $0.number).id }
    }

    private static func date(_ pr: TaskPullRequest) -> Date { pr.mergedAt ?? (pr.isOpen ? nil : pr.closedAt) ?? pr.openedAt }

    /// The open pull requests of a new search that no task lists, keeping what GitHub already said
    /// about each. Those of `silent` accounts, which did not answer, stay as they were.
    static func loose(found: [(pr: GitHub.OpenPullRequest, account: String)], known: [TaskPullRequest],
                      silent: Set<String>, tasks: [TaskItem]) -> [TaskPullRequest] {
        let listed = Set(tasks.flatMap(\.pullRequestList).map(\.id))
        let before = Dictionary(known.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var all = found.filter { !listed.contains($0.pr.id) }.map { item in
            var pr = before[item.pr.id] ?? TaskPullRequest(slug: item.pr.slug, number: item.pr.number, account: item.account)
            pr.title = item.pr.title
            pr.state = "open"
            pr.draft = item.pr.draft
            pr.createdAt = item.pr.createdAt
            return pr
        }
        let ids = Set(all.map(\.id))
        all += known.filter { silent.contains($0.account ?? "") && !ids.contains($0.id) && !listed.contains($0.id) }
        return all
    }
}

extension AppStore {
    /// How many the Inbox lists under "Needs your attention".
    var pullRequestsNeedingAttention: Int {
        PullRequestOverview.entries(tasks: tasks, loose: loosePullRequests, spaces: projects)
            .filter { $0.group == .attention }.count
    }
}

extension Project {
    /// Whether the space works in the repository: one it lists, or one of its GitHub organisation.
    func owns(slug: String) -> Bool {
        if lists(slug) { return true }
        guard let org = githubOrg, !org.isEmpty, let owner = slug.split(separator: "/").first else { return false }
        return org.caseInsensitiveCompare(owner) == .orderedSame
    }
}

extension TaskPullRequest {
    /// Takes over what GitHub just said about it.
    mutating func take(_ report: GitHub.PullRequestReport) {
        title = report.detail.title
        state = report.detail.state
        draft = report.detail.draft
        createdAt = report.detail.createdAt
        mergedAt = report.detail.mergedAt
        closedAt = report.detail.closedAt
        approved = report.feedback.approved
        changesRequested = report.feedback.changesRequested
        // Those in a thread are counted by the thread, or each would be listed twice.
        waiting = report.feedback.waiting.filter { !$0.inThread }.count
        unresolved = report.feedback.unresolved
        sonarIssues = report.feedback.sonarIssues
        checks = report.checks
        conflict = report.conflict
        headSha = report.headSha
        checkedAt = Date()
    }
}
