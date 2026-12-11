import Foundation

/// A GitHub repository the user works in, by `owner/name`: the same on every Mac and in every
/// runner, so a space points to it and each runner's checkout is found by that name. Synced as
/// the record "repo:<owner/name>", lowercased. What names things on one Mac (its checkout path,
/// which of two clones to use) is in `LocalRepository`, never here.
struct Repository: Codable, Hashable, Identifiable {
    /// "owner/name", as first added.
    var slug: String
    /// A shorter name for menus; the repository's own name when empty.
    var name: String?
    /// The `gh` account its sessions run as, when not the space's.
    var githubAccount: String?
    /// The branch its sessions start from, when not the repository's default.
    var baseBranch: String?
    /// The GitHub Actions workflows that deploy it to production, comma separated.
    var deployWorkflows: String?
    /// How to check its changes in production, after the space's shared rules (`Project.verifyInstructions`).
    var verifyNotes: String?

    var id: String { Self.key(slug) }
    static func key(_ slug: String) -> String { slug.trimmingCharacters(in: .whitespaces).lowercased() }

    var owner: String { String(slug.split(separator: "/").first ?? "") }
    var displayName: String {
        let own = (name ?? "").trimmingCharacters(in: .whitespaces)
        return own.isEmpty ? String(slug.split(separator: "/").last ?? Substring(slug)) : own
    }
    var workflowNames: [String] { Repository.names(deployWorkflows) }
    var notes: String? { Repository.text(verifyNotes) }
    var account: String? { Repository.text(githubAccount) }
    var base: String? { Repository.text(baseBranch) }

    static func names(_ list: String?) -> [String] {
        (list ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func text(_ value: String?) -> String? {
        let text = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// "owner/name" with nothing else in it.
    static func isSlug(_ text: String) -> Bool {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty && !$0.contains(" ") }
    }
}

/// What a repository is on this Mac: where it is checked out, and which checkout each runner
/// uses when it lists two. In `repositories.json` beside `data.json`, never synced.
struct LocalRepository: Codable, Equatable {
    var path: String?
    /// `SessionRunner.id` to that runner's repository id.
    var chosen: [String: String]?
}

enum LocalRepositories {
    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TaskDeck", isDirectory: true)
            .appendingPathComponent("repositories.json")
    }

    static func load() -> [String: LocalRepository] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: LocalRepository].self, from: data)) ?? [:]
    }

    static func save(_ all: [String: LocalRepository]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(all.filter { $0.value != LocalRepository() }) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

enum Repositories {
    /// Each runner's checkouts, one per repository where the user chose among clones: a
    /// repository a runner lists twice keeps the chosen one, or both when none was chosen.
    static func preferred(_ repos: [SessionRepo], local: [String: LocalRepository]) -> [SessionRepo] {
        repos.filter { repo in
            guard let slug = repo.slug, let chosen = local[Repository.key(slug)]?.chosen?[repo.runner] else { return true }
            let alternatives = repos.filter { $0.runner == repo.runner && $0.slug.map(Repository.key) == Repository.key(slug) }
            guard alternatives.contains(where: { $0.id == chosen }) else { return true }
            return repo.id == chosen
        }
    }

    /// Today's per-runner ticks and the organisation rule as repository records, once per Mac.
    /// Every ticked checkout with a GitHub remote, and every checkout of the space's organisation,
    /// joins its space's list; phase 5's per-space workflows and notes move to the records. The
    /// old ticks stay as they are, for older builds and for folders with no GitHub remote.
    static func convert(projects: [Project], records: [Repository], known: [SessionRepo]) -> (projects: [Project], records: [Repository]) {
        var records = records
        var byKey = Dictionary(records.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        func ensure(_ slug: String) -> Int {
            if let i = byKey[Repository.key(slug)] { return i }
            records.append(Repository(slug: slug))
            byKey[Repository.key(slug)] = records.count - 1
            return records.count - 1
        }
        var out = projects
        for p in out.indices {
            var keys = out[p].repositoryKeys ?? []
            func add(_ slug: String) {
                let key = Repository.key(slug)
                _ = ensure(slug)
                if !keys.contains(key) { keys.append(key) }
            }
            for repo in known {
                guard let slug = repo.slug, Repository.isSlug(slug) else { continue }
                let org = (out[p].githubOrg ?? "").trimmingCharacters(in: .whitespaces)
                let byOrg = !org.isEmpty && repo.owner?.caseInsensitiveCompare(org) == .orderedSame
                if out[p].repoIds(on: repo.runner).contains(repo.id) || byOrg { add(slug) }
            }
            for old in out[p].repositories ?? [] where Repository.isSlug(old.slug) {
                add(old.slug)
                let i = ensure(old.slug)
                if records[i].deployWorkflows == nil { records[i].deployWorkflows = old.deployWorkflows }
                if records[i].verifyNotes == nil { records[i].verifyNotes = old.verifyNotes }
            }
            out[p].repositories = nil
            out[p].repositoryKeys = keys.isEmpty ? nil : keys
        }
        return (out, records.sorted { $0.id < $1.id })
    }
}

extension Repositories {
    /// The space's verification text written before repositories had their own: it moves to the
    /// space's one repository with deploy workflows, the only one it can have been about. With
    /// several, or a repository that already has its own, it stays as the space's shared part.
    static func moveVerifyText(projects: [Project], records: [Repository]) -> (projects: [Project], records: [Repository]) {
        var projects = projects
        var records = records
        for p in projects.indices {
            guard let text = projects[p].verifyText else { continue }
            let keys = Set(projects[p].repositoryKeys ?? [])
            let deploying = records.indices.filter { keys.contains(records[$0].id) && !records[$0].workflowNames.isEmpty }
            guard deploying.count == 1, records[deploying[0]].notes == nil else { continue }
            records[deploying[0]].verifyNotes = text
            projects[p].verifyInstructions = nil
        }
        return (projects, records)
    }
}

extension Project {
    /// Adds the repository to the space, or takes it off: then also the space's old per-runner
    /// ticks of its checkouts on this Mac (`known`), which would otherwise still count it as the space's.
    mutating func setListed(_ listed: Bool, key: String, known: [SessionRepo]) {
        var keys = repositoryKeys ?? []
        if listed {
            if !keys.contains(key) { keys.append(key) }
        } else {
            keys.removeAll { $0 == key }
            for repo in known where repo.slug.map(Repository.key) == key {
                let ids = repoIds(on: repo.runner)
                if ids.contains(repo.id) { setRepoIds(ids.filter { $0 != repo.id }, on: repo.runner) }
                if repo.runner == OrcaRunner.id, orcaRepoId == repo.id { orcaRepoId = nil }
            }
        }
        repositoryKeys = keys.isEmpty ? nil : keys
    }

    /// Whether the space lists the repository, by `owner/name`.
    func lists(_ slug: String?) -> Bool {
        guard let slug else { return false }
        return (repositoryKeys ?? []).contains(Repository.key(slug))
    }
}

extension AppStore {
    func repository(_ slug: String?) -> Repository? {
        guard let slug else { return nil }
        let key = Repository.key(slug)
        return repositories.first { $0.id == key }
    }

    /// The repositories a space lists, in the order the records are kept.
    func repositories(of project: Project) -> [Repository] {
        let keys = Set(project.repositoryKeys ?? [])
        return repositories.filter { keys.contains($0.id) }
    }

    /// The space's checkouts among those a runner lists, one per repository where the user chose.
    func spaceRepos(_ project: Project?, among repos: [SessionRepo]) -> [SessionRepo] {
        guard let project else { return [] }
        return Repositories.preferred(repos.filter(project.owns), local: localRepositories)
    }

    /// The `gh` account and base branch a session in this checkout starts with.
    func launchSettings(_ project: Project?, repo: SessionRepo) -> (account: String, base: String?) {
        let record = repository(repo.slug)
        return (record?.account ?? project?.githubAccount ?? "", record?.base)
    }

    /// Adds or changes a repository record.
    func upsert(_ repository: Repository) {
        if let i = repositories.firstIndex(where: { $0.id == repository.id }) {
            repositories[i] = repository
        } else {
            repositories.append(repository)
            repositories.sort { $0.id < $1.id }
        }
        save()
    }

    /// Removes a repository record and takes it off every space.
    func remove(repository: Repository) {
        repositories.removeAll { $0.id == repository.id }
        for p in projects.indices where projects[p].lists(repository.slug) {
            setListed(false, repository: repository, space: p)
        }
        localRepositories[repository.id] = nil
        LocalRepositories.save(localRepositories)
        save()
    }

    func setListed(_ listed: Bool, repository: Repository, space p: Int) {
        projects[p].setListed(listed, key: repository.id, known: knownRepos)
    }

    func setLocal(_ local: LocalRepository, for repository: Repository) {
        localRepositories[repository.id] = local
        LocalRepositories.save(localRepositories)
    }

    /// Records for checkouts whose `owner/name` has none yet; returns how many were added.
    @discardableResult
    func addRepositories(_ slugs: [String]) -> Int {
        var added = 0
        for slug in slugs where Repository.isSlug(slug) && repository(slug) == nil {
            repositories.append(Repository(slug: slug))
            added += 1
        }
        if added > 0 {
            repositories.sort { $0.id < $1.id }
            save()
        }
        return added
    }

    /// The checkouts every runner on this Mac lists for a repository.
    func checkouts(of repository: Repository) -> [SessionRepo] {
        knownRepos.filter { $0.slug.map(Repository.key) == repository.id }
    }

    /// Turns today's ticks into repository records, once per Mac, once the runners answered.
    func convertRepositoriesIfNeeded() {
        let key = "repositoriesConverted"
        guard !UserDefaults.standard.bool(forKey: key), !knownRepos.isEmpty else { return }
        let (converted, records) = Repositories.convert(projects: projects, records: repositories, known: knownRepos)
        UserDefaults.standard.set(true, forKey: key)
        guard converted != projects || records != repositories else { return }
        projects = converted
        repositories = records
        save()
    }

    /// Moves a space's verification text onto its deploying repository, once per Mac, after the
    /// repositories are records.
    func moveVerifyTextIfNeeded() {
        let key = "verifyTextMoved"
        guard UserDefaults.standard.bool(forKey: "repositoriesConverted"), !UserDefaults.standard.bool(forKey: key) else { return }
        let (moved, records) = Repositories.moveVerifyText(projects: projects, records: repositories)
        UserDefaults.standard.set(true, forKey: key)
        guard moved != projects || records != repositories else { return }
        projects = moved
        repositories = records
        save()
    }
}
