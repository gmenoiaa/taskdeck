import SwiftUI

/// Where the operator stands, in a few words, and the colour of its dot.
struct OperatorStanding: Equatable {
    var text: String
    var color: Color
    var icon: String

    @MainActor
    static func of(_ store: AppStore) -> OperatorStanding {
        guard let session = store.operatorState.session else {
            return OperatorStanding(text: "Not running", color: .secondary, icon: "steeringwheel")
        }
        if store.operatorWaits > 0 {
            return OperatorStanding(text: "Waiting for news on the board", color: .green, icon: "steeringwheel")
        }
        guard let status = store.operatorStatus else {
            return OperatorStanding(text: Date().timeIntervalSince(session.startedAt) < 120 ? "Starting…" : "\(Runners.label(of: session)) is not answering",
                                    color: .secondary, icon: "steeringwheel")
        }
        switch status.kind {
        case .working: return OperatorStanding(text: "Working", color: .green, icon: "steeringwheel")
        case .monitoring: return OperatorStanding(text: "Waiting for news on the board", color: .green, icon: "steeringwheel")
        case .yourTurn:
            return OperatorStanding(text: status.ask != nil ? "Asks you something" : "Stopped, your turn",
                                    color: .orange, icon: "steeringwheel")
        case .idle, .prOpen, .prMerged, .prClosed:
            return OperatorStanding(text: "Stopped", color: .orange, icon: "steeringwheel")
        case .gone: return OperatorStanding(text: "Ended", color: .secondary, icon: "steeringwheel")
        }
    }
}

/// The board's status bar: the operator's state, and a panel to start, open or stop it. Nothing
/// while operator sessions may not use the board.
struct OperatorStatusView: View {
    @Environment(AppStore.self) private var store
    @AppStorage(BoardAccess.key) private var boardShared = false
    @State private var showing = false

    var body: some View {
        if boardShared {
            let standing = OperatorStanding.of(store)
            let running = store.operatorState.session != nil
            Button { showing.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: standing.icon)
                    if running { Circle().fill(standing.color).frame(width: 6, height: 6) }
                    Text(verbatim: title(standing, running: running)).lineLimit(1)
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Operator: \(standing.text)")
            .accessibilityLabel("Operator: \(standing.text)")
            .popover(isPresented: $showing, arrowEdge: .top) {
                // The status bar's smaller font would reach into the panel.
                OperatorPanel().environment(store).font(.body)
            }
        }
    }

    /// Worded only when it is not simply at work: the green dot says that, and the bar is short.
    private func title(_ standing: OperatorStanding, running: Bool) -> String {
        let suggested = store.operatorState.suggestions.count
        return (running && standing.color != .green ? "Operator: \(standing.text)" : "Operator")
            + (suggested > 0 ? " · \(suggested) suggested" : "")
    }
}

private struct OperatorPanel: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let standing = OperatorStanding.of(store)
        let session = store.operatorState.session
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle().fill(standing.color).frame(width: 8, height: 8)
                Text("Operator").font(.headline)
                Text(standing.text).foregroundStyle(.secondary)
                Spacer()
            }
            if let session {
                Text("\(Runners.label(of: session)) · \(session.name)")
                    .font(.caption).foregroundStyle(.secondary)
                if let ask = store.operatorStatus?.summary, store.operatorStatus?.kind == .yourTurn {
                    Text(ask).font(.caption).lineLimit(4)
                }
            } else {
                Text("Starts in \(store.operatorRunner.label) with \(store.operatorAgent.label), and sees \(sharedSpaces).")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem = store.operatorProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                if store.operatorNeedsTrust {
                    Button("Open Claude Code in the operator's folder") { store.trustOperatorFolder() }
                        .help("Accept Claude Code's trust question there once, type /exit, then Start again.")
                }
            }
            HStack {
                if !store.operatorRunning {
                    Button(store.operatorStarting ? "Starting…" : "Start") { Task { await store.startOperator() } }
                        .disabled(store.operatorStarting || !BoardAccess.enabled)
                }
                if let session {
                    Button("Open") { Task { await store.openOperator() } }
                    if store.canStop(session) {
                        Button("Stop") { Task { await store.stopOperator() } }
                    }
                    if store.operatorStatus?.isBusy != true {
                        Button("Forget") { store.forgetOperator() }
                            .help("Take it off here. Its conversation and checkout stay in \(Runners.label(of: session)).")
                    }
                }
                Spacer()
                Button("Log") { openWindow(id: "operator") }
            }
            if !store.operatorState.suggestions.isEmpty {
                Divider()
                Text("Suggested").font(.subheadline.weight(.semibold))
                ForEach(store.operatorState.suggestions) { suggestion in
                    if let task = store.task(suggestion.task) {
                        Button {
                            store.openTask = task.id
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(AppStore.label(task)).lineLimit(1)
                                Text(suggestion.reason).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if !BoardAccess.enabled {
                Button("Turn on the board in Settings…") { openSettings() }
                    .buttonStyle(.link)
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private var sharedSpaces: String {
        let names = store.projects.filter(\.operatorSees).map(\.name)
        return names.isEmpty ? "no space yet (Edit space, Operator)" : names.joined(separator: ", ")
    }
}

/// On a card the operator suggested: why, and the user's two answers.
struct SuggestionBadge: View {
    @Environment(AppStore.self) private var store
    let suggestion: OperatorSuggestion
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 3) {
                Image(systemName: "steeringwheel").font(.system(size: 9, weight: .bold))
                Text("Suggested").font(.caption.weight(.medium))
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 2)
            .foregroundStyle(.blue)
            .background(Color.blue.opacity(0.15), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("The operator suggests starting this: \(suggestion.reason)")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("The operator suggests starting this").font(.headline)
                Text(suggestion.reason).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                HStack {
                    if let column = store.queueColumn {
                        Button("Queue for agents") {
                            showing = false
                            store.answerSuggestion(suggestion.task, queue: true)
                        }
                        .help("Moves the card to “\(column.displayName)”, where the agent queue starts it.")
                    }
                    Button("Dismiss") {
                        showing = false
                        store.answerSuggestion(suggestion.task, queue: false)
                    }
                    .help("Not suggested again until the card moves to another column.")
                }
            }
            .padding(14)
            .frame(width: 320)
        }
    }
}

/// On a card the operator judged: whether it can start, and why. Also shown while a scout looks
/// into it. A verdict is hidden once the card leaves the column it was given in.
struct ReadinessBadge: View {
    @Environment(AppStore.self) private var store
    let task: TaskItem
    @State private var showing = false

    private var readiness: OperatorReadiness? {
        store.operatorState.readiness(for: task.id).flatMap { $0.column == task.status ? $0 : nil }
    }
    private var scout: OperatorScout? { store.operatorState.scout(for: task.id) }

    var body: some View {
        if readiness != nil || scout?.running == true {
            Button { showing = true } label: { chip }
                .buttonStyle(.plain)
                .help(help)
                .popover(isPresented: $showing, arrowEdge: .bottom) { details }
        }
    }

    private var colour: Color {
        guard let readiness else { return .purple }
        switch readiness.verdict {
        case .ready: return .green
        case .blocked: return .orange
        case .unclear: return .gray
        }
    }

    private var stale: Bool { readiness?.staleSince != nil }

    private var chip: some View {
        HStack(spacing: 3) {
            Image(systemName: readiness == nil ? "binoculars" : "steeringwheel").font(.system(size: 9, weight: .bold))
            Text(readiness?.verdict.label ?? "Scouting").font(.caption.weight(.medium))
            if readiness != nil, scout?.running == true {
                Image(systemName: "binoculars").font(.system(size: 9, weight: .bold))
            }
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 7).padding(.vertical, 2)
        .foregroundStyle(colour)
        .background(colour.opacity(stale ? 0.05 : 0.15), in: Capsule())
        .overlay {
            if stale { Capsule().strokeBorder(colour.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 2])) }
        }
        .contentShape(Capsule())
    }

    private var help: String {
        var parts: [String] = []
        if let readiness {
            parts.append("Operator: \(readiness.verdict.label.lowercased()) — \(readiness.reason)")
            if stale { parts.append("Out of date: the ticket changed since.") }
        }
        if scout?.running == true { parts.append("A read-only scout session is looking into it.") }
        return parts.joined(separator: "\n")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let readiness {
                Text("The operator says: \(readiness.verdict.label.lowercased())").font(.headline)
                Text(readiness.reason).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if let blocker = readiness.blockedBy {
                    Text("Waits on \(blocker)").font(.callout)
                }
                Text(readiness.at.formatted(.relative(presentation: .named))
                     + (stale ? " · out of date, the ticket changed since" : ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let scout {
                if readiness != nil { Divider() }
                Text(scout.running ? "A scout is looking into it" : "What the scout found").font(.headline)
                Text("Asked: \(scout.question)").font(.callout).fixedSize(horizontal: false, vertical: true)
                if let answer = scout.answer {
                    ScrollView {
                        Text(answer).font(.callout).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 220)
                }
                Text("Read-only session \(scout.session.name), started \(scout.startedAt.formatted(.relative(presentation: .named))).")
                    .font(.caption).foregroundStyle(.secondary)
                if let problem = scout.removeProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                }
            }
            HStack {
                if scout?.running == true, let session = scout?.session {
                    Button("Open Scout") { Task { await Runners.reveal(session) } }
                }
                if readiness != nil {
                    Button("Clear") {
                        showing = false
                        Task { _ = await store.setReadiness(task, verdict: nil, reason: "", blockedBy: nil) }
                    }
                    .help("Takes the verdict off the card. The operator may judge the task again.")
                }
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}

/// On a card whose pull request the operator says is ready to merge. Merging is the user's.
struct MergeableBadge: View {
    let mark: OperatorMergeable
    let link: URL?
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 3) {
                Image(systemName: "checkmark.seal").font(.system(size: 9, weight: .bold))
                Text("Ready to merge").font(.caption.weight(.medium))
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 2)
            .foregroundStyle(.teal)
            .background(Color.teal.opacity(0.15), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("The operator says pull request #\(mark.number) is ready to merge: \(mark.reason)")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Pull request #\(mark.number) is ready to merge").font(.headline)
                Text(mark.reason).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Text("Approved, checks passing, no conflict and nothing waiting, as GitHub last said. The operator never merges: that is yours.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let link {
                    Link("Open Pull Request", destination: link)
                }
            }
            .padding(14)
            .frame(width: 320)
        }
    }
}

/// On a card with merges the operator follows to production: what the whole task waits for, or
/// what the check found. The popover lists every merge, and what is still open.
struct ProductionBadge: View {
    @Environment(AppStore.self) private var store
    let task: TaskItem
    @State private var showing = false

    var body: some View {
        if let production = store.boardProduction(task, detailed: true) {
            let open = task.pullRequestList.filter(\.isOpen)
            let look = Self.look(production, open: open)
            Button { showing = true } label: {
                HStack(spacing: 3) {
                    Image(systemName: look.icon).font(.system(size: 9, weight: .bold))
                    Text(look.title).font(.caption.weight(.medium))
                }
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 7).padding(.vertical, 2)
                .foregroundStyle(look.color)
                .background(look.color.opacity(0.15), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(production.waitingFor.isEmpty ? "On the way to production: \(production.state.rawValue)"
                  : production.waitingFor.joined(separator: "\n"))
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                ProductionDetails(production: production, pullRequests: task.pullRequestList,
                                  byWorkflows: store.project(task.projectId)?.deploy == .workflows,
                                  hasInstructions: store.project(task.projectId).map { store.verifyText($0, for: production.merges.map(\.repository)) != nil } ?? false) { store.markDeployed($0) }
            }
        }
    }

    private static func look(_ p: BoardProduction, open: [TaskPullRequest]) -> (title: String, icon: String, color: Color) {
        switch p.state {
        case .waitingForPullRequests:
            return (open.count == 1 ? "Waiting for #\(open[0].number)" : "Waiting for \(open.count) PRs", "clock", .secondary)
        case .waitingForDeploy where p.merges.count > 1:
            return ("\(p.merges.filter { $0.deployedAt != nil }.count) of \(p.merges.count) deployed", "clock", .secondary)
        default:
            return look(p.state)
        }
    }

    static func look(_ state: BoardProduction.State) -> (title: String, icon: String, color: Color) {
        switch state {
        case .passed: ("Verified", "checkmark.shield", .green)
        case .failed: ("Failed in production", "xmark.shield", .red)
        case .unclear: ("Unclear in production", "questionmark.diamond", .orange)
        case .verifying: ("Verifying", "magnifyingglass", .teal)
        case .waitingForPullRequests, .waitingForDeploy: ("Waiting for deploy", "clock", .secondary)
        case .notSeen: ("Deploy not seen", "clock.badge.exclamationmark", .orange)
        case .deployed, .verifierDone: ("In production", "shippingbox", .teal)
        }
    }
}

/// Every pull request between the task and production: the open ones, then each merge with how
/// far it got and a button to say it is deployed.
struct ProductionDetails: View {
    let production: BoardProduction
    let pullRequests: [TaskPullRequest]
    /// The space follows deploys by workflows, so a repository with none is worth a word.
    let byWorkflows: Bool
    /// There is something to tell a verifier; without it none starts.
    let hasInstructions: Bool
    /// Given `TaskPullRequest.id`s.
    let markDeployed: ([String]) -> Void

    var body: some View {
        let open = pullRequests.filter(\.isOpen)
        let waiting = production.merges.filter { $0.deployedAt == nil }.map(\.id)
        VStack(alignment: .leading, spacing: 10) {
            Text("On the way to production").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(open) { pr in
                        row(icon: PullRequestIcon.name, color: .secondary, name: OperatorProduction.name(pr.slug, pr.number), url: pr.url,
                            title: pr.title, text: pr.draft == true ? "Draft, not merged yet." : "Open, not merged yet.")
                    }
                    ForEach(production.merges) { merge in
                        let pr = pullRequests.first { $0.id == merge.id }
                        let look = ProductionBadge.look(merge.state)
                        VStack(alignment: .leading, spacing: 4) {
                            row(icon: look.icon, color: look.color, name: merge.name, url: pr?.url, title: pr?.title, text: summary(merge))
                            if let reason = merge.reason {
                                Text(reason).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            }
                            if merge.verdict == nil, let answer = merge.answer {
                                Text(answer).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if merge.deployedAt == nil {
                                Button("Mark Deployed") { markDeployed([merge.id]) }
                                    .controlSize(.small)
                                    .help("Say this merge is in production")
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 340)
            .fixedSize(horizontal: false, vertical: true)
            if waiting.count > 1 {
                Button("Mark All \(waiting.count) Deployed") {
                    markDeployed(waiting)
                }
                .help("Say every merge listed here is in production")
            }
            if !production.waitingFor.isEmpty {
                Text(hasInstructions ? "The operator checks the task once all of these are in production."
                     : "There are no instructions for checking these in production (Edit space, After merge), so the operator will not check them.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: 360)
    }

    private func row(icon: String, color: Color, name: String, url: URL?, title: String?, text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                RowIcon(name: icon, pullRequest: PullRequestIcon.badge).font(.caption.weight(.bold)).foregroundStyle(color)
                if let url { Link(name, destination: url) } else { Text(name) }
            }
            .font(.callout.weight(.semibold))
            if let title { Text(title).font(.callout).lineLimit(2).help(title) }
            Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func summary(_ merge: BoardProduction.Merge) -> String {
        var text = "Merged \(merge.mergedAt.formatted(date: .abbreviated, time: .shortened))."
        if let at = merge.deployedAt {
            text += " In production since \(at.formatted(date: .abbreviated, time: .shortened))"
            if let via = merge.via { text += via == "you" ? ", as you said." : " (\(via))." } else { text += "." }
        } else if merge.state == .notSeen {
            text += " GitHub did not show it deployed within ten days."
        } else if merge.onlyUserKnows == true, byWorkflows {
            text += " Its repository has no deploy workflow or environment set (Window, Repositories, where Claude can draft them), so TaskDeck cannot see its deploy."
        } else {
            text += " Not seen in production yet."
        }
        if merge.state == .verifying { text += " A verifier session is checking it now." }
        return text
    }
}
