import AppKit
import SwiftUI

/// In the space editor: which repositories the space works in, and the organisation rule.
struct SpaceRepositoryChecklist: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Binding var project: Project

    var body: some View {
        let all = store.repositories
        if all.isEmpty {
            Text("No repositories yet. Add them in the Repositories window.").foregroundStyle(.secondary)
        }
        ForEach(all) { repository in
            Toggle(isOn: Binding(get: { project.lists(repository.slug) },
                                 set: { project.setListed($0, key: repository.id, known: store.knownRepos) })) {
                HStack {
                    Text(repository.slug)
                    if !store.checkouts(of: repository).isEmpty {
                        Image(systemName: "internaldrive").foregroundStyle(.secondary).help("Checked out on this Mac")
                    }
                }
            }
        }
        TextField("Also every repository of", text: Binding(get: { project.githubOrg ?? "" },
                                                            set: { project.githubOrg = $0.isEmpty ? nil : $0 }),
                  prompt: Text("GitHub organisation (optional)"))
        HStack {
            Spacer()
            Button("Manage Repositories…") { openWindow(id: "repositories") }
        }
        Text("The repositories this space's sessions, queue, scouts and verifiers work in. A runner's checkout belongs to the space when its GitHub owner/name is ticked here, or when it is in the organisation. Each repository's own settings (deploy workflows, notes for checking production, GitHub account, base branch, and where it is checked out on this Mac) are in the Repositories window.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

/// Window, Repositories: the repositories by space, with how each one reaches production.
struct RepositoriesView: View {
    @Environment(AppStore.self) private var store
    @State private var selection: String? = Self.overview
    @State private var search = ""
    @State private var adding = false
    @State private var note: String?
    /// The checkouts the runners listed; the store's own list is not observed.
    @State private var known: [SessionRepo] = []

    /// The first row's tag. No repository has it: an id always has a slash.
    private static let overview = "overview"

    private var groups: [(id: String, name: String, repositories: [Repository])] {
        let text = search.trimmingCharacters(in: .whitespaces)
        var left = store.repositories.filter { text.isEmpty || $0.slug.localizedCaseInsensitiveContains(text) || $0.displayName.localizedCaseInsensitiveContains(text) }
        var out: [(String, String, [Repository])] = []
        // One in several spaces is under the first, so a row is never there twice.
        for space in store.projects {
            let mine = left.filter { space.lists($0.slug) }
            left.removeAll { space.lists($0.slug) }
            if !mine.isEmpty { out.append((space.id.uuidString, space.name, sorted(mine))) }
        }
        if !left.isEmpty { out.append(("none", "In no space", sorted(left))) }
        return out
    }

    private func sorted(_ list: [Repository]) -> [Repository] {
        list.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    private var setups: [SpaceSetup] {
        store.projects.compactMap { space in
            let mine = store.repositories(of: space)
            guard !mine.isEmpty else { return nil }
            return SpaceSetup(id: space.id, name: space.name, color: space.color, rule: space.deploy, total: mine.count,
                              ready: mine.filter { SpaceSetup.isReady($0, rule: space.deploy) }.count,
                              empty: store.repositoriesWithoutProduction(in: space).filter { !store.repositoryDraftsRunning.contains($0.id) }.count,
                              drafting: mine.filter { store.repositoryDraftsRunning.contains($0.id) }.count,
                              drafts: mine.filter { store.repositoryDrafts[$0.id] != nil }.count)
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("Overview", systemImage: "shippingbox").tag(Self.overview)
                ForEach(groups, id: \.id) { group in
                    Section(group.name) {
                        ForEach(group.repositories) { repository in
                            RepositoryRow(repository: repository, standing: .of(
                                repository, drafting: store.repositoryDraftsRunning.contains(repository.id),
                                drafted: store.repositoryDrafts[repository.id] != nil,
                                problem: store.repositoryDraftProblems[repository.id]))
                                .tag(repository.id)
                        }
                    }
                }
            }
            .searchable(text: $search, placement: .sidebar, prompt: "Search repositories")
            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
        } detail: {
            if let id = selection, let repository = store.repositories.first(where: { $0.id == id }) {
                RepositoryDetail(repository: repository, home: store.localRepositories[id]?.claudeHome ?? "", draftsLeft: draftOrder.filter { $0 != id }.count,
                                 removed: { selection = Self.overview }, nextDraft: { openNextDraft(after: id) })
                    .id(repository.id)
            } else {
                RepositoryOverview(spaces: setups, canDraft: ClaudeCode.isInstalled) { id in
                    guard let space = store.project(id) else { return }
                    store.draftRepositories(store.repositoriesWithoutProduction(in: space))
                } review: { id in
                    guard let space = store.project(id) else { return }
                    selection = draftOrder.first { key in store.repository(key).map { space.lists($0.slug) } ?? false }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) { addMenu }
        }
        .frame(minWidth: 760, minHeight: 480)
        .task {
            known = store.knownRepos
            await store.refreshSessionStatuses(force: true)
            known = store.knownRepos
        }
        .sheet(isPresented: $adding) {
            AddRepositoryView { slug in
                if store.repository(slug) == nil { store.upsert(Repository(slug: slug)) }
                search = ""
                selection = Repository.key(slug)
            }
        }
        .alert("Repositories", isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) {
            Button("OK") {}
        } message: {
            Text(note ?? "")
        }
    }

    /// The repositories with a draft to review, in the order of the list.
    private var draftOrder: [String] {
        groups.flatMap(\.repositories).map(\.id).filter { store.repositoryDrafts[$0] != nil }
    }

    /// The draft after this one in the list, else the first one left, else the overview.
    private func openNextDraft(after id: String) {
        let order = groups.flatMap(\.repositories).map(\.id)
        let here = order.firstIndex(of: id) ?? -1
        let waiting = draftOrder.filter { $0 != id }
        selection = waiting.first { (order.firstIndex(of: $0) ?? 0) > here } ?? waiting.first ?? Self.overview
    }

    // MARK: Adding

    private var addMenu: some View {
        let new = newCheckouts
        let owners = Dictionary(grouping: new) { String($0.split(separator: "/")[0]) }
        return Menu {
            Button("Add by Name…") { adding = true }
            Divider()
            Section("Checked out on this Mac") {
                if new.isEmpty {
                    Text("All of them are listed")
                } else {
                    Button("Add All \(new.count)") { add(new) }
                    if owners.count > 1 {
                        ForEach(owners.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, id: \.self) { owner in
                            Button("\(owner) (\(owners[owner]?.count ?? 0))") { add(owners[owner] ?? []) }
                        }
                    }
                }
            }
        } label: {
            Label("Add Repository", systemImage: "plus")
        }
        .menuIndicator(.hidden)
        .help("Add a repository")
    }

    /// What the runners have checked out here and the list does not, one per repository.
    private var newCheckouts: [String] {
        var seen = Set(store.repositories.map(\.id))
        return known.compactMap(\.slug).filter { Repository.isSlug($0) && seen.insert(Repository.key($0)).inserted }
    }

    private func add(_ slugs: [String]) {
        let count = store.addRepositories(slugs)
        note = "\(count) added. Tick them in Edit Space, Repositories, to use them in a space."
    }
}

/// The toolbar's "Add by Name…": one field that takes owner/name or a GitHub address.
struct AddRepositoryView: View {
    let add: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        let slug = Repository.slug(from: text)
        VStack(alignment: .leading, spacing: 10) {
            Text("Add a repository").font(.headline)
            TextField("Repository", text: $text, prompt: Text("owner/name or its GitHub address"))
                .labelsHidden().textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).tint(nil)
                Button("Add") {
                    guard let slug else { return }
                    add(slug)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(slug == nil)
            }
        }
        .padding(16)
        .frame(width: 360)
    }
}

/// One repository: synced settings, then this Mac's checkouts.
private struct RepositoryDetail: View {
    @Environment(AppStore.self) private var store
    let repository: Repository
    /// Other repositories with a draft to review.
    let draftsLeft: Int
    let removed: () -> Void
    let nextDraft: () -> Void
    @State private var draft: Repository
    /// Its Claude home on this Mac, which is kept outside the synced record.
    @State private var home: String
    @State private var confirmRemove = false
    @State private var pathProblem: String?

    init(repository: Repository, home: String, draftsLeft: Int, removed: @escaping () -> Void, nextDraft: @escaping () -> Void) {
        self.repository = repository
        self.draftsLeft = draftsLeft
        self.removed = removed
        self.nextDraft = nextDraft
        _draft = State(initialValue: repository)
        _home = State(initialValue: home)
    }

    private var savedHome: String { store.localRepositories[repository.id]?.claudeHome ?? "" }
    private var changed: Bool { draft != repository || home != savedHome }

    private func save() {
        if draft != repository { store.upsert(draft) }
        guard home != savedHome else { return }
        home = Repository.text(home) ?? ""
        var local = store.localRepositories[repository.id] ?? LocalRepository()
        local.claudeHome = Repository.text(home)
        store.setLocal(local, for: repository)
    }

    /// What an empty field follows: the spaces that list the repository, else the app.
    private func inherited(none: String, _ value: (Project) -> String?) -> String {
        LaunchSettings.inherited(spaces.map { Repository.text(value($0)) ?? "" }, none: none)
    }

    private var spaces: [Project] { store.projects.filter { $0.lists(repository.slug) } }

    var body: some View {
        Form {
            Section { header }
            if let proposal = store.repositoryDrafts[repository.id] {
                Section { review(proposal) }
            }
            Section {
                TextField("Deploy workflows", text: text(\.deployWorkflows), prompt: Text("None"))
                    .help("GitHub Actions workflows that deploy to production, by name, comma separated")
                if !draft.workflowNames.isEmpty || draft.deployBranch != nil {
                    TextField("They run on", text: text(\.deployBranch), prompt: Text("The branch merged into"))
                        .help("A branch such as prod, or a tag pattern such as v*")
                }
                TextField("Deploy environments", text: text(\.deployEnvironments), prompt: Text("None"))
                    .help("GitHub deployment environments that mean production, comma separated. Vercel and others report there.")
                LabeledTextEditor(label: "How to check a change there", text: text(\.verifyNotes),
                                  placeholder: "Where it runs, how to tell which version is live, which logs to read, which pages or GET endpoints to try.")
            } header: {
                HStack {
                    Text("Production")
                    Spacer()
                    if store.repositoryDrafts[repository.id] == nil { draftButton }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let problem = store.repositoryDraftProblems[repository.id] {
                        Text("The draft failed: \(problem)").foregroundStyle(.red)
                    }
                    Text("A merge is in production once every workflow and environment above succeeded with it. With none, you press Mark Deployed on the card. Agents that check production get the text, never your notes.")
                        .foregroundStyle(.secondary)
                }
                .font(.caption).frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
            }
            Section {
                if Runners.hasChoice {
                    let app = Runners.resolve(store.sessionRunner).label
                    LabeledContent("Run in", value: inherited(none: app) { $0.sessionRunner.map { Runners.resolve($0).label } })
                        .help("Chosen in Edit Space, Agent sessions: each runner has repositories of its own.")
                }
                Picker("Agent", selection: text(\.sessionAgent)) {
                    Text(inherited(none: AgentKind.label(store.sessionAgent)) { $0.sessionAgent.map(AgentKind.label) }).tag("")
                    ForEach(AgentKind.all, id: \.id) { Text($0.label).tag($0.id) }
                }
                TextField("Claude home", text: $home, prompt: Text(inherited(none: "~/.claude", \.claudeHome)))
                    .help("The directory Claude Code keeps its settings, MCP servers and logs in. Kept on this Mac only.")
                if Repository.text(home) != nil, Sessions.resolvedHome(home) == nil {
                    Text("“\(home)” is not a directory on this Mac.").font(.caption).foregroundStyle(.red)
                }
                GitHubAccountPicker(selection: text(\.githubAccount), none: inherited(none: "gh's active account", \.githubAccount))
                TextField("Start from branch", text: text(\.baseBranch), prompt: Text("The repository's default"))
            } header: {
                Text("Sessions")
            } footer: {
                Text("What you leave empty follows the space, also when the space changes later.")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section("On this Mac") { checkouts }
            Section {
                TextField("Short name", text: text(\.name), prompt: Text(Repository(slug: repository.slug).displayName))
                LabeledContent("Remove from TaskDeck") {
                    Button("Remove…", role: .destructive) { confirmRemove = true }
                }
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if changed {
                HStack(spacing: 10) {
                    Text("Changes not saved").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Revert") {
                        draft = repository
                        home = savedHome
                    }
                    Button("Save", action: save)
                        .keyboardShortcut("s")
                        .primaryGlass()
                }
                .actionBar()
            }
        }
        .confirmationDialog("Remove \(repository.slug)?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) {
                store.remove(repository: repository)
                removed()
            }
        } message: {
            let names = spaces.map(\.name)
            Text(names.isEmpty ? "Its settings are removed on every Mac. Its checkouts stay where they are."
                 : "It is taken off \(names.joined(separator: ", ")), and its settings are removed on every Mac. Its checkouts stay where they are.")
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(repository.displayName).font(.title2.weight(.semibold))
                HStack(spacing: 6) {
                    Text(repository.slug).foregroundStyle(.secondary).textSelection(.enabled)
                    if spaces.isEmpty {
                        Text("· in no space").foregroundStyle(.secondary)
                            .help("Tick it in Edit Space, Repositories")
                    }
                    ForEach(spaces) { space in
                        Text("·").foregroundStyle(.secondary)
                        Text(space.name).foregroundStyle(space.color)
                    }
                }
                .font(.callout)
            }
            Spacer()
            if let url = URL(string: "https://github.com/\(repository.slug)") {
                Button("Open on GitHub") { Browser.open(url, space: spaces.first) }.tint(nil)
            }
        }
    }

    @ViewBuilder private var draftButton: some View {
        if store.repositoryDraftsRunning.contains(repository.id) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Claude is reading it…").font(.callout).foregroundStyle(.secondary)
            }
        } else {
            Button { store.draftRepositories([repository]) } label: { Label("Draft with Claude", systemImage: "sparkles") }
                .controlSize(.small)
                .disabled(!ClaudeCode.isInstalled)
                .help("Claude gets its workflows, recent runs and deployments, readme and deploy documents, on the space's Claude login. You review the draft before it is saved.")
        }
    }

    /// Claude's answer until the user takes or leaves it; then the next one that waits.
    private func review(_ proposal: RepositoryDraft) -> some View {
        RepositoryDraftView(proposal: proposal, left: draftsLeft) {
            draft = proposal.applied(to: draft)
            store.upsert(draft)
            store.repositoryDrafts[repository.id] = nil
            if draftsLeft > 0 { nextDraft() }
        } edit: {
            draft = proposal.applied(to: draft)
            store.repositoryDrafts[repository.id] = nil
        } discard: {
            store.repositoryDrafts[repository.id] = nil
            if draftsLeft > 0 { nextDraft() }
        }
    }

    /// One folder: the runners nearly always agree on it, so only the exceptions are said.
    @ViewBuilder private var checkouts: some View {
        let local = store.localRepositories[repository.id] ?? LocalRepository()
        let found = store.checkouts(of: repository)
        let runners = Runners.all.filter(\.isAvailable)
        let folders = CheckoutFolders.of(found, chosen: local.chosen, runners: runners.map(\.id))
        LabeledContent("Folder") {
            HStack {
                if folders.paths.count > 1 {
                    Picker("Folder", selection: Binding(get: { folders.chosen ?? "" }, set: { path in
                        var copy = local
                        copy.chosen = CheckoutFolders.choosing(path, among: found)
                        store.setLocal(copy, for: repository)
                    })) {
                        Text("Any of them").tag("")
                        ForEach(folders.paths, id: \.self) { Text(Self.short($0)).tag($0) }
                    }
                    .labelsHidden()
                } else {
                    Text(folders.paths.first.map(Self.short) ?? "Not checked out").foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(folders.paths.first ?? "")
                }
                Button("Choose…", action: choosePath).tint(nil)
            }
        }
        if let pathProblem { Text(pathProblem).font(.caption).foregroundStyle(.red) }
        if !folders.paths.isEmpty, !folders.missing.isEmpty {
            let names = runners.filter { folders.missing.contains($0.id) }.map(\.label)
            Text("Not in \(names.joined(separator: ", ")) yet: add the folder there to start sessions in it.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private static func short(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    private func text(_ key: WritableKeyPath<Repository, String?>) -> Binding<String> {
        Binding(get: { draft[keyPath: key] ?? "" }, set: { draft[keyPath: key] = $0.isEmpty ? nil : $0 })
    }

    private func choosePath() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose the folder where \(repository.slug) is checked out"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            var problem: String?
            var added: String?
            for runner in Runners.all where runner.isAvailable && runner.id != OrcaRunner.id {
                do {
                    let repo = try await runner.addRepository(path: url.path)
                    added = repo.path
                    if let slug = repo.slug, Repository.key(slug) != repository.id {
                        problem = "That folder is \(slug), not \(repository.slug)."
                    }
                } catch {
                    problem = "\(runner.label): \(error.localizedDescription)"
                }
            }
            pathProblem = problem
            await store.refreshSessionStatuses(force: true)
            // With another clone already listed, the folder just picked is the one meant.
            var local = store.localRepositories[repository.id] ?? LocalRepository()
            let found = store.checkouts(of: repository)
            if let added, Set(found.map(\.path)).count > 1, found.contains(where: { $0.path == added }) {
                local.chosen = CheckoutFolders.choosing(added, among: found)
            }
            store.setLocal(local, for: repository)
        }
    }
}

/// What Claude proposes for a repository, what it is based on, and how it did on recent merges.
struct RepositoryDraftView: View {
    let proposal: RepositoryDraft
    /// How many other drafts wait for the same.
    var left = 0
    let save: () -> Void
    let edit: () -> Void
    let discard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label { Text("Claude's draft") } icon: { Image(systemName: "sparkles").foregroundStyle(Theme.accent) }
                    .font(.headline)
                Spacer()
                if left > 0 { Text("\(left) more to review").font(.callout).foregroundStyle(.secondary) }
            }
            if !proposal.workflows.isEmpty {
                line("Deploy workflows", proposal.workflows.joined(separator: ", ") + (proposal.branch.map { " (on \($0))" } ?? ""))
            }
            if !proposal.environments.isEmpty { line("Deploy environments", proposal.environments.joined(separator: ", ")) }
            if !proposal.findsDeploys { line("Deploys", "Claude found nothing on GitHub that shows this repository reaching production.") }
            if let tried = proposal.triedText {
                let seen = proposal.tried.contains { $0.deployedAt != nil }
                Label(tried, systemImage: seen ? "checkmark.circle" : "exclamationmark.triangle")
                    .foregroundStyle(seen ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
            }
            if let notes = proposal.verifyNotes { line("How to check a change in production", notes) }
            if !proposal.why.isEmpty { line("Why", proposal.why) }
            if !proposal.questions.isEmpty { line("Only you can say", proposal.questions.map { "• " + $0 }.joined(separator: "\n")) }
            HStack {
                Button("Use These Settings", action: save).disabled(proposal.isEmpty)
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                Button("Edit First", action: edit).disabled(proposal.isEmpty)
                Spacer()
                Button("Discard", action: discard)
            }
            .tint(nil)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(text).font(.callout).textSelection(.enabled)
        }
    }
}

/// A multi-line text field with a label above and a placeholder inside, which a bare
/// `TextEditor` lacks: without them an empty one is easy to miss.
struct LabeledTextEditor: View {
    let label: String
    @Binding var text: String
    let placeholder: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.callout)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 70)
                if text.isEmpty {
                    Text(placeholder)
                        .font(.callout).foregroundStyle(.tertiary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .allowsHitTesting(false)
                }
            }
            .padding(6)
            .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator) }
        }
    }
}
