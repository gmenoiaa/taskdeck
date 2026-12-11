import Foundation

/// `board pr`: a pull request as the operator reads it, to tell whether feedback needs a fix or
/// the user. Everything in it but the counts is other people's words.
struct BoardPullRequestDetail: Codable, Equatable {
    struct Check: Codable, Equatable {
        var name: String
        /// "passing", "failing" or "pending".
        var state: String
    }

    struct Note: Codable, Equatable {
        var author: String
        var at: String?
        /// A review's verdict (APPROVED, CHANGES_REQUESTED, COMMENTED); nil for a comment.
        var state: String?
        /// The file a review thread is on.
        var path: String?
        var line: Int?
        var body: String
    }

    var repository: String
    var number: Int
    var url: String
    var title: String
    var state: String
    var draft: Bool
    /// MERGEABLE, CONFLICTING or UNKNOWN.
    var mergeable: String?
    /// APPROVED, CHANGES_REQUESTED, REVIEW_REQUIRED, or nil.
    var reviewDecision: String?
    var branch: String?
    /// The checks that failed or still run, each name once (a re-run lists a check twice).
    var checks: [Check]
    /// How many distinct checks passed (or were skipped).
    var passingChecks: Int
    var reviews: [Note]
    var comments: [Note]
    /// Review threads not resolved yet, newest comments of each.
    var openThreads: [Note]

    static let textLimit = 2000

    /// From the GraphQL answer (`GitHub.pullRequestForOperator`).
    static func parse(_ pr: [String: Any], slug: String) -> BoardPullRequestDetail? {
        guard let number = pr["number"] as? Int else { return nil }
        func nodes(_ object: Any?) -> [[String: Any]] { (object as? [String: Any])?["nodes"] as? [[String: Any]] ?? [] }
        func login(_ node: [String: Any]) -> String { ((node["author"] as? [String: Any])?["login"] as? String) ?? "ghost" }
        func clip(_ text: String?) -> String {
            let t = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return t.count > textLimit ? String(t.prefix(textLimit)) + "…" : t
        }
        var checks: [Check] = []
        let commit = nodes(pr["commits"]).first?["commit"] as? [String: Any]
        for node in nodes((commit?["statusCheckRollup"] as? [String: Any])?["contexts"]) {
            if node["__typename"] as? String == "CheckRun" {
                let status = node["status"] as? String
                let conclusion = node["conclusion"] as? String
                let state: String
                if status != "COMPLETED" { state = "pending" }
                else if ["SUCCESS", "NEUTRAL", "SKIPPED"].contains(conclusion ?? "") { state = "passing" }
                else { state = "failing" }
                checks.append(Check(name: (node["name"] as? String) ?? "check", state: state))
            } else {
                let raw = node["state"] as? String
                let state = raw == "SUCCESS" ? "passing" : (raw == "PENDING" || raw == "EXPECTED") ? "pending" : "failing"
                checks.append(Check(name: (node["context"] as? String) ?? "status", state: state))
            }
        }
        // Worst state per name: a check run again keeps its earlier runs in the list.
        let rank = ["failing": 2, "pending": 1, "passing": 0]
        var worst: [String: String] = [:]
        var order: [String] = []
        for check in checks {
            if worst[check.name] == nil { order.append(check.name) }
            if (rank[check.state] ?? 0) >= (rank[worst[check.name] ?? "passing"] ?? 0) { worst[check.name] = check.state }
        }
        let open = order.compactMap { name in worst[name].flatMap { $0 == "passing" ? nil : Check(name: name, state: $0) } }
        let passing = order.filter { worst[$0] == "passing" }.count
        let reviews = nodes(pr["reviews"]).compactMap { node -> Note? in
            let body = clip(node["body"] as? String)
            let state = node["state"] as? String
            // A bare "commented" review with no text says nothing its threads do not.
            if body.isEmpty, state == "COMMENTED" { return nil }
            return Note(author: login(node), at: node["submittedAt"] as? String, state: state, body: body)
        }
        let comments = nodes(pr["comments"]).map {
            Note(author: login($0), at: $0["createdAt"] as? String, body: clip($0["body"] as? String))
        }
        let threads = nodes(pr["reviewThreads"]).filter { $0["isResolved"] as? Bool != true }.flatMap { thread in
            nodes(thread["comments"]).map {
                Note(author: login($0), at: $0["createdAt"] as? String, path: thread["path"] as? String,
                     line: thread["line"] as? Int, body: clip($0["body"] as? String))
            }
        }
        let state = ((pr["state"] as? String) ?? "").lowercased()
        return BoardPullRequestDetail(
            repository: slug, number: number, url: "https://github.com/\(slug)/pull/\(number)",
            title: (pr["title"] as? String) ?? "", state: state, draft: pr["isDraft"] as? Bool ?? false,
            mergeable: pr["mergeable"] as? String, reviewDecision: pr["reviewDecision"] as? String,
            branch: pr["headRefName"] as? String, checks: open, passingChecks: passing, reviews: reviews, comments: comments, openThreads: threads)
    }
}
