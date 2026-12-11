import Foundation

/// Finds the task an open pull request belongs to when no session of the task led to it: one
/// opened by hand, from another Mac's checkout, or by an agent this app did not start.
enum PullRequestLinks {
    /// How sure a match is. The ticket's own address cannot mean anything else; a reference in
    /// the description may be a passing mention of another ticket.
    enum Strength: Int, Comparable {
        case description = 1, title, branch, address
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    /// How the pull request names the task's ticket, if it does. A task with no ticket has
    /// nothing a pull request could name.
    static func strength(of pr: GitHub.OpenPullRequest, naming task: TaskItem) -> Strength? {
        if task.url.hasPrefix("http"), contains(address: task.url, in: pr.title + "\n" + pr.body) { return .address }
        guard !task.ref.isEmpty else { return nil }
        if Sessions.mentions(task.ref, in: pr.branch) { return .branch }
        if Sessions.mentions(task.ref, in: pr.title) { return .title }
        if Sessions.mentions(task.ref, in: pr.body) { return .description }
        return nil
    }

    /// The task the pull request is linked to: the one it names most surely. Among equals, the
    /// one whose space has the repository's GitHub organisation. Nil when no task is named, or
    /// when several still are: a wrong link is worse than none, and one can be added by hand.
    static func task(for pr: GitHub.OpenPullRequest, among tasks: [TaskItem], spaces: [Project]) -> UUID? {
        let named = tasks.compactMap { task in strength(of: pr, naming: task).map { (task, $0) } }
        guard let best = named.map(\.1).max() else { return nil }
        var top = named.filter { $0.1 == best }.map(\.0)
        if top.count > 1 {
            let owner = pr.slug.split(separator: "/").first.map(String.init) ?? ""
            top = top.filter { task in
                guard let space = spaces.first(where: { $0.id == task.projectId }) else { return false }
                if space.lists(pr.slug) { return true }
                guard let org = space.githubOrg, !org.isEmpty else { return false }
                return org.caseInsensitiveCompare(owner) == .orderedSame
            }
        }
        return top.count == 1 ? top[0].id : nil
    }

    /// Whether the address is in the text and ends there: ".../issues/123" is not in ".../issues/1234".
    static func contains(address: String, in text: String) -> Bool {
        let key = address.hasSuffix("/") ? String(address.dropLast()) : address
        var from = text.startIndex
        while let found = text.range(of: key, options: .caseInsensitive, range: from..<text.endIndex) {
            let after = found.upperBound == text.endIndex ? nil : text[found.upperBound]
            if !(after.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } ?? false) { return true }
            from = found.upperBound
        }
        return false
    }
}
