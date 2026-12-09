import SwiftUI

/// Starts an agent session for a task in the space's runner: a new checkout of the chosen repository
/// with an agent that receives the ticket as its first message.
struct StartSessionView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let taskId: UUID
    /// The ticket as fetched from the tracker. Without it the prompt has only the title and link.
    let detail: TicketDetail?

    @State private var repos: [SessionRepo] = []
    /// The `SessionRunner.id` the session starts in; the space's choice until changed here.
    @State private var runnerId = ""
    /// A repository's id in that runner, or one of the `Self.clone` / `Self.folder` / `Self.existing` choices below.
    @State private var repoId = ""
    /// What to clone, as typed: "owner/name" or a github.com address.
    @State private var cloneSource = ""
    @State private var folderName = ""
    /// Whether the new folder starts as a git repository. Remembered between sessions.
    @AppStorage("newFolderGit") private var folderGit = true
    /// Where the clone or the new folder goes, as typed. Suggested from where the repositories are.
    @State private var parent = ""
    /// What `start` is doing, shown beside the spinner.
    @State private var progress = ""
    /// An `AgentKind.id`; the space's choice until changed here.
    @State private var agent = ""
    @State private var name = ""
    @State private var claudeHome = ""
    @State private var githubAccount = ""
    @State private var prompt = ""
    @State private var loading = true
    @State private var starting = false
    @State private var error: String?
    /// The `Machine.id` of the Mac that starts the session. Another Mac gets a `SessionRequest`.
    @State private var host = Machine.id
    /// On another Mac: a `PublishedRepo.key`, or `Self.clone`.
    @State private var remoteRepo = ""

    /// Picker choices that make a repository instead of naming one. No runner's ids start with "+".
    private static let clone = "+clone"
    private static let folder = "+folder"
    /// A folder already on this Mac that the runner does not list yet. `parent` holds its path.
    private static let existing = "+existing"

    private var task: TaskItem? { store.task(taskId) }
    private var project: Project? { store.project(task?.projectId) }
    private var repo: SessionRepo? { repos.first { $0.id == repoId } }
    private var runner: any SessionRunner { Runners.resolve(runnerId.isEmpty ? nil : runnerId) }
    private var agentKind: AgentKind { AgentKind.find(agent) ?? runner.agents.first ?? .claude }
    /// The agent the space or the app asks for, when this runner cannot start it.
    private var unavailableAgent: String? {
        let wanted = project?.sessionAgent ?? store.sessionAgent
        return runner.agents.contains { $0.id == wanted } ? nil : AgentKind.label(wanted)
    }
    /// The space's own repositories come first in the list; the rest stay reachable below them.
    private var spaceRepos: [SessionRepo] {
        guard let project else { return [] }
        return repos.filter(project.owns)
    }
    private var otherRepos: [SessionRepo] {
        guard let project else { return repos }
        return repos.filter { !project.owns($0) }
    }
    private var homeTyped: String { claudeHome.trimmingCharacters(in: .whitespaces) }
    /// Whether the session can be given a Claude home: the agent has one and the runner passes it on.
    private var takesHome: Bool { agentKind.homeVariable != nil && runner.capabilities.contains(.accounts) }
    private var promptProblem: String? { isRemote ? nil : runner.promptProblem(prompt) }
    /// A home that was typed but is not a directory. An empty field is fine: Claude's default.
    private var homeMissing: Bool {
        takesHome && !homeTyped.isEmpty && Sessions.resolvedHome(homeTyped) == nil
    }
    private var cloneSlug: String? { GitHub.slug(cloneSource) }
    /// The folder the clone or the new folder would be, or why it cannot be made. Nil while the
    /// name is still empty, so nothing is complained about before the user typed.
    private var destination: Result<String, Error>? {
        let name: String
        switch repoId {
        case Self.clone:
            guard let slug = cloneSlug else { return nil }
            name = String(slug.split(separator: "/").last ?? "")
        case Self.folder:
            name = folderName.trimmingCharacters(in: .whitespaces)
            if name.isEmpty { return nil }
        case Self.existing:
            if parent.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
            return Result {
                guard let path = Sessions.resolvedDirectory(parent) else {
                    throw ToolFailure.failed("“\(parent)” is not a folder on this Mac.")
                }
                return path
            }
        default: return nil
        }
        return Result { try Sessions.newDirectoryPath(named: name, in: parent) }
    }
    private var hasRepository: Bool {
        if repo != nil { return true }
        if case .success = destination { return true }
        return false
    }
    private var isRemote: Bool { host != Machine.id }
    private var remoteRunners: [PublishedRunner] { store.publishedRunners(of: host) }
    private var remoteRunner: PublishedRunner? { remoteRunners.first { $0.id == runnerId } }
    /// The other Mac's repositories as this Mac's lookups know them (`PublishedRepo.sessionRepo`).
    private var remoteRepos: [SessionRepo] { (remoteRunner?.repos ?? []).map { $0.sessionRepo(runner: runnerId) } }
    /// The same build runs there, so its runner can do what this Mac's of the same id can.
    private var remoteCanClone: Bool { Runners.find(runnerId)?.capabilities.contains(.addRepository) ?? false }
    private var runnerLabel: String { isRemote ? remoteRunner?.label ?? runner.label : runner.label }
    private var remoteReady: Bool {
        guard let remoteRunner, remoteRunner.agents.contains(agent) else { return false }
        return remoteRepo == Self.clone ? cloneSlug != nil : remoteRepos.contains { $0.id == remoteRepo }
    }
    private var canStart: Bool {
        if isRemote {
            return !starting && remoteReady && !name.trimmingCharacters(in: .whitespaces).isEmpty
                && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return !starting && hasRepository && !homeMissing && promptProblem == nil
            && !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Start session in \(runnerLabel)" + (isRemote ? " on \(store.hostName(host))" : ""))
                    .font(.title3.weight(.semibold))
                if let task {
                    Text("\(task.displayRef) \(task.title)").foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .padding(14)
            Divider()

            Form {
                RunOnPicker(host: $host)
                    .onChange(of: host) { Task { await hostChanged() } }
                if isRemote {
                    remoteFields
                } else {
                    localFields
                }
                TextField("Worktree name", text: $name)
                    .help("\(runnerLabel) creates a new checkout with this name. Its branch name is based on it.")
                Section("First message to the agent") {
                    TextEditor(text: $prompt)
                        .font(.callout.monospaced())
                        .frame(minHeight: 220)
                    if let promptProblem {
                        Text(promptProblem).font(.caption).foregroundStyle(.red)
                    }
                    Text("Read it before you start: the ticket text was written by other people, and the agent can run commands in the repository. Your private notes are not included.")
                        .font(.caption).foregroundStyle(.secondary)
                    if !isRemote { RunnerNotes.Send(runner: runner) }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .safeAreaInset(edge: .bottom, spacing: 0) {
              VStack(alignment: .leading, spacing: 0) {
                // Above the buttons, not in the form: at the form's end it sat below the first
                // message, out of sight, and a failed start looked like nothing had happened.
                if let error {
                    HStack(alignment: .firstTextBaseline) {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red).textSelection(.enabled)
                            .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if repos.isEmpty && !isRemote && !loading {
                            Button("Try Again") { Task { await loadRepos() } }.tint(nil)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.bar)
                }
                HStack {
                    if starting {
                        ProgressView().controlSize(.small)
                        Text(progress).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Start") { Task { await start() } }
                        .keyboardShortcut(.defaultAction)
                        .primaryGlass()
                        .disabled(!canStart)
                }
                .actionBar()
              }
            }
        }
        .frame(width: 600, height: 640)
        .task { await prepare() }
    }

    /// What only this Mac can fill in: its repositories and folders, its Claude homes.
    @ViewBuilder private var localFields: some View {
                if Runners.hasChoice {
                    Picker("Run in", selection: $runnerId) {
                        ForEach(Runners.all, id: \.id) { Text($0.label).tag($0.id) }
                    }
                    .onChange(of: runnerId) { Task { await runnerChanged() } }
                }
                Picker("Repository", selection: $repoId) {
                    if repoId.isEmpty { Text(loading ? "Loading…" : "Choose…").tag("") }
                    if spaceRepos.isEmpty {
                        ForEach(repos) { Text($0.name).tag($0.id) }
                    } else {
                        Section(project?.name ?? "This space") {
                            ForEach(spaceRepos) { Text($0.name).tag($0.id) }
                        }
                        Section("Other repositories") {
                            ForEach(otherRepos) { Text($0.name).tag($0.id) }
                        }
                    }
                    if runner.capabilities.contains(.addRepository) {
                        Divider()
                        Text("Clone from GitHub…").tag(Self.clone)
                        Text("New folder…").tag(Self.folder)
                        // Orca adds existing folders in its own window; another runner takes them here.
                        if runner.id != OrcaRunner.id { Text("Existing folder…").tag(Self.existing) }
                    }
                }
                .disabled(loading)
                if repoId == Self.clone {
                    TextField("GitHub repository", text: $cloneSource, prompt: Text("owner/name or its address"))
                        .help("It is cloned with gh, as the GitHub account chosen below, and added to \(runner.label).")
                    if !cloneSource.trimmingCharacters(in: .whitespaces).isEmpty, cloneSlug == nil {
                        Text("Type it as owner/name, or paste its github.com address.")
                            .font(.caption).foregroundStyle(.red)
                    }
                    GitHubRepositoryList(account: githubAccount, typed: $cloneSource, runnerLabel: runner.label,
                                         added: repos) { repoId = $0.id }
                } else if repoId == Self.folder {
                    TextField("Folder name", text: $folderName)
                        .help("An empty folder is created and added to \(runner.label).")
                    Toggle("Start a git repository in it", isOn: $folderGit)
                        .help("On: git init with one empty commit and no remote, so each session gets its own checkout and branch. Add a remote later with “git remote add”. Off: a plain folder, and sessions work in the folder itself.")
                }
                if repoId == Self.clone || repoId == Self.folder || repoId == Self.existing {
                    LabeledContent(repoId == Self.clone ? "Clone into" : repoId == Self.folder ? "Create in" : "Folder") {
                        HStack(spacing: 6) {
                            TextField("Parent folder", text: $parent, prompt: Text("~/Workspace"))
                                .labelsHidden()
                            Button("Choose…") { chooseParent() }.tint(nil)
                        }
                    }
                    switch destination {
                    case .success(let path):
                        Text(path).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    case .failure(let problem):
                        Text(problem.localizedDescription).font(.caption).foregroundStyle(.red)
                    case nil:
                        EmptyView()
                    }
                }
                Picker("Agent", selection: $agent) {
                    if agent.isEmpty { Text("Loading…").tag("") }
                    ForEach(runner.agents, id: \.id) { Text($0.label).tag($0.id) }
                }
                if let unavailableAgent {
                    Text("\(runner.label) cannot start \(unavailableAgent), the default for this space, so \(agentKind.label) is chosen instead.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if takesHome {
                    TextField("Claude home", text: $claudeHome, prompt: Text("~/.claude (default)"))
                        .help("The directory Claude Code keeps its settings, MCP servers and logs in. Remembered for this space.")
                    if homeMissing {
                        Text("“\(homeTyped)” is not a directory on this Mac.")
                            .font(.caption).foregroundStyle(.red)
                    }
                }
                GitHubAccountPicker(selection: $githubAccount)
                RunnerNotes.Accounts(runner: runner)
    }

    /// Another Mac's runners, agents and repositories, as it published them. Its folders and
    /// Claude homes are its own, so they are not asked for here.
    @ViewBuilder private var remoteFields: some View {
        if remoteRunners.isEmpty {
            Text("\(store.hostName(host)) has published no runner.").font(.caption).foregroundStyle(.red)
        }
        if remoteRunners.count > 1 {
            Picker("Run in", selection: $runnerId) {
                ForEach(remoteRunners, id: \.id) { Text($0.label).tag($0.id) }
            }
            .onChange(of: runnerId) { remoteRunnerChanged() }
        }
        Picker("Repository", selection: $remoteRepo) {
            if remoteRepo.isEmpty { Text("Choose…").tag("") }
            let own = project.map { p in remoteRepos.filter(p.owns) } ?? []
            if own.isEmpty {
                ForEach(remoteRepos) { Text($0.name).tag($0.id) }
            } else {
                Section(project?.name ?? "This space") {
                    ForEach(own) { Text($0.name).tag($0.id) }
                }
                Section("Other repositories") {
                    ForEach(remoteRepos.filter { r in !own.contains(r) }) { Text($0.name).tag($0.id) }
                }
            }
            if remoteCanClone {
                Divider()
                Text("Clone from GitHub…").tag(Self.clone)
            }
        }
        if remoteRepo == Self.clone {
            TextField("GitHub repository", text: $cloneSource, prompt: Text("owner/name or its address"))
                .help("\(store.hostName(host)) clones it with gh, as the space's GitHub account there, and adds it to \(runnerLabel).")
            if !cloneSource.trimmingCharacters(in: .whitespaces).isEmpty, cloneSlug == nil {
                Text("Type it as owner/name, or paste its github.com address.")
                    .font(.caption).foregroundStyle(.red)
            }
        }
        Picker("Agent", selection: $agent) {
            if !(remoteRunner?.agents.contains(agent) ?? false) { Text("Choose…").tag(agent) }
            ForEach(remoteRunner?.agents ?? [], id: \.self) { Text(AgentKind.label($0)).tag($0) }
        }
    }

    private func prepare() async {
        if let task {
            name = Sessions.worktreeName(ref: task.ref, title: detail?.subject ?? task.title)
            prompt = Sessions.prompt(task: task, project: project, detail: detail)
        }
        claudeHome = project?.claudeHome ?? ""
        githubAccount = project?.githubAccount ?? ""
        let chosen = store.runner(for: project)
        runnerId = chosen.id
        agent = store.agent(for: project, runner: chosen).id
        await loadRepos()
    }

    /// Another Mac has other runners and repositories; this Mac's are listed again on the way back.
    private func hostChanged() async {
        error = nil
        if isRemote {
            let wanted = store.runner(for: project).id
            runnerId = remoteRunners.contains { $0.id == wanted } ? wanted : remoteRunners.first?.id ?? ""
            remoteRunnerChanged()
        } else {
            runnerId = store.runner(for: project).id
            agent = store.agent(for: project, runner: runner).id
            await loadRepos()
        }
    }

    /// The space's agent where that runner has it, and the repository the ticket names, when it
    /// names one.
    private func remoteRunnerChanged() {
        guard isRemote else { return }
        let agents = remoteRunner?.agents ?? []
        let wanted = project?.sessionAgent ?? store.sessionAgent
        agent = agents.contains(wanted) ? wanted : agents.first ?? ""
        let own = project.map { p in remoteRepos.filter(p.owns) } ?? []
        if let task, let guess = Sessions.inferRepository(task: task, detail: detail, among: own.isEmpty ? remoteRepos : own) {
            remoteRepo = guess.id
        } else {
            remoteRepo = ""
        }
    }

    /// Leaves the session for the other Mac to start; the card says how it goes from there.
    private func requestRemote(_ task: TaskItem) {
        let published = remoteRunner?.repos.first { $0.key == remoteRepo }
        let slug = remoteRepo == Self.clone ? cloneSlug : published?.slug
        let repoName = remoteRepo == Self.clone ? String(slug?.split(separator: "/").last ?? "") : published?.name ?? ""
        let comment = [task.displayRef, task.title].filter { !$0.isEmpty }.joined(separator: " ")
        store.requestStart(SessionRequest(
            host: host, runner: runnerId, agent: agent, repoName: repoName, repoSlug: slug,
            clone: remoteRepo == Self.clone, name: name.trimmingCharacters(in: .whitespaces),
            prompt: prompt, comment: comment), for: task.id)
        dismiss()
    }

    /// Another runner has other repositories, and maybe other agents.
    private func runnerChanged() async {
        guard !isRemote else { return }
        repoId = ""
        if !runner.agents.contains(where: { $0.id == agent }) { agent = store.agent(for: project, runner: runner).id }
        await loadRepos()
    }

    private func loadRepos() async {
        loading = true
        error = nil
        defer { loading = false }
        let runner = runner
        do {
            repos = try await runner.repos()
            // The one used last in this space and runner.
            let saved = runner.id == OrcaRunner.id ? project?.orcaRepoId : project?.repoIds(on: runner.id).last
            if let saved, repos.contains(where: { $0.id == saved }) {
                repoId = saved
            } else if spaceRepos.count == 1 {
                repoId = spaceRepos[0].id
            }
            // Beside the space's own repositories when it has any, else where most of them are.
            parent = Sessions.usualParent(of: spaceRepos.isEmpty ? repos : spaceRepos)
                .map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "~"
        } catch {
            repos = []
            self.error = "Could not read \(runner.label)'s repositories: \(error.localizedDescription)"
        }
    }

    private func start() async {
        guard let task else { return }
        if isRemote { return requestRemote(task) }
        starting = true
        error = nil
        defer { starting = false }
        let runner = runner
        let repo: SessionRepo
        do {
            if let chosen = self.repo {
                repo = chosen
            } else if repoId == Self.clone, let slug = cloneSlug {
                progress = "Cloning \(slug)…"
                repo = try await Sessions.cloneRepository(slug: slug, into: parent, account: githubAccount, runner: runner)
                adopt(repo)
            } else if repoId == Self.existing, case .success(let path) = destination {
                progress = "Adding the folder…"
                repo = try await runner.addRepository(path: path)
                adopt(repo)
            } else if repoId == Self.folder {
                progress = "Creating the folder…"
                repo = try await Sessions.createFolder(named: folderName, in: parent, git: folderGit, runner: runner)
                adopt(repo)
            } else {
                return
            }
        } catch {
            self.error = "The repository could not be added: \(error.localizedDescription)"
            return
        }
        progress = "Creating the worktree…"
        let comment = [task.displayRef, task.title].filter { !$0.isEmpty }.joined(separator: " ")
        do {
            let agent = agentKind
            let session = try await runner.start(SessionLaunch(
                repo: repo, name: name.trimmingCharacters(in: .whitespaces), agent: agent,
                prompt: prompt, comment: comment, home: takesHome ? homeTyped : "", githubAccount: githubAccount))
            // A session that took no home says nothing about the project's Claude home, so it is left as it was.
            store.addSession(session, to: taskId, repoId: repo.id, claudeHome: takesHome ? homeTyped : nil,
                             githubAccount: githubAccount)
            dismiss()
        } catch {
            self.error = "\(runner.label) could not start the session: \(error.localizedDescription)"
        }
    }
}

extension StartSessionView {
    /// Selects a repository that was just made, so a second try after a failed start uses it
    /// instead of cloning or creating it again.
    private func adopt(_ repo: SessionRepo) {
        if !repos.contains(where: { $0.id == repo.id }) {
            repos = (repos + [repo]).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        repoId = repo.id
    }

    private func chooseParent() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        if let current = Sessions.resolvedDirectory(parent) { panel.directoryURL = URL(fileURLWithPath: current) }
        if panel.runModal() == .OK, let url = panel.url {
            parent = (url.path as NSString).abbreviatingWithTildeInPath
        }
    }
}

/// Ticks the repositories that belong to a space, among those of the runner its sessions start in.
/// Each runner has ids of its own, so the ticks are kept per runner.
struct SpaceRepositories: View {
    let runner: any SessionRunner
    @Binding var selection: [String]
    /// The organisation whose repositories all belong to the space; empty for none.
    @Binding var organisation: String
    @State private var repos: [SessionRepo] = []
    @State private var search = ""
    /// The GitHub organisation shown; empty for all of them.
    @State private var owner = ""
    @State private var failure: String?
    @State private var loaded = false

    private var owners: [String] {
        Set(repos.compactMap(\.owner)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
    private var shown: [SessionRepo] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return repos.filter { repo in
            (owner.isEmpty || repo.owner == owner)
                && (query.isEmpty || repo.name.localizedCaseInsensitiveContains(query))
        }
    }
    private var allShownTicked: Bool { shown.allSatisfy { selection.contains($0.id) } }
    /// Saved ids that the runner no longer lists. Shown so they can be removed instead of lingering unseen.
    private var missing: [String] {
        loaded && failure == nil ? selection.filter { id in !repos.contains { $0.id == id } } : []
    }

    private func included(_ repo: SessionRepo) -> Bool {
        !organisation.isEmpty && repo.owner?.caseInsensitiveCompare(organisation) == .orderedSame
    }

    var body: some View {
        if owners.count > 0 || !organisation.isEmpty {
            Picker("GitHub organisation", selection: $organisation) {
                Text("None").tag("")
                ForEach(owners.contains(organisation) || organisation.isEmpty ? owners : owners + [organisation],
                        id: \.self) { Text($0).tag($0) }
            }
            .help("Every \(runner.label) repository of this organisation belongs to the space, including ones added later.")
        }
        LabeledContent("Repositories") {
            VStack(alignment: .leading, spacing: 6) {
                if let failure {
                    Text(failure).font(.caption).foregroundStyle(.red)
                } else if !loaded {
                    ProgressView().controlSize(.small)
                } else if repos.isEmpty {
                    Text("\(runner.label) has no repositories yet. Add one when you start a session.").font(.caption).foregroundStyle(.secondary)
                } else {
                    if owners.count > 1 {
                        HStack(spacing: 6) {
                            Picker("Organisation", selection: $owner) {
                                Text("All organisations").tag("")
                                ForEach(owners, id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden()
                            // Only with an organisation chosen: ticking every repository there is is never wanted.
                            if !owner.isEmpty, !shown.isEmpty {
                                Button(allShownTicked ? "Untick all" : "Tick all") { tickShown(!allShownTicked) }
                                    .controlSize(.small)
                            }
                        }
                    }
                    if repos.count > 8 {
                        TextField("Filter", text: $search, prompt: Text("Filter by name"))
                            .textFieldStyle(.roundedBorder).labelsHidden()
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(shown) { repo in
                                if included(repo) {
                                    Toggle(repo.name, isOn: .constant(true)).toggleStyle(.checkbox).disabled(true)
                                        .help("Included by the space's organisation.")
                                } else {
                                    Toggle(repo.name, isOn: binding(repo.id)).toggleStyle(.checkbox)
                                }
                            }
                            ForEach(missing, id: \.self) { id in
                                Toggle("No longer in \(runner.label)", isOn: binding(id)).toggleStyle(.checkbox)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 110)
                }
            }
            .frame(maxWidth: 260, alignment: .leading)
        }
        // Again when the space is moved to another runner in the same editor.
        .task(id: runner.id) {
            loaded = false
            failure = nil
            do { repos = try await runner.repos() } catch { repos = []; failure = error.localizedDescription }
            loaded = true
        }
    }

    private func tickShown(_ on: Bool) {
        let ids = shown.map(\.id)
        selection.removeAll { ids.contains($0) }
        if on { selection += ids }
    }

    private func binding(_ id: String) -> Binding<Bool> {
        Binding(get: { selection.contains(id) },
                set: { on in
                    if on { if !selection.contains(id) { selection.append(id) } }
                    else { selection.removeAll { $0 == id } }
                })
    }
}

/// The GitHub repositories an account can clone, filtered by what is typed in the clone field.
/// Choosing one fills the field; one the runner already has is chosen in the picker instead of
/// being cloned a second time.
struct GitHubRepositoryList: View {
    /// The `gh` account; empty for gh's active one.
    let account: String
    @Binding var typed: String
    let runnerLabel: String
    /// The runner's repositories, matched by their GitHub slug.
    let added: [SessionRepo]
    let choose: (SessionRepo) -> Void

    @State private var slugs: [String] = []
    @State private var failure: String?
    @State private var loaded = false

    /// Lists already fetched this run of the app, by account, so the sheet opens with them at once.
    /// They are fetched again in the background each time, since repositories come and go.
    @MainActor private static var cache: [String: [String]] = [:]

    private var query: String {
        GitHub.slug(typed) ?? typed.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var shown: [String] {
        let query = query
        return query.isEmpty ? slugs : slugs.filter { $0.localizedCaseInsensitiveContains(query) }
    }
    private func existing(_ slug: String) -> SessionRepo? {
        added.first { $0.slug?.caseInsensitiveCompare(slug) == .orderedSame }
    }
    private var whose: String { account.isEmpty ? "gh's active account" : account }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let failure, slugs.isEmpty {
                Text("Could not list the repositories of \(whose): \(failure)")
                    .font(.caption).foregroundStyle(.red).textSelection(.enabled)
            } else if !loaded, slugs.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Listing the repositories of \(whose)…").font(.caption).foregroundStyle(.secondary)
                }
            } else if shown.isEmpty {
                Text(slugs.isEmpty ? "\(whose) has no repositories to clone." : "None of the repositories of \(whose) match. Type owner/name to clone another one.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(shown, id: \.self) { slug in row(slug) }
                    }
                }
                .frame(height: 140)
                Text("\(shown.count) of \(slugs.count) repositories of \(whose), most recently pushed first.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: account) { await load() }
    }

    private func row(_ slug: String) -> some View {
        let inRunner = existing(slug)
        let chosen = GitHub.slug(typed)?.caseInsensitiveCompare(slug) == .orderedSame
        return Button {
            if let inRunner { choose(inRunner) } else { typed = slug }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark").opacity(chosen ? 1 : 0).font(.caption.weight(.semibold))
                Text(slug).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                if inRunner != nil {
                    Text("In \(runnerLabel)").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 3).padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(inRunner != nil ? "\(runnerLabel) already has it: choose it instead of cloning it again." : "Clone \(slug).")
    }

    private func load() async {
        failure = nil
        slugs = Self.cache[account] ?? []
        loaded = !slugs.isEmpty
        let account = account
        do {
            let fetched = try await GitHub.repositories(account: account)
            // The account may have changed while gh was answering.
            guard account == self.account else { return }
            Self.cache[account] = fetched
            slugs = fetched
        } catch {
            guard account == self.account else { return }
            failure = error.localizedDescription
        }
        loaded = true
    }
}

/// Chooses which signed-in `gh` account a project's agent sessions use.
struct GitHubAccountPicker: View {
    @Binding var selection: String
    @State private var accounts: [String] = []

    var body: some View {
        Picker("GitHub account", selection: $selection) {
            Text("gh's active account").tag("")
            ForEach(options, id: \.self) { Text($0).tag($0) }
        }
        .help("The account the agent's gh commands run as. Accounts come from “gh auth login”.")
        .task { accounts = await GitHub.accounts() }
    }

    /// The saved account stays selectable even when gh no longer lists it, so it is not silently dropped.
    private var options: [String] {
        selection.isEmpty || accounts.contains(selection) ? accounts : accounts + [selection]
    }
}

/// What the start sheets say about a runner that does less than the others.
enum RunnerNotes {
    /// For a runner that leaves sending the first message to the user.
    struct Send: View {
        let runner: any SessionRunner

        var body: some View {
            if !runner.capabilities.contains(.startsAlone) {
                Text("\(runner.label) opens with this message typed in and asks you to confirm the folder. Nothing runs until you send it there. The folder is already a checkout of its own, so leave the app's worktree option off.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// For a runner whose sessions do not take the GitHub account chosen in the sheet.
    struct Accounts: View {
        let runner: any SessionRunner

        var body: some View {
            if !runner.capabilities.contains(.accounts) {
                Text("Used here for cloning and for reading pull requests. The session itself runs with \(runner.label)'s own login and gh's active account.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// A small chip for a session: a terminal icon and, when Orca answered, what the session is doing.
struct SessionBadge: View {
    let status: SessionStatus?
    /// How many sessions the task has; shown when there is no status to show instead.
    let count: Int
    /// Icon only, in the status colour, for a card with no room for the word.
    var compact = false
    /// Beside a `PullRequestBadge`: about the agent only, since the pull request has its own badge.
    var agentOnly = false

    private var color: Color {
        if agentOnly, status?.isAboutPullRequest == true { return .secondary }
        switch status?.kind {
        case .working: return .blue
        // Busy without the user, like working, but apart from it: nothing is being written.
        case .monitoring: return .teal
        // Orange is the app's "needs you" colour, as on the not-logged-time chip.
        case .yourTurn: return .orange
        // As on GitHub: open is green, merged purple.
        case .prOpen: return .green
        case .prMerged: return .purple
        default: return .secondary
        }
    }

    var body: some View {
        HStack(spacing: 3) {
            // A compact badge has no word, so monitoring gets a sign of its own.
            Image(systemName: status?.kind == .monitoring ? "waveform.path.ecg" : "terminal")
                .font(.system(size: 9, weight: .bold))
            if compact || (agentOnly && status?.isAboutPullRequest == true) {
                // With a pull request the agent is idle: the icon is enough to say "the session".
                EmptyView()
            } else if let status {
                Text(status.label).font(.caption.weight(.medium))
            } else if count > 1 {
                Text("\(count)").font(.caption.weight(.medium)).monospacedDigit()
            }
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 7).padding(.vertical, 2)
        .foregroundStyle(color)
        .background(color.opacity(0.15), in: Capsule())
    }
}

/// A chip for a pull request, apart from the session's own badge.
struct PullRequestBadge: View {
    private let label: String
    private let color: Color
    var compact = false

    /// A session's pull request, as Orca's status has it.
    init(status: SessionStatus, compact: Bool = false) {
        switch status.kind {
        case .prMerged: color = .purple
        case .prClosed: color = .secondary
        default: color = status.prDraft ? .secondary : .green
        }
        // While the agent works or waits the status is about the agent, so the number is all
        // that is known about the pull request.
        label = status.isAboutPullRequest ? status.label : status.prNumber.map { "PR #\($0)" } ?? "PR"
        self.compact = compact
    }

    /// One of a task's saved pull requests, as GitHub last had it. The colour says where it
    /// stands: purple merged, grey closed or draft, and for an open one red when its checks fail
    /// or it conflicts, orange when a review or comment waits for an answer, green when its
    /// checks pass or it is approved, blue while checks run or nothing is known yet.
    init(_ pullRequest: TaskPullRequest, compact: Bool = false) {
        switch pullRequest.state {
        case "merged": color = .purple
        case "closed": color = .secondary
        default:
            if pullRequest.checks == "failing" || pullRequest.conflict == true { color = .red }
            else if (pullRequest.waiting ?? 0) > 0 { color = .orange }
            else if pullRequest.draft == true { color = .secondary }
            else if pullRequest.checks == "pending" || pullRequest.checkedAt == nil { color = .blue }
            else if pullRequest.checks == "passing" || pullRequest.approved == true { color = .green }
            else { color = .blue }
        }
        label = pullRequest.label
        self.compact = compact
    }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "arrow.triangle.pull").font(.system(size: 9, weight: .bold))
            if !compact { Text(label).font(.caption.weight(.medium)) }
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 7).padding(.vertical, 2)
        .foregroundStyle(color)
        .background(color.opacity(0.15), in: Capsule())
    }
}

/// The sessions of a task, newest first, each with a way back to it in its runner.
struct SessionsList: View {
    @Environment(AppStore.self) private var store
    let taskId: UUID
    @State private var removing: [TaskWorktree] = []
    @State private var stopping: AgentSession?
    @State private var stoppingIds: Set<UUID> = []
    @State private var stopFailure: String?

    private static let started: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    var body: some View {
        let sessions = (store.task(taskId).map(store.sessions(of:)) ?? []).reversed()
        VStack(spacing: 6) {
            if sessions.isEmpty {
                Text("No session yet. One started on this task with Start session is listed here.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(Array(sessions)) { session in
                let status = store.status(of: session)
                let runner = Runners.label(of: session)
                // The buttons share the name's line, so what the agent last said has the whole
                // width below instead of a column squeezed beside them.
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(session.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        SessionBadge(status: status, count: 1)
                        Spacer(minLength: 8)
                        actions(session, status: status, runner: runner)
                    }
                    Text("\(session.isRemote ? "On \(store.hostName(session.host)) · " : "")\(agentLabel(session))\(session.claudeHome.map { " (\($0))" } ?? "")\(session.githubAccount.map { " · gh \($0)" } ?? "") · \(session.repoName) · \(Self.started.string(from: session.startedAt))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    // What the agent last said, so the user can decide without opening the runner.
                    if let status, status.kind != .working, let message = status.lastMessage, !message.isEmpty {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(3).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if let status, status.kind == .working, let tool = status.tool {
                        Text("Running \(tool)…").font(.caption).foregroundStyle(.secondary)
                    }
                    if let status, status.kind == .monitoring, let watching = status.watching {
                        Text("Waits on: \(watching)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .removingWorktrees($removing)
        .confirmationDialog("Stop “\(stopping?.name ?? "")”?", isPresented: Binding(
            get: { stopping != nil }, set: { if !$0 { stopping = nil } }), presenting: stopping) { session in
            Button("Stop Session", role: .destructive) {
                stoppingIds.insert(session.id)
                Task {
                    stopFailure = await store.stop(session)
                    stoppingIds.remove(session.id)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { session in
            Text("The agent stops where it is. \(Runners.label(of: session)) keeps the conversation and the worktree, so the session can be opened again or removed.")
        }
        .alert("The session was not stopped", isPresented: Binding(
            get: { stopFailure != nil }, set: { if !$0 { stopFailure = nil } })) {
            Button("OK") {}
        } message: {
            Text(stopFailure ?? "")
        }
    }

    /// Opening is what a row is for, so those are the buttons, small and without the app's red.
    /// Stopping and the two ways of removing are in a menu that names them: as three bare icons
    /// in a row they were easy to mix up, and two of them cannot be undone.
    @ViewBuilder
    private func actions(_ session: AgentSession, status: SessionStatus?, runner: String) -> some View {
        let task = store.task(taskId)
        let canStop = !stoppingIds.contains(session.id) && store.canStop(session)
        let removingNow = session.worktreeId.map(store.removingWorktrees.contains) ?? false
        let canRemove = !removingNow && (task.map { store.removableSessions(of: $0).contains(session) } ?? false)
        // A worktree matched by its name would only be found again on the next refresh.
        // Another Mac's session is that Mac's to forget.
        let canForget = !session.agent.isEmpty && !session.isRemote
        HStack(spacing: 6) {
            if stoppingIds.contains(session.id) {
                ProgressView().controlSize(.small).help("Stopping the session in \(runner)…")
            }
            if removingNow {
                ProgressView().controlSize(.small).help("Removing the worktree in \(runner)…")
            }
            Group {
                if let pr = status?.prURL {
                    Button("Open PR") { Browser.open(pr, space: store.project(task?.projectId)) }
                        .help("Open the session's pull request in the browser")
                }
                if Runners.of(session)?.capabilities.contains(.reveal) == true {
                    Button("Open in \(runner)") { Task { await Runners.reveal(session) } }
                } else if session.isRemote, session.runnerId == ClaudeCodeRunner.id {
                    Button("Open over SSH") { Task { await Runners.reveal(session) } }
                        .help("Opens it in a terminal here, attached on \(store.hostName(session.host)) over SSH.")
                }
            }
            .controlSize(.small)
            .tint(nil)
            if canStop || canRemove || canForget {
                Menu {
                    // A working session cannot be removed, so without this one started by
                    // mistake could only be ended in the runner itself.
                    if canStop {
                        Button("Stop Agent…") { stopping = session }
                    }
                    if canRemove {
                        Button("Remove Worktree in \(runner)…", role: .destructive) {
                            removing = [TaskWorktree(taskId: taskId, session: session)]
                        }
                    }
                    if canForget {
                        if canStop || canRemove { Divider() }
                        Button("Take Off This List") { store.removeSession(session.id, from: taskId) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .tint(nil)
                .help(canForget ? "Stop or remove this session. Taking it off the list leaves the worktree in \(runner)."
                                : "Stop or remove this session")
            }
        }
    }

    private func agentLabel(_ session: AgentSession) -> String {
        session.agent.isEmpty ? "Created in \(Runners.label(of: session))" : AgentKind.label(session.agent)
    }
}
