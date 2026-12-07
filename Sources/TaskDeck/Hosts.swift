import Foundation

/// A session as its Mac tells the others about it: enough to show it on their boards, nothing to
/// act on it with. Paths, terminals and Claude homes stay on the Mac that runs it.
struct PublishedSession: Codable, Equatable {
    var id: UUID
    var name: String
    var repoName: String
    var agent: String
    var runner: String?
    var startedAt: Date
    var kind: SessionStatus.Kind
    var tool: String?
    var watching: String?
    var lastMessage: String?
    var ask: String?
    var prNumber: Int?
    var prDraft: Bool?
    var prURL: URL?

    init(_ session: AgentSession, status: SessionStatus?) {
        id = session.id
        name = session.name
        repoName = session.repoName
        agent = session.agent
        runner = session.runner
        startedAt = session.startedAt
        kind = status?.kind ?? .idle
        tool = status?.tool
        watching = status?.watching.map { String($0.prefix(200)) }
        lastMessage = status?.lastMessage.map { String($0.prefix(4000)) }
        ask = status?.ask.map { String($0.prefix(1000)) }
        prNumber = status?.prNumber
        prDraft = status?.prDraft
        prURL = status?.prURL
    }

    /// The session as the other Mac's board shows it: marked with its host, so nothing here tries
    /// to open or remove it. The worktree id is made up and unique, for the views that key on it.
    func session(host: String) -> AgentSession {
        AgentSession(id: id, worktreeId: "remote:\(host):\(id.uuidString)", name: name, repoName: repoName,
                     agent: agent, startedAt: startedAt, runner: runner, host: host)
    }

    var status: SessionStatus {
        SessionStatus(kind: kind, tool: tool, watching: watching, lastMessage: lastMessage, ask: ask, prNumber: prNumber,
                      prDraft: prDraft ?? false, prURL: prURL)
    }
}

/// What one Mac publishes about itself through sync, as the record "host:<Machine.id>". Only that
/// Mac writes it, so two Macs never change the same record.
struct HostState: Codable, Equatable {
    var name: String
    /// By task id.
    var sessions: [String: [PublishedSession]] = [:]
    /// Since when the user has been at this Mac; nil while they are away from it (locked, asleep,
    /// idle). Only this, not why: presence stays the Mac's own business.
    var presentSince: Date?
    /// What the other Macs may ask this one to start (`RemoteStart.swift`). Nil from a build that
    /// cannot take requests, so the sheets do not offer it.
    var runners: [PublishedRunner]?
}

/// A runner this Mac has, as the start sheets of the other Macs list it: names only. Repository
/// ids are left out, since Claude Code's are the folder paths.
struct PublishedRunner: Codable, Equatable {
    var id: String
    var label: String
    /// `AgentKind.id`s, the one to fall back to first.
    var agents: [String]
    var repos: [PublishedRepo]
}

struct PublishedRepo: Codable, Hashable {
    var name: String
    /// "owner/name" on github.com, when the runner knows it.
    var slug: String?

    /// What a request names it by: the slug when there is one, since names can repeat.
    var key: String { slug ?? name }
}

/// Which Mac sends the notices that belong to no one Mac (reminders, assigned tickets, standup,
/// unlogged time, pull requests) and runs the checks that cost API calls. Every Mac works out the
/// same answer from what it knows, so each event is told once.
enum LeadMac {
    /// A Mac not heard from for this long is left out: asleep, off or out of the tailnet.
    static let stale: TimeInterval = 600

    struct Candidate: Equatable {
        var id: String
        var presentSince: Date?
    }

    /// The Mac the user was at most recently, among those they are at; else the background Mac
    /// they chose; else the lowest id, so every Mac picks the same one.
    static func pick(_ candidates: [Candidate], background: String?) -> String? {
        if let present = candidates.filter({ $0.presentSince != nil }).max(by: { ($0.presentSince!, $1.id) < ($1.presentSince!, $0.id) }) {
            return present.id
        }
        if let background, candidates.contains(where: { $0.id == background }) { return background }
        return candidates.map(\.id).min()
    }
}

extension AppStore {
    /// The Mac's name for people: "This Mac" for this one, else what it published.
    func hostName(_ id: String?) -> String {
        guard let id, id != Machine.id else { return "This Mac" }
        return hosts[id]?.name ?? "another Mac"
    }

    /// A Mac's name short enough for a badge, nil when it is still too long to fit beside the status.
    func badgeName(_ id: String?) -> String? {
        let name = Self.shortHostName(hostName(id))
        return name.count <= 16 ? name : nil
    }

    /// "Geiser’s Mac mini" is "Mac mini": every Mac of one person starts the same way.
    nonisolated static func shortHostName(_ name: String) -> String {
        for mark in ["’s ", "'s "] {
            if let range = name.range(of: mark), !name[range.upperBound...].isEmpty {
                return String(name[range.upperBound...])
            }
        }
        return name
    }

    /// The other Mac whose timer runs on this task, if one does.
    func timerHost(of task: TaskItem) -> String? {
        task.entries.first { $0.end == nil && !$0.isLocal }?.machine
    }

    /// This Mac and the other Macs that have published, this Mac first.
    var knownHosts: [(id: String, name: String)] {
        [(Machine.id, "This Mac")] + hosts.sorted { $0.value.name < $1.value.name }.map { ($0.key, $0.value.name) }
    }

    /// This Mac's own sessions with their status, as the other Macs should see them.
    func currentHostState() -> HostState {
        var state = HostState(name: machineName, presentSince: activeSince, runners: publishedRunners)
        for task in tasks where !task.archived {
            let local = sessions(of: task).filter { !$0.isRemote }
            guard !local.isEmpty else { continue }
            state.sessions[task.id.uuidString] = local.map { PublishedSession($0, status: status(of: $0)) }
        }
        return state
    }

    /// Saves when what this Mac publishes changed, so the next sync carries it. Only while sync is
    /// on: with nothing to send it to, a status that changes every few seconds is not worth a save.
    /// The other Macs heard from recently, by sync in either direction.
    var liveHosts: [String: HostState] {
        let now = Date()
        return hosts.filter { id, _ in hostSeen[id].map { now.timeIntervalSince($0) < LeadMac.stale } ?? false }
    }

    /// The Mac that sends shared notices and runs the API checks now; this Mac without sync.
    /// Any Mac heard from counts, not only the ones in this Mac's list: a Mac that is only ever
    /// synced by the others (one shared into another tailnet) lists none.
    var leadMac: String {
        guard syncEnabled else { return Machine.id }
        let candidates = [LeadMac.Candidate(id: Machine.id, presentSince: activeSince)]
            + liveHosts.map { LeadMac.Candidate(id: $0.key, presentSince: $0.value.presentSince) }
        return LeadMac.pick(candidates, background: backgroundHost) ?? Machine.id
    }

    var isLead: Bool { leadMac == Machine.id }

    /// Leading while the user is at no Mac: a banner here goes unseen, but the phone channels
    /// still need the notice, so it is not held back for the user's return.
    var leadsInTheirAbsence: Bool {
        syncEnabled && !liveHosts.isEmpty && activeSince == nil && !liveHosts.values.contains { $0.presentSince != nil }
    }

    func publishHostState() {
        guard syncEnabled else { return }
        let state = currentHostState()
        guard state != publishedHost else { return }
        publishedHost = state
        save()
    }
}

extension PublishedRepo {
    /// As a repository of this Mac's sheets would be, for the lookups they share: which space it
    /// belongs to (by GitHub organisation only, since ids differ per Mac) and which one a ticket
    /// names. It has no path and no runner id of its own: nothing here can start anything in it.
    func sessionRepo(runner: String) -> SessionRepo {
        let owner = slug.flatMap { $0.split(separator: "/").first.map(String.init) }
        return SessionRepo(id: key, name: name, path: "", owner: owner, slug: slug, runner: runner)
    }
}
