import Foundation

/// A session the user asked another Mac to start, from the Start session or the review sheet. It
/// travels on its task through sync, and only the Mac it names acts on it. It holds names and
/// text, never a path, a Claude home or a command: that Mac starts the session with its own
/// settings for the space, as if the user had filled in the sheet there.
struct SessionRequest: Codable, Hashable {
    var id = UUID()
    /// `Machine.id` of the Mac that starts it.
    var host: String
    var requestedAt = Date()
    /// `SessionRunner.id` and `AgentKind.id`, among what that Mac published.
    var runner: String
    var agent: String
    var repoName: String
    /// "owner/name" on github.com, when known. Names can repeat; the slug cannot.
    var repoSlug: String?
    /// Clone `repoSlug` when that Mac does not have it yet.
    var clone = false
    /// The worktree's name, also the base of its branch name.
    var name: String
    var prompt: String
    var comment: String
    /// The pull request whose code the checkout starts from, fetched on that Mac.
    var pullRequest: Int?
    /// A review of somebody else's pull request: its repository does not become the space's own.
    var review = false
    /// Why that Mac could not start it. Nil while it waits.
    var error: String?
}

extension AppStore {
    /// This Mac's runners, with their agents and repositories, as the other Macs' sheets offer them.
    var publishedRunners: [PublishedRunner] {
        // One that waits for somebody at this Mac is not offered to the others.
        Runners.all.filter { $0.isAvailable && $0.capabilities.contains(.startsAlone) }.map { runner in
            let repos = Set(knownRepos.filter { $0.runner == runner.id }.map { PublishedRepo(name: $0.name, slug: $0.slug) })
            return PublishedRunner(id: runner.id, label: runner.label, agents: runner.agents.map(\.id),
                                   repos: repos.sorted { ($0.name.lowercased(), $0.key) < ($1.name.lowercased(), $1.key) })
        }
    }

    /// The other Macs that take session requests, by name. A Mac with no runner is left out:
    /// it could only say no.
    var startTargets: [(id: String, name: String)] {
        hosts.filter { $0.key != Machine.id && !($0.value.runners ?? []).isEmpty }
            .sorted { ($0.value.name, $0.key) < ($1.value.name, $1.key) }
            .map { ($0.key, $0.value.name) }
    }

    func publishedRunners(of host: String) -> [PublishedRunner] { hosts[host]?.runners ?? [] }

    /// Whether a Mac was heard from recently enough to pick a request up soon.
    func isLive(_ host: String) -> Bool { host == Machine.id || liveHosts[host] != nil }

    /// Leaves the request on the task. The save syncs it to its Mac within seconds when that Mac
    /// is reachable, and at the next sync otherwise.
    func requestStart(_ request: SessionRequest, for id: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].startRequest = request
        save()
        if request.host == Machine.id { Task { await runStartRequests() } }
    }

    func retryStartRequest(for id: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id }), tasks[i].startRequest != nil else { return }
        tasks[i].startRequest?.error = nil
        save()
        Task { await runStartRequests() }
    }

    /// Gives the request to another Mac, or to this one. It keeps its id: a Mac that started it
    /// already knows.
    func moveStartRequest(to host: String, for id: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id }), tasks[i].startRequest != nil else { return }
        tasks[i].startRequest?.host = host
        tasks[i].startRequest?.error = nil
        save()
        Task { await runStartRequests() }
    }

    func cancelStartRequest(for id: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].startRequest = nil
        save()
    }

    /// Whether a request should be started here: it names this Mac, waits, and was not started
    /// already. A merge can bring a started request back, from a copy of the task edited on another
    /// Mac before it heard; the session's mark tells.
    nonisolated static func shouldStart(_ task: TaskItem) -> Bool {
        guard !task.archived, let request = task.startRequest, request.host == Machine.id, request.error == nil else { return false }
        return !(task.sessions ?? []).contains { $0.request == request.id }
    }

    /// Starts the requests the user left for this Mac, oldest first.
    func runStartRequests() async {
        guard !processingRequests else { return }
        let waiting = tasks.filter { $0.startRequest?.host == Machine.id && $0.startRequest?.error == nil }
            .sorted { ($0.startRequest?.requestedAt ?? .distantPast) < ($1.startRequest?.requestedAt ?? .distantPast) }
        guard !waiting.isEmpty else { return }
        processingRequests = true
        defer { processingRequests = false }
        for item in waiting {
            // Everything below awaits; the request may have been cancelled or moved meanwhile.
            guard let task = task(item.id), let request = task.startRequest,
                  request.host == Machine.id, request.error == nil else { continue }
            guard Self.shouldStart(task) else {
                if !task.archived { clearRequest(request.id, on: task.id) }
                continue
            }
            do {
                let (session, repoId) = try await start(request, for: task)
                clearRequest(request.id, on: task.id)
                // Recorded even when the request was cancelled meanwhile: the session runs.
                addSession(session, to: task.id, repoId: repoId,
                           githubAccount: project(task.projectId)?.githubAccount ?? "", remember: !request.review)
            } catch {
                guard let i = tasks.firstIndex(where: { $0.id == task.id }), tasks[i].startRequest?.id == request.id else { continue }
                tasks[i].startRequest?.error = error.localizedDescription
                save()
                if notify.sessions {
                    Notifier.send(kind: .sessions, title: "Session not started on \(machineName)",
                                  body: "\(task.displayRef) \(task.title)".trimmingCharacters(in: .whitespaces)
                                    + "\n\(error.localizedDescription)", task: task.id)
                }
            }
        }
    }

    private func clearRequest(_ request: UUID, on id: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id }), tasks[i].startRequest?.id == request else { return }
        tasks[i].startRequest = nil
        save()
    }

    /// Does here what the sheet does on the Mac it was filled in on, with this Mac's settings for
    /// the repository and the space: the Claude home, the GitHub account, the checkouts.
    private func start(_ request: SessionRequest, for task: TaskItem) async throws -> (AgentSession, String) {
        let project = project(task.projectId)
        guard let runner = Runners.find(request.runner), runner.isAvailable else {
            let label = Runners.find(request.runner)?.label ?? request.runner
            throw ToolFailure.failed("\(machineName) does not have \(label).")
        }
        guard runner.capabilities.contains(.startsAlone) else {
            throw ToolFailure.failed("\(runner.label) on \(machineName) waits for somebody there to send the first message.")
        }
        guard let agent = runner.agents.first(where: { $0.id == request.agent }) else {
            throw ToolFailure.failed("\(runner.label) on \(machineName) cannot start \(AgentKind.label(request.agent)).")
        }
        let repos = try await runner.repos()
        var repo = Self.repository(named: request.repoName, slug: request.repoSlug, among: repos)
        if repo == nil, request.clone, let slug = request.repoSlug {
            let owned = project.map { p in repos.filter(p.owns) } ?? []
            let parent = Sessions.usualParent(of: owned.isEmpty ? repos : owned) ?? "~"
            repo = try await Sessions.cloneRepository(slug: slug, into: parent, account: launchSettings(project, slug: slug).account, runner: runner)
        }
        guard let repo else {
            throw ToolFailure.failed("\(runner.label) on \(machineName) does not have \(request.repoSlug ?? request.repoName).")
        }
        var settings = launchSettings(project, slug: repo.slug)
        // A review's repository is somebody else's: the account that was asked can read it for certain.
        if request.review, let slug = request.repoSlug, let number = request.pullRequest,
           let asked = reviewRequests.account(for: CodeReview.PullRequest(slug: slug, number: number)) {
            settings.account = asked
        }
        var base = settings.base
        if let number = request.pullRequest {
            base = try await GitHub.fetchPullRequest(number, in: repo.path, account: settings.account)
        }
        var session = try await runner.start(SessionLaunch(
            repo: repo, name: request.name, agent: agent, prompt: request.prompt, comment: request.comment,
            home: settings.home, githubAccount: settings.account, baseBranch: base))
        session.request = request.id
        return (session, repo.id)
    }

    /// The repository a request names. With a slug, only that one: a fork with the same name is
    /// another repository. A repository without a slug can only be told by its name.
    nonisolated static func repository(named name: String, slug: String?, among repos: [SessionRepo]) -> SessionRepo? {
        if let slug {
            return repos.first { $0.slug?.caseInsensitiveCompare(slug) == .orderedSame }
        }
        return repos.first { $0.slug == nil && $0.name.caseInsensitiveCompare(name) == .orderedSame }
            ?? repos.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }
}
