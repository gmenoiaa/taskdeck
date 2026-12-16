import SwiftUI

/// How far a space's repositories are with what TaskDeck needs to know about production.
struct SpaceSetup: Identifiable, Equatable {
    var id: UUID
    var name: String
    var color: Color
    var rule: DeployRule
    var total: Int
    var ready: Int
    /// Repositories with nothing set, no draft and none being written: what a round of drafts is for.
    var empty: Int
    var drafting: Int
    var drafts: Int

    /// Whether a repository has what its space's rule asks for: where the space looks at GitHub,
    /// how it deploys; elsewhere only how to check it.
    static func isReady(_ repository: Repository, rule: DeployRule) -> Bool {
        rule == .workflows ? !repository.deploySigns.isEmpty : repository.notes != nil
    }

    var line: String {
        switch rule {
        case .off: "Merges are not followed here. Turn it on in Edit Space, After merge."
        case .workflows: "\(ready) of \(total) say how they deploy"
        case .merge: "In production once merged. \(ready) of \(total) say how to check it."
        case .manual: "In production when you say so. \(ready) of \(total) say how to check it."
        }
    }
}

/// What a repository's row says under its name.
enum RepositoryStanding: Equatable {
    case drafting, drafted, failed(String), ready(String), empty

    static func of(_ repository: Repository, drafting: Bool, drafted: Bool, problem: String?) -> RepositoryStanding {
        if drafting { return .drafting }
        if drafted { return .drafted }
        if !repository.deploySigns.isEmpty { return .ready(repository.deploySigns.joined(separator: ", ")) }
        if let problem { return .failed(problem) }
        return repository.notes == nil ? .empty : .ready("Only how to check it")
    }

    var text: String {
        switch self {
        case .drafting: "Claude is reading it…"
        case .drafted: "Draft to review"
        case .failed: "The draft failed"
        case .ready(let how): how
        case .empty: "Not set up"
        }
    }
}

struct RepositoryRow: View {
    let repository: Repository
    let standing: RepositoryStanding

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(repository.displayName).lineLimit(1)
                Text(standing.text).font(.caption).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(standing == .empty ? .tertiary : .secondary)
            }
            Spacer(minLength: 4)
            switch standing {
            case .drafting: ProgressView().controlSize(.mini)
            case .drafted: Image(systemName: "sparkles").foregroundStyle(Theme.accent)
            case .failed(let problem): Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help(problem)
            case .ready: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .empty: EmptyView()
            }
        }
        .padding(.vertical, 2)
        .help(repository.slug)
    }
}

/// The window's first page: each space with how many of its repositories are set up, and the way
/// to have Claude draft the rest.
struct RepositoryOverview: View {
    let spaces: [SpaceSetup]
    let canDraft: Bool
    let draft: (UUID) -> Void
    let review: (UUID) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("From merge to production").font(.title2.weight(.semibold))
                    Text("Tell TaskDeck how each repository deploys, and the operator knows when a task is live and can check it. Claude can read a repository and draft this. Nothing is saved until you accept it.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 10) {
                    ForEach(spaces) { card($0) }
                }
                if !canDraft {
                    Label("Drafting needs Claude Code, which was not found on this Mac.", systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("For a draft, Claude gets the repository's workflows, recent runs and deployments, readme and deploy documents, on the space's own Claude login. Files that hold secrets are never read.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(24)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func card(_ space: SpaceSetup) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle().fill(space.color).frame(width: 8, height: 8)
                    Text(space.name).font(.headline)
                }
                Text(space.line).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if space.rule != .off {
                    ProgressView(value: Double(space.ready), total: Double(max(space.total, 1)))
                        .tint(.green).controlSize(.small)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                if space.drafts > 0 {
                    Button("Review \(space.drafts) Draft\(space.drafts == 1 ? "" : "s")") { review(space.id) }
                        .buttonStyle(.borderedProminent).tint(Theme.accent)
                }
                if space.drafting > 0 {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Drafting \(space.drafting)").font(.callout).foregroundStyle(.secondary)
                    }
                }
                if space.empty > 0, space.rule != .off {
                    Button { draft(space.id) } label: { Label("Draft \(space.empty) with Claude", systemImage: "sparkles") }
                        .tint(nil).disabled(!canDraft)
                        .help("Claude reads the \(space.empty) repositories with nothing set, two at a time")
                }
            }
            // The same width on every card, so their bars line up.
            .frame(width: space.rule == .off ? nil : 170, alignment: .trailing)
        }
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }
}
