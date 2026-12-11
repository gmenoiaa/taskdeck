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

/// Window, Repositories: every repository the spaces point to, with its own settings.
struct RepositoriesView: View {
    @Environment(AppStore.self) private var store
    @State private var selection: String?
    @State private var search = ""
    @State private var adding = ""
    @State private var organisation = ""
    @State private var note: String?

    private var shown: [Repository] {
        let text = search.trimmingCharacters(in: .whitespaces)
        return store.repositories.filter { text.isEmpty || $0.slug.localizedCaseInsensitiveContains(text) || $0.displayName.localizedCaseInsensitiveContains(text) }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(shown) { repository in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(repository.slug).lineLimit(1)
                            if !store.checkouts(of: repository).isEmpty {
                                Image(systemName: "internaldrive").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        let spaces = store.projects.filter { $0.lists(repository.slug) }.map(\.name)
                        Text(spaces.isEmpty ? "No space" : spaces.joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .tag(repository.id)
                }
            }
            .searchable(text: $search, placement: .sidebar)
            .safeAreaInset(edge: .bottom) { adder }
            .navigationSplitViewColumnWidth(min: 240, ideal: 280)
        } detail: {
            if let id = selection, let repository = store.repositories.first(where: { $0.id == id }) {
                RepositoryDetail(repository: repository) { selection = nil }
                    .id(repository.id)
            } else {
                Text("Select a repository").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 720, minHeight: 460)
        .task { await store.refreshSessionStatuses(force: true) }
    }

    private var adder: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("owner/name", text: $adding).onSubmit(add)
                Button("Add", action: add).disabled(!Repository.isSlug(adding))
            }
            HStack {
                TextField("Organisation", text: $organisation)
                Button("Add All") {
                    let org = organisation.trimmingCharacters(in: .whitespaces)
                    let slugs = store.knownRepos.filter { $0.owner?.caseInsensitiveCompare(org) == .orderedSame }.compactMap(\.slug)
                    let count = store.addRepositories(slugs)
                    note = "\(count) added from \(org) (repositories checked out on this Mac)."
                }
                .disabled(organisation.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Button("Add Everything Checked Out on This Mac") {
                let count = store.addRepositories(store.knownRepos.compactMap(\.slug))
                note = "\(count) added."
            }
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(10)
        .background(.bar)
    }

    private func add() {
        let slug = adding.trimmingCharacters(in: .whitespaces)
        guard Repository.isSlug(slug) else { return }
        if store.repository(slug) == nil { store.upsert(Repository(slug: slug)) }
        selection = Repository.key(slug)
        adding = ""
    }
}

/// One repository: synced settings, then this Mac's checkouts.
private struct RepositoryDetail: View {
    @Environment(AppStore.self) private var store
    let repository: Repository
    let removed: () -> Void
    @State private var draft: Repository
    @State private var confirmRemove = false
    @State private var pathProblem: String?

    init(repository: Repository, removed: @escaping () -> Void) {
        self.repository = repository
        self.removed = removed
        _draft = State(initialValue: repository)
    }

    var body: some View {
        Form {
            Section("Repository") {
                LabeledContent("GitHub", value: repository.slug)
                TextField("Short name", text: text(\.name), prompt: Text(Repository(slug: repository.slug).displayName))
                let spaces = store.projects.filter { $0.lists(repository.slug) }.map(\.name)
                LabeledContent("Spaces", value: spaces.isEmpty ? "None (tick it in Edit space, Repositories)" : spaces.joined(separator: ", "))
            }
            Section("Sessions") {
                GitHubAccountPicker(selection: text(\.githubAccount))
                TextField("Base branch", text: text(\.baseBranch), prompt: Text("The repository's default"))
                Text("A session in this repository runs its gh commands as this account (else the space's), and its checkout starts from this branch.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Production") {
                TextField("Deploy workflows", text: text(\.deployWorkflows), prompt: Text("deploy, deploy-us"))
                LabeledTextEditor(label: "How to check a change in production", text: text(\.verifyNotes),
                                  placeholder: "For example: where it runs, how to tell which version is deployed, which logs or dashboards to look at, which endpoints to call (GET only).")
                Text("Deploy workflows are GitHub Actions workflows, comma separated: a merge counts as in production once every one of them ran successfully on the branch it was merged into, on a commit with the merge (in spaces set to “In production after GitHub workflows”). A repository with none is not followed. The verifier of one of its merges gets the space's shared instructions (Edit space, After merge), then this text, with the ticket and the pull request; never the task's notes. With neither, no verifier starts.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Remove Repository…", role: .destructive) { confirmRemove = true }
                Spacer()
                Button("Revert") { draft = repository }.disabled(draft == repository)
                Button("Save") { store.upsert(draft) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft == repository)
            }
            Section("This Mac") {
                checkouts
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Remove \(repository.slug)?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) {
                store.remove(repository: repository)
                removed()
            }
        } message: {
            let spaces = store.projects.filter { $0.lists(repository.slug) }.map(\.name)
            Text(spaces.isEmpty ? "Its settings are removed on every Mac. Its checkouts stay where they are."
                 : "It is taken off \(spaces.joined(separator: ", ")), and its settings are removed on every Mac. Its checkouts stay where they are.")
        }
    }

    @ViewBuilder private var checkouts: some View {
        let local = store.localRepositories[repository.id] ?? LocalRepository()
        LabeledContent("Checkout") {
            HStack {
                Text(local.path ?? "Not set").foregroundStyle(local.path == nil ? .secondary : .primary)
                    .lineLimit(1).truncationMode(.middle)
                Button("Choose…", action: choosePath)
            }
        }
        if let pathProblem { Text(pathProblem).font(.caption).foregroundStyle(.red) }
        let found = store.checkouts(of: repository)
        let runners = Runners.all.filter(\.isAvailable)
        ForEach(runners, id: \.id) { runner in
            let mine = found.filter { $0.runner == runner.id }
            if mine.count > 1 {
                Picker(runner.label, selection: Binding(
                    get: { local.chosen?[runner.id] ?? "" },
                    set: { value in
                        var copy = local
                        var chosen = copy.chosen ?? [:]
                        chosen[runner.id] = value.isEmpty ? nil : value
                        copy.chosen = chosen.isEmpty ? nil : chosen
                        store.setLocal(copy, for: repository)
                    })) {
                    Text("Any (both are offered)").tag("")
                    ForEach(mine, id: \.id) { Text($0.path).tag($0.id) }
                }
            } else {
                LabeledContent(runner.label, value: mine.first?.path ?? "Not checked out")
            }
        }
        Text("Found by owner/name among the checkouts each runner lists; nothing to set unless a runner has two. Choosing a folder adds it to the runners that keep a folder list (Claude Code, Codex, the Claude app). None of this leaves this Mac.")
            .font(.caption).foregroundStyle(.secondary)
    }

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
            for runner in Runners.all where runner.isAvailable && runner.id != OrcaRunner.id {
                do {
                    let added = try await runner.addRepository(path: url.path)
                    if let slug = added.slug, Repository.key(slug) != repository.id {
                        problem = "That folder is \(slug), not \(repository.slug)."
                    }
                } catch {
                    problem = "\(runner.label): \(error.localizedDescription)"
                }
            }
            pathProblem = problem
            var local = store.localRepositories[repository.id] ?? LocalRepository()
            local.path = url.path
            store.setLocal(local, for: repository)
            await store.refreshSessionStatuses(force: true)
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
                    .frame(minHeight: 70)
                if text.isEmpty {
                    Text(placeholder)
                        .font(.callout).foregroundStyle(.tertiary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .allowsHitTesting(false)
                }
            }
        }
    }
}
