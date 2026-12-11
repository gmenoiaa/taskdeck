import Foundation

/// Another ticket a ticket points to, with that ticket's status, so the operator can tell
/// whether a task waits on something still open. Read only for `board ticket` and the scout's
/// first message; never saved.
struct TicketRelation: Codable, Equatable {
    enum Kind: String, Codable {
        /// This ticket cannot be done before that one.
        case blockedBy
        /// That ticket waits on this one.
        case blocks
        case parent, child
        /// Redmine's order without a block: this one comes after that one.
        case follows
        case precedes
        case related
    }

    var kind: Kind
    var ref: String
    var title: String?
    var status: String?
    /// The tracker counts it as finished (closed, done, merged). Nil when it does not say.
    var closed: Bool?
    var url: String?
    /// The tracker's own words for the link, where they say more than `kind` ("is cloned by").
    var label: String?
    /// The task on the board that is this ticket, when there is one in a shared space.
    var task: UUID?
}

enum TicketRelations {
    /// The relations of a task's ticket, read from its tracker. Empty for a tracker or a ticket
    /// that has none to read.
    static func fetch(project: Project, task: TaskItem) async throws -> [TicketRelation] {
        switch project.kind {
        case .redmine:
            guard let id = Int(task.ref), let client = RedmineClient(project: project) else { return [] }
            return try await redmine(id: id, client: client)
        case .jira:
            guard !task.ref.isEmpty, let base = TicketFetcher.jiraBaseURL(project),
                  let token = Keychain.get(account: project.keychainAccount), !token.isEmpty else { return [] }
            let key = task.ref.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? task.ref
            let json = try await HTTP.getJSON("\(base)/rest/api/2/issue/\(key)?fields=issuelinks,parent,subtasks",
                                              headers: TicketFetcher.jiraHeaders(project: project, token: token))
            let fields = ((json as? [String: Any])?["fields"] as? [String: Any]) ?? [:]
            return jira(fields: fields, base: base)
        case .github:
            guard let p = TicketFetcher.githubParts(task.url) else { return [] }
            return try await github(api: p.api, owner: p.owner, repo: p.repo, number: p.number,
                                    headers: TicketFetcher.githubAuthHeaders(token: Keychain.get(account: project.keychainAccount)))
        case .other:
            return []
        }
    }

    // MARK: Redmine

    private static func redmine(id: Int, client: RedmineClient) async throws -> [TicketRelation] {
        let headers = ["X-Redmine-API-Key": client.apiKey]
        let json = try await HTTP.getJSON("\(client.baseURL)/issues/\(id).json?include=relations,children", headers: headers)
        let issue = ((json as? [String: Any])?["issue"] as? [String: Any]) ?? [:]
        var found = redmine(issue: issue, id: id)
        guard !found.isEmpty else { return [] }
        // The relations name only the other ticket's number: its subject and status are asked
        // for in one more request.
        let ids = found.compactMap { Int($0.ref.dropFirst()) }
        let list = try? await HTTP.getJSON(
            "\(client.baseURL)/issues.json?issue_id=\(ids.map(String.init).joined(separator: ","))&status_id=*&limit=100",
            headers: headers)
        let others = ((list as? [String: Any])?["issues"] as? [[String: Any]]) ?? []
        for i in found.indices {
            guard let other = others.first(where: { "#\(($0["id"] as? Int) ?? 0)" == found[i].ref }) else { continue }
            let status = other["status"] as? [String: Any]
            found[i].title = other["subject"] as? String
            found[i].status = status?["name"] as? String
            found[i].closed = status?["is_closed"] as? Bool
        }
        for i in found.indices { found[i].url = "\(client.baseURL)/issues/\(found[i].ref.dropFirst())" }
        return found
    }

    /// Redmine's relations, turned to this ticket's side: a relation is stored once, from the
    /// ticket that holds it, so one where this ticket is `issue_to_id` reads the other way round.
    static func redmine(issue: [String: Any], id: Int) -> [TicketRelation] {
        var found: [TicketRelation] = []
        for relation in (issue["relations"] as? [[String: Any]]) ?? [] {
            guard let from = relation["issue_id"] as? Int, let to = relation["issue_to_id"] as? Int,
                  var type = relation["relation_type"] as? String else { continue }
            let other: Int
            if from == id {
                other = to
            } else {
                other = from
                let reversed = ["blocks": "blocked", "blocked": "blocks", "precedes": "follows", "follows": "precedes",
                                "duplicates": "duplicated", "duplicated": "duplicates",
                                "copied_to": "copied_from", "copied_from": "copied_to"]
                type = reversed[type] ?? type
            }
            let kind: TicketRelation.Kind
            switch type {
            case "blocked": kind = .blockedBy
            case "blocks": kind = .blocks
            case "follows": kind = .follows
            case "precedes": kind = .precedes
            default: kind = .related
            }
            found.append(TicketRelation(kind: kind, ref: "#\(other)",
                                        label: kind == .related ? type.replacingOccurrences(of: "_", with: " ") : nil))
        }
        if let parent = (issue["parent"] as? [String: Any])?["id"] as? Int {
            found.append(TicketRelation(kind: .parent, ref: "#\(parent)"))
        }
        for child in (issue["children"] as? [[String: Any]]) ?? [] {
            guard let number = child["id"] as? Int else { continue }
            found.append(TicketRelation(kind: .child, ref: "#\(number)", title: child["subject"] as? String))
        }
        return found
    }

    // MARK: Jira

    /// Jira's links, parent and subtasks. A link holds `inwardIssue` when the other ticket is
    /// on the inward side, and the type's `inward` words then describe this ticket ("is blocked by").
    static func jira(fields: [String: Any], base: String) -> [TicketRelation] {
        func relation(_ kind: TicketRelation.Kind, _ issue: [String: Any], label: String? = nil) -> TicketRelation? {
            guard let key = issue["key"] as? String else { return nil }
            let f = issue["fields"] as? [String: Any]
            let status = f?["status"] as? [String: Any]
            let category = (status?["statusCategory"] as? [String: Any])?["key"] as? String
            return TicketRelation(kind: kind, ref: key, title: f?["summary"] as? String, status: status?["name"] as? String,
                                  closed: category.map { $0 == "done" }, url: "\(base)/browse/\(key)", label: label)
        }
        var found: [TicketRelation] = []
        for link in (fields["issuelinks"] as? [[String: Any]]) ?? [] {
            let type = link["type"] as? [String: Any]
            if let other = link["inwardIssue"] as? [String: Any] {
                let words = (type?["inward"] as? String) ?? "relates to"
                if let r = relation(jiraKind(words, inward: true), other, label: words) { found.append(r) }
            } else if let other = link["outwardIssue"] as? [String: Any] {
                let words = (type?["outward"] as? String) ?? "relates to"
                if let r = relation(jiraKind(words, inward: false), other, label: words) { found.append(r) }
            }
        }
        if let parent = fields["parent"] as? [String: Any], let r = relation(.parent, parent) { found.append(r) }
        for sub in (fields["subtasks"] as? [[String: Any]]) ?? [] {
            if let r = relation(.child, sub) { found.append(r) }
        }
        return found
    }

    /// Link types are named by each Jira; the words are what is common to them.
    private static func jiraKind(_ words: String, inward: Bool) -> TicketRelation.Kind {
        let lower = words.lowercased()
        if lower.contains("blocked by") || lower.contains("depends on") { return .blockedBy }
        if lower.contains("blocks") || lower.contains("is depended on") || lower.contains("is a dependency") { return .blocks }
        return .related
    }

    // MARK: GitHub

    private static func github(api: String, owner: String, repo: String, number: Int,
                               headers: [String: String]) async throws -> [TicketRelation] {
        let path = "\(api)/repos/\(owner)/\(repo)/issues/\(number)"
        let issue = (try await HTTP.getJSON(path, headers: headers) as? [String: Any]) ?? [:]
        // The issue says how many of each there are, so only the lists that have something are read.
        let dependencies = issue["issue_dependencies_summary"] as? [String: Any]
        let subs = issue["sub_issues_summary"] as? [String: Any]
        var found: [TicketRelation] = []
        func list(_ suffix: String) async -> [[String: Any]] {
            ((try? await HTTP.getJSON("\(path)/\(suffix)", headers: headers)) as? [[String: Any]]) ?? []
        }
        if ((dependencies?["blocked_by"] as? Int) ?? 0) > 0 {
            found += await list("dependencies/blocked_by?per_page=100").compactMap { githubRelation(.blockedBy, $0, repo: repo) }
        }
        if ((dependencies?["blocking"] as? Int) ?? 0) > 0 {
            found += await list("dependencies/blocking?per_page=100").compactMap { githubRelation(.blocks, $0, repo: repo) }
        }
        if let parent = issue["parent_issue_url"] as? String, !parent.isEmpty,
           let other = (try? await HTTP.getJSON(parent, headers: headers)) as? [String: Any],
           let r = githubRelation(.parent, other, repo: repo) {
            found.append(r)
        }
        if ((subs?["total"] as? Int) ?? 0) > 0 {
            found += await list("sub_issues?per_page=100").compactMap { githubRelation(.child, $0, repo: repo) }
        }
        return found
    }

    /// An issue as GitHub lists it, named "repo#12" like the board's own references.
    static func githubRelation(_ kind: TicketRelation.Kind, _ issue: [String: Any], repo: String) -> TicketRelation? {
        guard let number = issue["number"] as? Int else { return nil }
        var name = repo
        if let address = issue["repository_url"] as? String {
            let parts = address.split(separator: "/").suffix(2).map(String.init)
            if parts.count == 2 { name = parts[1] }
        }
        let state = issue["state"] as? String
        return TicketRelation(kind: kind, ref: "\(name)#\(number)", title: issue["title"] as? String,
                              status: state, closed: state.map { $0 == "closed" },
                              url: issue["html_url"] as? String)
    }
}
