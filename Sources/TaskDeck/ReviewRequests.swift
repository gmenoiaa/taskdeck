import Foundation

/// A pull request somebody asked the user to review, on one of their GitHub accounts.
struct ReviewRequest: Codable, Equatable, Identifiable {
    /// "owner/name" on github.com.
    let slug: String
    let number: Int
    let title: String
    let author: String
    /// The `gh` account it was asked of: a private repository answers only to that one.
    let account: String
    /// Asked of the account by name, not only of a team it is in.
    let direct: Bool
    /// The teams it was asked of, when not asked by name.
    var teams: [String] = []

    var id: String { "\(slug.lowercased())#\(number)" }
    var pullRequest: CodeReview.PullRequest { CodeReview.PullRequest(slug: slug, number: number) }
    var link: URL? { URL(string: pullRequest.url) }

    /// Who asks, and of whom when it is not the user by name.
    var asks: String {
        let who = author.isEmpty ? "Somebody" : author
        if direct { return "\(who) asks for your review" }
        return teams.isEmpty ? "\(who) asks your team for a review" : "\(who) asks \(teams.joined(separator: ", ")) for a review"
    }

    /// What `ReviewRequests.seen` keeps: being asked by name after one's team was is news.
    fileprivate var mark: String { direct ? id : id + Self.teamMark }
    fileprivate static let teamMark = " team"
}

/// The review requests already seen, so each is told once, and the ones told that still stand.
/// Synced as one record ("reviews") that only the lead Mac moves on, like the assigned tickets.
struct ReviewRequests: Codable, Equatable {
    /// By GitHub account, the `ReviewRequest.mark` of every request standing at the last look. By
    /// account, since the Macs need not be signed in to the same ones: a Mac that takes over as
    /// lead must not forget what it cannot ask about.
    var seen: [String: [String]] = [:]
    /// Told to the user and still asked for: what the bell lists. Not the whole backlog, which
    /// in a busy organisation is dozens nobody expects this user to take.
    var open: [ReviewRequest] = []

    var isEmpty: Bool { seen.isEmpty && open.isEmpty }

    /// Takes an account's full answer and returns what is news in it. The first look at an
    /// account only takes note. A request that went (reviewed, merged, taken back) is forgotten,
    /// so being asked again is news again.
    mutating func update(account: String, found: [ReviewRequest], teams: Bool) -> [ReviewRequest] {
        let before = seen[account].map(Set.init)
        let elsewhere = Set(seen.filter { $0.key != account }.values.flatMap { $0 })
        seen[account] = found.map(\.mark).sorted()
        let standing = Set(found.map(\.id))
        open.removeAll { $0.account == account && !standing.contains($0.id) }
        guard let before else { return [] }
        let fresh = found.filter { request in
            (request.direct || teams) && !before.contains(request.mark) && !before.contains(request.id)
                && !elsewhere.contains(request.mark) && !elsewhere.contains(request.id)
        }
        let ids = Set(fresh.map(\.id))
        open = open.filter { !ids.contains($0.id) } + fresh
        return fresh
    }

    /// The account a pull request's review was asked of, when one was.
    func account(for pullRequest: CodeReview.PullRequest) -> String? {
        let id = "\(pullRequest.slug.lowercased())#\(pullRequest.number)"
        return seen.keys.sorted().first { seen[$0]?.contains(id) == true }
            ?? seen.keys.sorted().first { seen[$0]?.contains(id + ReviewRequest.teamMark) == true }
    }
}

extension GitHub {
    // `review-requested` covers the account's teams too; `user-review-requested` would not.
    private static let reviewRequestQuery = """
    query { search(type: ISSUE, first: 100, query: "is:pr is:open archived:false review-requested:@me sort:created-desc") { nodes {
      ... on PullRequest { number title author { __typename login } repository { nameWithOwner }
        reviewRequests(first: 50) { nodes { requestedReviewer { __typename ... on User { login } ... on Team { name } } } } }
    } } }
    """

    /// The open pull requests waiting for the account's review, a hundred at most, without the
    /// ones bots opened. Nil when gh is missing or GitHub did not answer in full.
    static func reviewRequests(account: String) async -> [ReviewRequest]? {
        guard let gh = executable,
              let reply = await run(gh, ["api", "graphql", "-f", "query=\(reviewRequestQuery)"], account: account, timeout: 60),
              reply.status == 0 else { return nil }
        return reviewRequests(from: reply.out, account: account)
    }

    /// Reads the answer to `reviewRequestQuery`. Nil when it is not one.
    static func reviewRequests(from data: Data, account: String) -> [ReviewRequest]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let search = (root["data"] as? [String: Any])?["search"] as? [String: Any],
              let nodes = search["nodes"] as? [Any] else { return nil }
        return nodes.compactMap { $0 as? [String: Any] }.compactMap { row in
            guard let number = row["number"] as? Int,
                  let slug = (row["repository"] as? [String: Any])?["nameWithOwner"] as? String else { return nil }
            // A deleted account comes back as no author at all.
            let author = row["author"] as? [String: Any]
            guard author?["__typename"] as? String != "Bot" else { return nil }
            let asked = ((row["reviewRequests"] as? [String: Any])?["nodes"] as? [Any] ?? [])
                .compactMap { ($0 as? [String: Any])?["requestedReviewer"] as? [String: Any] }
            let direct = asked.contains { ($0["login"] as? String)?.caseInsensitiveCompare(account) == .orderedSame }
            return ReviewRequest(slug: slug, number: number, title: row["title"] as? String ?? "",
                                 author: author?["login"] as? String ?? "", account: account, direct: direct,
                                 teams: direct ? [] : asked.compactMap { $0["name"] as? String })
        }
    }
}

extension AppStore {
    static let reviewPrefix = "review-"
    /// More new ones than this at once come as one banner.
    private static let reviewBanners = 3

    /// Asks every GitHub account gh is signed in to which reviews wait for the user, and tells
    /// about the new ones. Only on the lead Mac: the others get the list by sync.
    func refreshReviewRequests() async {
        guard isLead, !refreshingReviewRequests else { return }
        guard notify.reviewRequests else {
            // Turned on again, it starts with a first look rather than with everything since.
            if !reviewRequests.isEmpty {
                reviewRequests = ReviewRequests()
                save()
            }
            return
        }
        refreshingReviewRequests = true
        defer { refreshingReviewRequests = false }
        await waitForFirstSync()
        var answers: [(account: String, found: [ReviewRequest])] = []
        for account in await GitHub.accounts() {
            // One that did not answer keeps its last list; the next round asks it again.
            if let found = await GitHub.reviewRequests(account: account) { answers.append((account, found)) }
        }
        // Asking takes seconds: the setting, or which Mac leads, may have changed meanwhile.
        guard isLead, notify.reviewRequests else { return }
        // Worked out after the last answer, on the list as it is now: one cleared meanwhile stays cleared.
        var list = reviewRequests
        var fresh: [ReviewRequest] = []
        for (account, found) in answers {
            fresh += list.update(account: account, found: found, teams: notify.reviewRequestsTeams)
        }
        guard list != reviewRequests else { return }
        reviewRequests = list
        save()
        tell(fresh)
    }

    /// Just launched or woken, this Mac may not have heard yet what another one told meanwhile,
    /// and would tell it again. The first sync takes a few seconds.
    func waitForFirstSync() async {
        guard syncEnabled else { return }
        let settling = 30 - Date().timeIntervalSince(max(launchedAt, wokeAt ?? .distantPast))
        if settling > 0 { try? await Task.sleep(for: .seconds(settling)) }
    }

    private func tell(_ fresh: [ReviewRequest]) {
        guard fresh.count <= Self.reviewBanners else {
            let lines = fresh.prefix(4).map { "\($0.pullRequest.ref) \($0.title)" }.joined(separator: "\n")
            Notifier.send(kind: .pullRequests, title: "\(fresh.count) pull requests wait for your review",
                          body: lines + (fresh.count > 4 ? "\n…" : ""), opens: [.reviews])
            return
        }
        for request in fresh {
            Notifier.send(kind: .pullRequests, title: "Review requested: \(request.pullRequest.ref)", subtitle: request.title,
                          body: "\(request.asks) in \(request.slug).", link: request.link, opens: [.link],
                          review: Runners.anyAvailable ? request.pullRequest.url : nil)
        }
    }

    /// The requests the bell lists: told, still asked for, and with no review started for them
    /// (the Reviews tab lists that one, until it is cleaned up). A card the user made of the pull
    /// request counts too, but not in a Done column: the review is still asked for.
    var reviewRequestsPending: [ReviewRequest] {
        guard !reviewRequests.open.isEmpty else { return [] }
        let underWay = Set(tasks.lazy.filter { !$0.archived && ($0.isReview || self.role(of: $0.status) != .done) }
            .compactMap { CodeReview.pullRequest($0.url) }.map { "\($0.slug.lowercased())#\($0.number)" })
        return reviewRequests.open.filter { !underWay.contains($0.id) }
    }
}
