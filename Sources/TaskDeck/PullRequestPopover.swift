import SwiftUI

/// How a pull request stands, a line for each thing that decides whether it can be merged: the
/// review, the checks and the branch. Worked out from what is saved on the task, with the names
/// GitHub's fresh answer adds (`report`) once it is there.
struct PullRequestStanding: Equatable {
    enum Mood: Equatable { case good, bad, waiting, neutral }
    struct Line: Equatable {
        let mood: Mood
        let text: String
    }

    /// The whole in a few words, for the popover's title.
    let headline: String
    let lines: [Line]

    init(_ pr: TaskPullRequest, report: GitHub.PullRequestReport? = nil) {
        headline = "Pull request #\(pr.number) \(Self.summary(pr))"
        // Nothing is left to decide on one that ended, and nothing is known before the first answer.
        guard pr.isOpen, pr.checkedAt != nil else { lines = []; return }
        lines = [Self.review(pr, report?.feedback)]
            + (pr.unresolvedLabel.map { [Line(mood: .waiting, text: $0)] } ?? [])
            + [Self.checks(pr, report?.runs)]
            + (pr.sonarLabel.map { [Line(mood: .waiting, text: $0)] } ?? [])
            + (pr.conflict == true ? [Line(mood: .bad, text: "Merge conflict with its base branch")] : [])
    }

    /// "is open", "has failing checks", "waits for a review".
    static func summary(_ pr: TaskPullRequest) -> String {
        switch pr.state {
        case "merged": return "is merged"
        case "closed": return "was closed without merging"
        default: break
        }
        guard pr.checkedAt != nil else { return "is open" }
        // The order of the badge's colours, so the title says what the colour means.
        if pr.checks == "failing" { return "has failing checks" }
        if pr.conflict == true { return "has a merge conflict" }
        if (pr.waiting ?? 0) > 0 { return "waits for your answer" }
        if let unresolved = pr.unresolvedLabel { return "has \(unresolved)" }
        if let sonar = pr.sonarLabel { return "has \(sonar)" }
        if pr.draft == true { return "is a draft" }
        if OperatorActions.mergeBlockers(pr).isEmpty { return "is ready to merge" }
        if pr.checks == "pending" { return "has checks running" }
        // Approved with no checks at all: nothing says it is ready, only that it was approved.
        return pr.approved == true ? "is approved" : "waits for a review"
    }

    private static func review(_ pr: TaskPullRequest, _ feedback: GitHub.PullRequestFeedback?) -> Line {
        let waiting = pr.waiting ?? 0
        /// " by anna and ben": whose last verdict this is.
        func by(_ kind: GitHub.PullRequestFeedback.Item.Kind) -> String {
            var verdicts: [String: GitHub.PullRequestFeedback.Item.Kind] = [:]
            var order: [String] = []
            for item in feedback?.items ?? [] where item.kind != .comment {
                if verdicts[item.author] == nil { order.append(item.author) }
                verdicts[item.author] = item.kind
            }
            let names = order.filter { verdicts[$0] == kind }
            return names.isEmpty ? "" : " by \(list(names))"
        }
        if pr.changesRequested == true {
            return pr.hasFeedbackToAnswer ? Line(mood: .waiting, text: "Changes requested\(by(.changesRequested))")
                : Line(mood: .neutral, text: "Changes requested\(by(.changesRequested)), and answered since")
        }
        let comments = waiting == 1 ? "1 review or comment to answer" : "\(waiting) reviews or comments to answer"
        if pr.approved == true {
            return Line(mood: waiting > 0 ? .waiting : .good, text: "Approved\(by(.approved))" + (waiting > 0 ? ", with \(comments)" : ""))
        }
        return waiting > 0 ? Line(mood: .waiting, text: comments) : Line(mood: .neutral, text: "Not approved yet")
    }

    private static func checks(_ pr: TaskPullRequest, _ runs: GitHub.CheckRuns?) -> Line {
        // The saved state moves on with every background round; names of an older answer do not fit it.
        let runs = runs?.state == pr.checks ? runs : nil
        switch pr.checks {
        case "failing":
            return Line(mood: .bad, text: "Checks failed" + (runs.map { ": \(list($0.failed))" } ?? ""))
        case "pending":
            return Line(mood: .waiting, text: "Checks not finished" + (runs.map { ": \(list($0.unfinished))" } ?? ""))
        case "passing":
            let count = runs?.passed.count ?? 0
            return Line(mood: .good, text: count == 0 ? "Checks passing" : count == 1 ? "1 check passing" : "\(count) checks passing")
        default:
            return Line(mood: .neutral, text: "No checks on the last commit")
        }
    }

    /// "a", "a and b", "a, b, c and 4 more".
    static func list(_ names: [String]) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        if names.count > 4 { return names.prefix(3).joined(separator: ", ") + " and \(names.count - 3) more" }
        return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }
}

/// What a click on a pull request's badge shows: how it stands, what waits for an answer, and
/// the way to GitHub. What is saved shows at once; GitHub is asked again each time it opens.
struct PullRequestPopover: View {
    @Environment(AppStore.self) private var store
    let taskId: UUID
    /// `TaskPullRequest.id`.
    let id: String
    @State private var report: GitHub.PullRequestReport?
    @State private var asking = true

    var body: some View {
        // Read from the store, not handed in: the answer changes it while the popover is open.
        if let task = store.task(taskId), let pr = task.pullRequestList.first(where: { $0.id == id }) {
            PullRequestSummary(pr: pr, report: report, asking: asking) {
                if let page = pr.url {
                    Button("Open Pull Request") { Browser.open(page, space: store.project(task.projectId)) }
                        .keyboardShortcut(.defaultAction)
                }
                let asks = PullRequestAsk.fitting(pr)
                if !asks.isEmpty, store.sessionToAsk(about: pr, task: task) != nil {
                    Menu("Ask Session") {
                        ForEach(asks, id: \.self) { ask in
                            Button(ask.button) { store.ask(ask, pullRequest: pr.id, task: task.id) }
                        }
                    }
                    .fixedSize()
                    .tint(nil)
                    .help("Sends the pull request's session a message about it, as if typed there.")
                }
            }
            .task {
                report = await store.readPullRequest(id, of: taskId)
                asking = false
            }
        }
    }
}

/// The popover's content, apart from the store so it can be drawn on its own.
struct PullRequestSummary<Actions: View>: View {
    let pr: TaskPullRequest
    /// GitHub's answer since the popover opened; nil while asking, or when none came.
    let report: GitHub.PullRequestReport?
    let asking: Bool
    @ViewBuilder let actions: Actions

    var body: some View {
        let standing = PullRequestStanding(pr, report: report)
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(standing.headline).font(.headline)
                if let title = pr.title, !title.isEmpty { Text(verbatim: title).textSelection(.enabled) }
                Text(verbatim: facts).font(.caption).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            if !standing.lines.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(standing.lines, id: \.text) { line in row(line) }
                }
            }
            if pr.isOpen, let waiting = report?.feedback.waiting, !waiting.isEmpty { comments(waiting) }
            freshness
            HStack(spacing: 8) { actions }
        }
        .padding(14)
        .frame(width: 340, alignment: .leading)
    }

    private func row(_ line: PullRequestStanding.Line) -> some View {
        let look: (icon: String, color: Color) = switch line.mood {
        case .good: ("checkmark.circle.fill", .green)
        case .bad: ("xmark.circle.fill", .red)
        case .waiting: ("clock.fill", .orange)
        case .neutral: ("circle", .secondary)
        }
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: look.icon).foregroundStyle(look.color).frame(width: 16)
            Text(verbatim: line.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }

    /// The newest of what waits for an answer, each cut short: the whole is on GitHub.
    private func comments(_ waiting: [GitHub.PullRequestFeedback.Item]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(waiting.suffix(3).reversed(), id: \.id) { item in
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: "\(item.author) · \(item.at.formatted(.relative(presentation: .numeric)))")
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    if !item.plain.isEmpty {
                        // Verbatim: somebody else's words, never read as Markdown.
                        Text(verbatim: item.plain).font(.callout).lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if waiting.count > 3 {
                Text("and \(waiting.count - 3) more").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    private var facts: String {
        func on(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .omitted) }
        if let merged = pr.mergedAt { return "\(pr.slug) · merged \(on(merged))" }
        if pr.state == "closed", let closed = pr.closedAt { return "\(pr.slug) · closed \(on(closed))" }
        return pr.slug + (pr.createdAt.map { " · opened \(on($0))" } ?? "") + (pr.isOpen && pr.draft == true ? " · draft" : "")
    }

    /// How old the answer shown is. One that failed says so: the lines above are then from before.
    private var freshness: some View {
        HStack(spacing: 5) {
            if asking {
                ProgressView().controlSize(.mini)
                Text("Asking GitHub…")
            } else if report != nil {
                Text("As GitHub says now")
            } else if let checked = pr.checkedAt {
                Text("GitHub did not answer. This is from \(checked.formatted(.relative(presentation: .numeric))).")
            } else {
                Text("GitHub did not answer.")
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}
