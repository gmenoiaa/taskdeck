import Foundation

/// Asks GitHub about repositories and pull requests through the `gh` command, and clones with it.
/// Nothing here depends on which tool runs the agent sessions.
enum GitHub {
    struct PullRequest: Hashable {
        let number: Int
        /// "open", "merged" or "closed".
        let state: String
        var draft = false
    }

    struct PullRequestDetail: Hashable {
        let number: Int
        let title: String
        /// The description as written, Markdown and all.
        let body: String
        /// "open", "merged" or "closed".
        let state: String
        let draft: Bool
        let createdAt: Date?
        let mergedAt: Date?
        let closedAt: Date?

        /// What happened to it in the period, latest first: "merged", then "opened".
        func events(in period: DateInterval) -> [(String, Date)] {
            var out: [(String, Date)] = []
            if let mergedAt, period.contains(mergedAt) { out.append(("merged", mergedAt)) }
            else if let closedAt, state == "closed", period.contains(closedAt) { out.append(("closed without merging", closedAt)) }
            if let createdAt, period.contains(createdAt) { out.append(("opened", createdAt)) }
            return out
        }
    }

    /// A comment's text on one line without Markdown's signs, for a banner or a popover. HTML
    /// comments are what review apps hide their markers in.
    static func plain(_ body: String) -> String {
        body.replacingOccurrences(of: "(?s)<!--.*?-->", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\*\\*|__|`|(?m)^#+\\s*", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// What people said on a pull request: reviews, comments and open review threads by someone
    /// other than the developer's own GitHub accounts and the pull request's author. Bots (CI,
    /// code scanners, review apps) are left out of the items: the agent deals with them, and they
    /// comment on every push. Their review threads still count in `unresolved`.
    struct PullRequestFeedback: Hashable {
        struct Item: Hashable {
            enum Kind: Hashable { case approved, changesRequested, comment }
            let id: String
            let kind: Kind
            let author: String
            let body: String
            let at: Date
            /// Written in a review thread, which `unresolved` counts.
            var inThread = false

            var plain: String { GitHub.plain(body) }
        }
        let number: Int
        /// "open", "merged" or "closed".
        let state: String
        let approved: Bool
        let changesRequested: Bool
        /// Oldest first.
        let items: [Item]
        /// The last push, or the developer's last comment or reply, whichever is later.
        let answeredAt: Date?
        /// Review threads nobody marked resolved, whoever wrote in them (`TaskPullRequest.unresolved`).
        var unresolved = 0
        /// The new issues SonarQube says are open; nil when it has not commented.
        var sonarIssues: Int?

        /// What came after the last push or reply and still asks something of the developer.
        /// An approval asks nothing, and it settles what the same reviewer wrote before it:
        /// someone who commented and then approved is not waiting for an answer.
        var waiting: [Item] {
            var approvedAt: [String: Date] = [:]
            for item in items where item.kind == .approved { approvedAt[item.author] = item.at }
            return items.filter { item in
                item.kind != .approved && item.at > (answeredAt ?? .distantPast)
                    && item.at > (approvedAt[item.author] ?? .distantPast)
            }
        }
    }

    /// The open issues in SonarQube's comments, oldest comment first; nil when none gives a number.
    /// A passed quality gate can still have some. Read from the comment, not from its check: the
    /// check goes with every push until the next analysis, and the issues do not. A repository of
    /// several SonarQube projects gets a comment for each, and only the last one of each counts.
    static func sonarIssues(in comments: [[String: Any]]) -> Int? {
        func first(_ pattern: String, in text: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[range])
        }
        var open: [String: Int] = [:]
        for comment in comments {
            guard let who = comment["author"] as? [String: Any], who["__typename"] as? String == "Bot",
                  (who["login"] as? String)?.lowercased().hasPrefix("sonar") == true,
                  let body = comment["body"] as? String else { continue }
            // A failed gate lists what failed in place of the count: its check says the rest.
            open[first("[?&]id=([^&)\\s]+)", in: body) ?? ""] = first("\\[(\\d+) New issues?\\]", in: body).flatMap { Int($0) }
        }
        return open.isEmpty ? nil : open.values.reduce(0, +)
    }

    /// Everything one question to GitHub says about a pull request.
    struct PullRequestReport: Hashable {
        let detail: PullRequestDetail
        let feedback: PullRequestFeedback
        let runs: CheckRuns
        let conflict: Bool
        let headSha: String?
        /// "passing", "failing" or "pending"; nil when the last commit has no checks.
        var checks: String? { runs.state }
    }

    /// The last commit's checks, counted from the checks themselves. GitHub's own summary says
    /// "failure" for a gate that waits for somebody's approval, also while the tests still run.
    struct CheckRuns: Hashable {
        /// Names, each once: a check run again is listed twice.
        private(set) var failed: [String] = []
        /// Still running, or waiting for a person.
        private(set) var unfinished: [String] = []
        private(set) var passed: [String] = []
        /// "passing", "failing" or "pending"; nil when there are no checks.
        let state: String?

        /// From the GraphQL `statusCheckRollup` contexts.
        init(_ nodes: [[String: Any]]) {
            for node in nodes {
                if node["__typename"] as? String == "CheckRun" {
                    let name = node["name"] as? String ?? "check"
                    guard node["status"] as? String == "COMPLETED" else { unfinished.append(name); continue }
                    switch node["conclusion"] as? String {
                    case "FAILURE", "TIMED_OUT", "STARTUP_FAILURE": failed.append(name)
                    // Waiting for a person, not failed.
                    case "ACTION_REQUIRED": unfinished.append(name)
                    case "SUCCESS", "NEUTRAL": passed.append(name)
                    // Skipped; and cancelled, which is usually a run a newer one replaced.
                    default: break
                    }
                } else {
                    let name = node["context"] as? String ?? "status"
                    switch node["state"] as? String {
                    case "FAILURE", "ERROR": failed.append(name)
                    case "PENDING", "EXPECTED": unfinished.append(name)
                    default: passed.append(name)
                    }
                }
            }
            state = nodes.isEmpty ? nil : !failed.isEmpty ? "failing" : !unfinished.isEmpty ? "pending" : "passing"
            func once(_ names: [String], not others: [String] = []) -> [String] {
                var seen = Set(others)
                return names.filter { seen.insert($0).inserted }
            }
            failed = once(failed)
            unfinished = once(unfinished, not: failed)
            passed = once(passed, not: failed + unfinished)
        }
    }

    // MARK: Repositories

    /// "owner/name" from what was typed: that itself, a github.com address or an ssh one.
    /// Nil for anything else.
    static func slug(_ typed: String) -> String? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        var isAddress = false
        if let at = text.range(of: "github.com:") ?? text.range(of: "github.com/") {
            text = String(text[at.upperBound...])
            isAddress = true
        } else if text.contains(":") {
            return nil
        }
        let parts = text.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        // A pasted page address goes on after the name ("/tree/main", "/pull/3").
        guard parts.count == 2 || (isAddress && parts.count > 2) else { return nil }
        var name = parts[1]
        if name.hasSuffix(".git") { name.removeLast(4) }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let plain = { (part: String) in
            !part.isEmpty && part != "." && part != ".." && part.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) }
        }
        return plain(parts[0]) && plain(name) ? "\(parts[0])/\(name)" : nil
    }

    /// Clones a GitHub repository into a new folder of `parent` and returns the folder.
    /// `account` is the `gh` user the clone runs as; empty means gh's active account.
    static func clone(slug: String, into parent: String, account: String?) async throws -> String {
        guard let gh = executable else {
            throw ToolFailure.failed("The gh command was not found, and the clone is made with it. Install it with “brew install gh”.")
        }
        let name = slug.split(separator: "/").last.map(String.init) ?? slug
        let path = try Sessions.newDirectoryPath(named: name, in: parent)
        // A large repository takes far longer than anything else asked of a command.
        guard let reply = await run(gh, ["repo", "clone", slug, path], account: account, timeout: 1800) else {
            throw ToolFailure.failed("gh could not be started.")
        }
        guard reply.status == 0 else {
            if reply.status == 9, let account, !account.isEmpty {
                throw ToolFailure.failed("gh has no token for \(account). Run “gh auth login” in a terminal.")
            }
            throw ToolFailure.failed(Shell.message(reply, tool: "gh"))
        }
        return path
    }

    /// The repositories `account` can clone as "owner/name": its own, those shared with it and its
    /// organisations', most recently pushed first, archived ones left out. `account` empty means
    /// gh's active account.
    static func repositories(account: String?) async throws -> [String] {
        guard let gh = executable else {
            throw ToolFailure.failed("The gh command was not found. Install it with “brew install gh”.")
        }
        // GraphQL: the REST list takes several times longer for an account in large organisations.
        // Both affiliation arguments are needed, or organisation repositories are missed.
        let query = """
            query($endCursor: String) { viewer { repositories(first: 100, after: $endCursor, isArchived: false, \
            affiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER], \
            ownerAffiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER], \
            orderBy: {field: PUSHED_AT, direction: DESC}) { nodes { nameWithOwner } pageInfo { hasNextPage endCursor } } } }
            """
        let args = ["api", "graphql", "--paginate", "-f", "query=\(query)",
                    "--jq", ".data.viewer.repositories.nodes[].nameWithOwner"]
        guard let reply = await run(gh, args, account: account, timeout: 120) else {
            throw ToolFailure.failed("gh could not be started.")
        }
        guard reply.status == 0 else {
            if reply.status == 9, let account, !account.isEmpty {
                throw ToolFailure.failed("gh has no token for \(account). Run “gh auth login” in a terminal.")
            }
            throw ToolFailure.failed(Shell.message(reply, tool: "gh"))
        }
        var seen = Set<String>()
        return (String(data: reply.out, encoding: .utf8) ?? "")
            .split(whereSeparator: \.isNewline).map(String.init)
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// Fetches a pull request's head into the repository at `path`, so a worktree can start from
    /// the code under review. Returns the ref to base the worktree on. The ref is a remote-tracking
    /// one of its own, so no local branch is made or moved.
    static func fetchPullRequest(_ number: Int, in path: String, account: String?) async throws -> String {
        let git = "/usr/bin/git"
        let args = ["-C", path, "fetch", "origin", "+refs/pull/\(number)/head:refs/remotes/origin/pr/\(number)"]
        // Never a password prompt: there is no terminal to answer it, and the fetch would hang.
        let quiet = ["GIT_TERMINAL_PROMPT": "0"]
        let reply: Shell.Result
        if let account, !account.isEmpty, let gh = executable {
            // As in `run`: the token goes from gh's keyring to git inside the shell. It only
            // counts when git asks gh for credentials (gh auth setup-git); an ssh remote ignores it.
            let script = "T=\"$(\"$0\" auth token --user \"$1\")\"; [ -n \"$T\" ] || exit 9; shift; GH_TOKEN=\"$T\" exec \(git) \"$@\""
            reply = try await Shell.run("/bin/sh", ["-c", script, gh, account] + args, environment: quiet, timeout: 600)
            if reply.status == 9 {
                throw ToolFailure.failed("gh has no token for \(account). Run “gh auth login” in a terminal.")
            }
        } else {
            reply = try await Shell.run(git, args, environment: quiet, timeout: 600)
        }
        guard reply.status == 0 else { throw ToolFailure.failed(Shell.message(reply, tool: "git")) }
        return "origin/pr/\(number)"
    }

    // MARK: Accounts

    /// The github.com accounts signed in to the `gh` command. Empty when gh is missing or says nothing.
    static func accounts() async -> [String] {
        guard let gh = executable,
              let reply = try? await Shell.run(gh, ["auth", "status", "--json", "hosts"]),
              let json = (try? JSONSerialization.jsonObject(with: reply.out)) as? [String: Any],
              let hosts = json["hosts"] as? [String: Any],
              let accounts = hosts["github.com"] as? [[String: Any]] else { return [] }
        return accounts.compactMap { $0["login"] as? String }
    }

    /// The GitHub logins of the accounts gh is signed in to, the developer's own. Empty when gh
    /// is missing or did not answer.
    static func logins() async -> Set<String> {
        guard let gh = executable, let reply = try? await Shell.run(gh, ["auth", "status", "--json", "hosts"], timeout: 30),
              let root = (try? JSONSerialization.jsonObject(with: reply.out)) as? [String: Any],
              let hosts = root["hosts"] as? [String: Any] else { return [] }
        let accounts = hosts.values.compactMap { $0 as? [[String: Any]] }.flatMap { $0 }
        return Set(accounts.compactMap { ($0["login"] as? String)?.lowercased() })
    }

    // MARK: Pull requests

    /// Asks GitHub for the pull requests of a branch, all of them: a branch reused after a merge
    /// has several. Nil means the question could not be asked (gh missing, no token, no network);
    /// an empty list means GitHub answered and there is none.
    static func pullRequests(slug: String, branch: String, account: String?) async -> [PullRequest]? {
        guard let gh = executable else { return nil }
        let list = ["pr", "list", "--repo", slug, "--head", branch, "--state", "all",
                    "--json", "number,state,isDraft", "--limit", "10"]
        guard let reply = await run(gh, list, account: account), reply.status == 0,
              let rows = (try? JSONSerialization.jsonObject(with: reply.out)) as? [[String: Any]] else { return nil }
        return rows.compactMap { row -> PullRequest? in
            guard let number = row["number"] as? Int, let state = row["state"] as? String else { return nil }
            return PullRequest(number: number, state: state.lowercased(), draft: row["isDraft"] as? Bool ?? false)
        }
    }

    /// An open pull request the developer wrote, as the search across an account lists it.
    struct OpenPullRequest: Hashable {
        /// "owner/name" on github.com.
        let slug: String
        let number: Int
        let title: String
        let body: String
        /// The branch it would merge from.
        let branch: String
        let draft: Bool
        let createdAt: Date?

        var id: String { "\(slug.lowercased())#\(number)" }
    }

    private static let openQuery = """
    query { viewer { pullRequests(first: 100, states: OPEN, orderBy: { field: CREATED_AT, direction: DESC }) { nodes {
      number title body headRefName isDraft createdAt repository { nameWithOwner }
    } } } }
    """

    /// The open pull requests the account wrote, in any repository, newest first and a hundred
    /// at most. Nil when gh is missing or GitHub did not answer; empty when it has none.
    static func openPullRequests(account: String?) async -> [OpenPullRequest]? {
        guard let gh = executable,
              let reply = await run(gh, ["api", "graphql", "-f", "query=\(openQuery)"], account: account, timeout: 60),
              reply.status == 0 else { return nil }
        return openPullRequests(from: reply.out)
    }

    /// Reads the answer to `openQuery`. Nil when it is not one.
    static func openPullRequests(from data: Data) -> [OpenPullRequest]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let viewer = (root["data"] as? [String: Any])?["viewer"] as? [String: Any],
              let nodes = (viewer["pullRequests"] as? [String: Any])?["nodes"] as? [Any] else { return nil }
        let iso = ISO8601DateFormatter()
        // A pull request in a repository the token may no longer read comes back as null.
        return nodes.compactMap { $0 as? [String: Any] }.compactMap { row in
            guard let number = row["number"] as? Int,
                  let slug = (row["repository"] as? [String: Any])?["nameWithOwner"] as? String else { return nil }
            return OpenPullRequest(slug: slug, number: number, title: row["title"] as? String ?? "",
                                   body: row["body"] as? String ?? "", branch: row["headRefName"] as? String ?? "",
                                   draft: row["isDraft"] as? Bool ?? false,
                                   createdAt: (row["createdAt"] as? String).flatMap(iso.date))
        }
    }

    /// The one a session's badge is about: the one still open, else a merged one.
    static func current(_ found: [PullRequest]) -> PullRequest? {
        found.first { $0.state == "open" } ?? found.first { $0.state == "merged" } ?? found.first
    }

    /// A pull request's title, draft flag and dates, for the code review's sheet. Nil when gh is missing or GitHub did not answer.
    static func pullRequestDetail(_ url: URL, account: String?) async -> PullRequestDetail? {
        guard let gh = executable else { return nil }
        let args = ["pr", "view", url.absoluteString, "--json", "number,title,body,state,isDraft,createdAt,mergedAt,closedAt"]
        guard let reply = await run(gh, args, account: account), reply.status == 0,
              let row = (try? JSONSerialization.jsonObject(with: reply.out)) as? [String: Any],
              let number = row["number"] as? Int, let state = row["state"] as? String else { return nil }
        let iso = ISO8601DateFormatter()
        // GitHub sends an empty string (or the zero date) for what has not happened yet.
        func date(_ key: String) -> Date? {
            (row[key] as? String).flatMap { iso.date(from: $0) }.flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
        }
        return PullRequestDetail(number: number, title: row["title"] as? String ?? "",
                                 body: row["body"] as? String ?? "", state: state.lowercased(),
                                 draft: row["isDraft"] as? Bool ?? false, createdAt: date("createdAt"),
                                 mergedAt: date("mergedAt"), closedAt: date("closedAt"))
    }

    private static let feedbackQuery = """
    query($owner: String!, $name: String!, $number: Int!) { repository(owner: $owner, name: $name) { pullRequest(number: $number) {
      number state reviewDecision author { login }
      title body isDraft createdAt mergedAt closedAt mergeable
      commits(last: 1) { nodes { commit { oid committedDate statusCheckRollup { contexts(first: 100) { nodes {
        __typename ... on CheckRun { name status conclusion } ... on StatusContext { context state }
      } } } } } }
      reviews(last: 50) { nodes { id state body submittedAt author { __typename login } } }
      comments(last: 50) { nodes { id body createdAt author { __typename login } } }
      reviewThreads(last: 100) { nodes { isResolved start: comments(first: 1) { nodes { author { login } } } comments(last: 1) { nodes { id body createdAt author { __typename login } } } } }
    } } }
    """

    /// Reads a pull request: its state, title and dates, the last commit's checks, whether it
    /// conflicts, and its reviews and comments. `mine` holds the developer's GitHub logins,
    /// lowercased. Nil when gh is missing or GitHub did not answer.
    static func pullRequestReport(slug: String, number: Int, account: String?, mine: Set<String>) async -> PullRequestReport? {
        let parts = slug.split(separator: "/").map(String.init)
        guard let gh = executable, parts.count == 2 else { return nil }
        let args = ["api", "graphql", "-F", "owner=\(parts[0])", "-F", "name=\(parts[1])", "-F", "number=\(number)",
                    "-f", "query=\(feedbackQuery)"]
        guard let reply = await run(gh, args, account: account), reply.status == 0,
              let root = (try? JSONSerialization.jsonObject(with: reply.out)) as? [String: Any],
              let pr = ((root["data"] as? [String: Any])?["repository"] as? [String: Any])?["pullRequest"] as? [String: Any]
        else { return nil }
        return pullRequestReport(from: pr, number: number, mine: mine)
    }

    /// Reads the answer to `feedbackQuery`. Nil when it is not one.
    static func pullRequestReport(from pr: [String: Any], number: Int, mine: Set<String>) -> PullRequestReport? {
        guard let state = pr["state"] as? String else { return nil }
        let iso = ISO8601DateFormatter()
        func nodes(_ object: Any?) -> [[String: Any]] { (object as? [String: Any])?["nodes"] as? [[String: Any]] ?? [] }
        let author = ((pr["author"] as? [String: Any])?["login"] as? String)?.lowercased()
        let me = mine.union([author].compactMap { $0 })

        var items: [PullRequestFeedback.Item] = []
        var answered = nodes(pr["commits"]).compactMap { (($0["commit"] as? [String: Any])?["committedDate"] as? String).flatMap(iso.date) }.max()
        // Everything written, by whom and when: the developer's own count as answers.
        func take(_ node: [String: Any], date key: String, kind: PullRequestFeedback.Item.Kind?, inThread: Bool = false) {
            guard let who = node["author"] as? [String: Any], let login = who["login"] as? String,
                  let at = (node[key] as? String).flatMap(iso.date), let id = node["id"] as? String else { return }
            if me.contains(login.lowercased()) {
                answered = max(answered ?? at, at)
                return
            }
            guard who["__typename"] as? String == "User", let kind else { return }
            items.append(.init(id: id, kind: kind, author: login,
                               body: (node["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines), at: at, inThread: inThread))
        }
        // Each reviewer's last verdict; GitHub lists reviews oldest first.
        var decisions: [String: String] = [:]
        for review in nodes(pr["reviews"]) {
            let body = (review["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let kind: PullRequestFeedback.Item.Kind?
            switch review["state"] as? String {
            case "APPROVED": kind = .approved
            case "CHANGES_REQUESTED": kind = .changesRequested
            // A review with no text only wraps line comments, which come with their threads.
            case "COMMENTED": kind = body.isEmpty ? nil : .comment
            default: kind = nil
            }
            take(review, date: "submittedAt", kind: kind)
            if let state = review["state"] as? String, state == "APPROVED" || state == "CHANGES_REQUESTED",
               let login = (review["author"] as? [String: Any])?["login"] as? String, !me.contains(login.lowercased()) {
                decisions[login] = state
            }
        }
        for comment in nodes(pr["comments"]) { take(comment, date: "createdAt", kind: .comment) }
        // As news, a thread counts by its last comment, and only while it is open. Whether it is
        // dealt with is GitHub's to say, not the date's: one nobody resolved still stands after a
        // push or a reply, and a review bot's stands like anybody's. Only the developer's own
        // remarks on their code, with nobody else in them, ask for nothing.
        var unresolved = 0
        for thread in nodes(pr["reviewThreads"]) where thread["isResolved"] as? Bool != true {
            for comment in nodes(thread["comments"]) { take(comment, date: "createdAt", kind: .comment, inThread: true) }
            let writers = (nodes(thread["start"]) + nodes(thread["comments"]))
                .map { (($0["author"] as? [String: Any])?["login"] as? String)?.lowercased() ?? "" }
            if writers.contains(where: { !me.contains($0) }) { unresolved += 1 }
        }
        // GitHub's own verdict where the repository requires reviews; otherwise each reviewer's last say.
        let decision = pr["reviewDecision"] as? String
        let changes = decision == "CHANGES_REQUESTED" || (decision == nil && decisions.values.contains("CHANGES_REQUESTED"))
        let approved = !changes && (decision == "APPROVED" || (decision == nil && decisions.values.contains("APPROVED")))
        let feedback = PullRequestFeedback(number: pr["number"] as? Int ?? number, state: state.lowercased(),
                                           approved: approved, changesRequested: changes,
                                           items: items.sorted { $0.at < $1.at }, answeredAt: answered, unresolved: unresolved,
                                           sonarIssues: sonarIssues(in: nodes(pr["comments"])))
        func date(_ key: String) -> Date? { (pr[key] as? String).flatMap(iso.date) }
        let detail = PullRequestDetail(number: feedback.number, title: pr["title"] as? String ?? "",
                                       body: pr["body"] as? String ?? "", state: feedback.state,
                                       draft: pr["isDraft"] as? Bool ?? false, createdAt: date("createdAt"),
                                       mergedAt: date("mergedAt"), closedAt: date("closedAt"))
        let commit = nodes(pr["commits"]).last?["commit"] as? [String: Any]
        let runs = CheckRuns(nodes((commit?["statusCheckRollup"] as? [String: Any])?["contexts"]))
        return PullRequestReport(detail: detail, feedback: feedback, runs: runs,
                                 conflict: pr["mergeable"] as? String == "CONFLICTING", headSha: commit?["oid"] as? String)
    }

    // MARK: Running gh

    static var executable: String? {
        ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static let operatorQuery = """
    query($owner: String!, $name: String!, $number: Int!) { repository(owner: $owner, name: $name) { pullRequest(number: $number) {
      number title state isDraft mergeable reviewDecision headRefName author { login }
      commits(last: 1) { nodes { commit { oid statusCheckRollup { state contexts(first: 100) { nodes {
        __typename ... on CheckRun { name status conclusion } ... on StatusContext { context state }
      } } } } } }
      reviews(last: 20) { nodes { state body submittedAt author { login } } }
      comments(last: 20) { nodes { body createdAt author { login } } }
      reviewThreads(last: 50) { nodes { isResolved path line comments(last: 3) { nodes { body createdAt author { login } } } } }
    } } }
    """

    /// A pull request as the operator reads it (`board pr`): checks by name, reviews, comments and
    /// open review threads. Only read. Nil when gh is missing or GitHub did not answer.
    static func pullRequestForOperator(slug: String, number: Int, account: String?) async -> [String: Any]? {
        let parts = slug.split(separator: "/").map(String.init)
        guard let gh = executable, parts.count == 2 else { return nil }
        let args = ["api", "graphql", "-F", "owner=\(parts[0])", "-F", "name=\(parts[1])", "-F", "number=\(number)",
                    "-f", "query=\(operatorQuery)"]
        guard let reply = await run(gh, args, account: account), reply.status == 0,
              let root = (try? JSONSerialization.jsonObject(with: reply.out)) as? [String: Any] else { return nil }
        return ((root["data"] as? [String: Any])?["repository"] as? [String: Any])?["pullRequest"] as? [String: Any]
    }

    /// The commit a merged pull request became, and the branch it was merged into. Read only.
    static func mergeCommit(slug: String, number: Int, account: String?) async -> (sha: String, base: String)? {
        guard let gh = executable else { return nil }
        guard let reply = await run(gh, ["api", "repos/\(slug)/pulls/\(number)", "--jq", ".merge_commit_sha + \" \" + .base.ref"],
                                    account: account), reply.status == 0 else { return nil }
        let parts = String(decoding: reply.out, as: UTF8.self).split(separator: " ").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count == 2, parts[0].count >= 7, !parts[1].isEmpty else { return nil }
        return (parts[0], parts[1])
    }

    struct WorkflowRun: Equatable {
        var headSha: String
        var createdAt: Date
        var updatedAt: Date
    }

    /// The latest successful runs of a workflow on a branch, by its name or file. A branch with a
    /// "*" is a pattern: a release by tag has the tag as its branch ("prod-*"). Read only.
    static func successfulRuns(slug: String, workflow: String, branch: String, account: String?) async -> [WorkflowRun]? {
        guard let gh = executable else { return nil }
        let pattern = branch.contains("*")
        let args = ["run", "list", "-R", slug, "--workflow", workflow] + (pattern ? [] : ["--branch", branch])
            + ["--status", "success", "--limit", pattern ? "50" : "20", "--json", "headSha,headBranch,createdAt,updatedAt,event"]
        guard let reply = await run(gh, args, account: account), reply.status == 0 else { return nil }
        return parseRuns(reply.out, on: pattern ? branch : nil)
    }

    static func parseRuns(_ data: Data, on pattern: String? = nil) -> [WorkflowRun]? {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        let iso = ISO8601DateFormatter()
        return rows.compactMap { row in
            // A pull request's run is on its own head, which has the base merged in: not a deploy.
            if (row["event"] as? String)?.hasPrefix("pull_request") == true { return nil }
            if let pattern, fnmatch(pattern, row["headBranch"] as? String ?? "", 0) != 0 { return nil }
            guard let sha = row["headSha"] as? String, let created = (row["createdAt"] as? String).flatMap(iso.date) else { return nil }
            return WorkflowRun(headSha: sha, createdAt: created, updatedAt: (row["updatedAt"] as? String).flatMap(iso.date) ?? created)
        }
    }

    private static let deploymentsQuery = """
    query($owner: String!, $name: String!, $environment: String!) { repository(owner: $owner, name: $name) {
      deployments(environments: [$environment], first: 30, orderBy: {field: CREATED_AT, direction: DESC}) { nodes {
        commitOid createdAt latestStatus { state createdAt }
      } }
    } }
    """

    /// The latest successful deployments to a GitHub environment, whoever made them (Vercel, a
    /// workflow with an `environment`). Read only.
    static func successfulDeployments(slug: String, environment: String, account: String?) async -> [WorkflowRun]? {
        let parts = slug.split(separator: "/").map(String.init)
        guard let gh = executable, parts.count == 2 else { return nil }
        // `-f` sends the name as text: `-F` would read "@name" as a file and "1" as a number.
        let args = ["api", "graphql", "-f", "owner=\(parts[0])", "-f", "name=\(parts[1])", "-f", "environment=\(environment)",
                    "-f", "query=\(deploymentsQuery)"]
        guard let reply = await run(gh, args, account: account), reply.status == 0 else { return nil }
        return parseDeployments(reply.out)
    }

    /// GitHub marks a deployment inactive once a newer one replaced it, so both say it went through.
    static func parseDeployments(_ data: Data) -> [WorkflowRun]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let repository = (root["data"] as? [String: Any])?["repository"] as? [String: Any],
              let rows = (repository["deployments"] as? [String: Any])?["nodes"] as? [[String: Any]] else { return nil }
        let iso = ISO8601DateFormatter()
        return rows.compactMap { row in
            guard let status = row["latestStatus"] as? [String: Any], ["SUCCESS", "INACTIVE"].contains(status["state"] as? String ?? ""),
                  let sha = row["commitOid"] as? String, let created = (row["createdAt"] as? String).flatMap(iso.date) else { return nil }
            return WorkflowRun(headSha: sha, createdAt: created, updatedAt: (status["createdAt"] as? String).flatMap(iso.date) ?? created)
        }
    }

    /// What the repository's own signs (`Repository.deploySigns`) show: per sign, its latest
    /// successes. Nil when GitHub did not answer for one of them. Read only.
    static func deploys(of repository: Repository, base: String, account: String?) async -> [String: [WorkflowRun]]? {
        var signs: [String: [WorkflowRun]] = [:]
        let branch = Repository.text(repository.deployBranch) ?? base
        for name in repository.workflowNames {
            guard let list = await successfulRuns(slug: repository.slug, workflow: name, branch: branch, account: account) else { return nil }
            signs["workflow " + name] = list
        }
        for name in repository.environmentNames {
            guard let list = await successfulDeployments(slug: repository.slug, environment: name, account: account) else { return nil }
            signs["environment " + name] = list
        }
        return signs
    }

    /// When those signs showed a merge in production; nil when they did not yet. Read only.
    static func deployedAt(slug: String, signs: [String: [WorkflowRun]], commit: String, mergedAt: Date, account: String?) async -> Date? {
        var known: [String: Bool] = [:]
        for list in signs.values {
            // Oldest first, and no further than the first with the merge: the later ones say nothing more.
            for run in list.filter({ $0.createdAt >= mergedAt }).sorted(by: { $0.createdAt < $1.createdAt }) {
                if known[run.headSha] == nil {
                    known[run.headSha] = await contains(slug: slug, head: run.headSha, commit: commit, account: account)
                }
                if known[run.headSha] == true { break }
            }
        }
        return OperatorProduction.deployed(runs: signs, mergedAt: mergedAt) { known[$0] ?? nil }
    }

    /// Whether `head` has `commit` in its history (the same commit, or after it). Read only.
    static func contains(slug: String, head: String, commit: String, account: String?) async -> Bool? {
        guard let gh = executable else { return nil }
        guard let reply = await run(gh, ["api", "repos/\(slug)/compare/\(commit)...\(head)", "--jq", ".status"], account: account),
              reply.status == 0 else { return nil }
        let status = String(decoding: reply.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return status == "ahead" || status == "identical"
    }

    /// Runs gh as the given account, or as gh's active one when none is given.
    static func run(_ gh: String, _ args: [String], account: String?,
                    timeout: TimeInterval = 180) async -> Shell.Result? {
        guard let account, !account.isEmpty else { return try? await Shell.run(gh, args, timeout: timeout) }
        // The token goes from gh's keyring to gh inside the shell; this app never reads it.
        // Without a token nothing is asked: gh would silently answer as the active account.
        let script = "T=\"$(\"$0\" auth token --user \"$1\")\"; [ -n \"$T\" ] || exit 9; shift; GH_TOKEN=\"$T\" exec \"$0\" \"$@\""
        return try? await Shell.run("/bin/sh", ["-c", script, gh, account] + args, timeout: timeout)
    }
}

// MARK: Checkouts

/// The git worktrees this app makes itself, for a runner that has no command for it.
extension GitHub {
    /// The remote's default branch as the checkout already knows it ("origin/main"), read without
    /// asking the remote. Nil when the checkout has no `origin/HEAD`.
    static func defaultBase(of repo: String) async -> String? {
        let reply = try? await Shell.run("/usr/bin/git", ["-C", repo, "symbolic-ref", "--short", "refs/remotes/origin/HEAD"], timeout: 10)
        guard let reply, reply.status == 0 else { return nil }
        let name = (String(data: reply.out, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// A new worktree at `path` on a new branch. Without `base` it starts from the remote's default
    /// branch, fetched first when the remote answers, and from the repository's own HEAD when
    /// there is no remote.
    static func addWorktree(repo: String, path: String, branch: String, from base: String?) async throws {
        var args = ["-C", repo, "worktree", "add", "-b", branch, path]
        if let base {
            args.append(base)
        } else {
            _ = try? await Shell.run("/usr/bin/git", ["-C", repo, "fetch", "--quiet", "origin"], timeout: 30)
            let head = try? await Shell.run("/usr/bin/git", ["-C", repo, "rev-parse", "--verify", "--quiet", "refs/remotes/origin/HEAD"], timeout: 10)
            // Not tracking it: a push from the new branch must never be aimed at the default branch.
            if head?.status == 0 { args += ["--no-track", "origin/HEAD"] }
        }
        let reply = try await Shell.run("/usr/bin/git", args)
        guard reply.status == 0 else {
            throw ToolFailure.failed("The checkout could not be made: " + Shell.message(reply, tool: "git"))
        }
    }

    /// Removes a worktree this app made. Only one inside a repository's ".claude/worktrees" is
    /// touched; git refuses one with uncommitted changes unless `force`. Its branch goes only if
    /// it is merged.
    static func removeCheckout(_ folder: String, force: Bool) async throws {
        guard let range = folder.range(of: checkoutMarker), FileManager.default.fileExists(atPath: folder) else { return }
        let repo = String(folder[..<range.lowerBound])
        let branch = await branch(at: folder)
        let reply = try await Shell.run("/usr/bin/git", ["-C", repo, "worktree", "remove"] + (force ? ["--force"] : []) + [folder])
        guard reply.status == 0 else {
            throw ToolFailure.failed("The checkout was kept: " + Shell.message(reply, tool: "git"))
        }
        if !branch.isEmpty { _ = try? await Shell.run("/usr/bin/git", ["-C", repo, "branch", "-d", branch], timeout: 10) }
    }

    /// Where Claude Code and this app keep a repository's worktrees.
    static let checkoutMarker = "/.claude/worktrees/"

    /// The branch checked out in a folder; empty for none, or for a folder that is not there.
    static func branch(at folder: String) async -> String {
        guard FileManager.default.fileExists(atPath: folder),
              let reply = try? await Shell.run("/usr/bin/git", ["-C", folder, "branch", "--show-current"], timeout: 10),
              reply.status == 0 else { return "" }
        return String(data: reply.out, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func isRepository(_ folder: String) async -> Bool {
        let reply = try? await Shell.run("/usr/bin/git", ["-C", folder, "rev-parse", "--git-dir"], timeout: 10)
        return reply?.status == 0
    }
}
