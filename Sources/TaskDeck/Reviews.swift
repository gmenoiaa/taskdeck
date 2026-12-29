import SwiftUI

/// Where a review stands: the sections of the Inbox's Reviews tab, in their order.
enum ReviewGroup: CaseIterable {
    case asked, underWay, finished

    var heading: String {
        switch self {
        case .asked: return "Asked of you"
        case .underWay: return "Under way"
        case .finished: return "Finished"
        }
    }
}

/// A row of the Reviews tab: a review asked of the user and not started, or one started, which is
/// a task marked as a review (`TaskItem.review`) that never shows as a card.
struct ReviewEntry: Identifiable {
    let pullRequest: CodeReview.PullRequest
    /// The request still standing for it, when the review was asked for.
    let request: ReviewRequest?
    /// Nil while it was only asked for.
    let task: TaskItem?
    let space: UUID?

    var id: String { task?.id.uuidString ?? Reviews.id(pullRequest) }
    var group: ReviewGroup { task.map { $0.reviewEnded == nil ? .underWay : .finished } ?? .asked }
    var title: String { task.map(Reviews.title) ?? request?.title ?? "" }

    func matches(_ search: String) -> Bool {
        WordSearch.matches(search, in: [title, "\(pullRequest.slug)#\(pullRequest.number)", request?.author])
    }
}

enum Reviews {
    static let merged = "merged", closed = "closed", done = "done"

    /// As `ReviewRequest.id` writes it.
    static func id(_ pullRequest: CodeReview.PullRequest) -> String { "\(pullRequest.slug.lowercased())#\(pullRequest.number)" }

    /// The reviews started, newest first, then the requests no review was started for.
    /// `requests` are the ones told and still standing.
    static func entries(tasks: [TaskItem], requests: [ReviewRequest], spaces: [Project]) -> [ReviewEntry] {
        let asked = Dictionary(requests.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var started = Set<String>()
        var rows: [ReviewEntry] = []
        for task in tasks.filter({ $0.isReview && !$0.archived }).sorted(by: { $0.createdAt > $1.createdAt }) {
            guard let pullRequest = CodeReview.pullRequest(task.url) else { continue }
            started.insert(id(pullRequest))
            rows.append(ReviewEntry(pullRequest: pullRequest, request: asked[id(pullRequest)], task: task, space: task.projectId))
        }
        for request in requests where !started.contains(request.id) {
            rows.append(ReviewEntry(pullRequest: request.pullRequest, request: request, task: nil,
                                    space: spaces.first { $0.owns(slug: request.slug) }?.id))
        }
        return rows
    }

    /// The pull request's own title: a review's task is named "Review: …" for the lists that show
    /// it among tasks (the standup, tracked time), which says nothing in a list of reviews.
    /// Empty for one named after its reference alone, which the row shows anyway.
    static func title(of task: TaskItem) -> String {
        guard task.title.hasPrefix("Review:") || task.title.hasPrefix("Review ") else { return task.title }
        let marks = CharacterSet(charactersIn: ": ")
        var text = String(task.title.dropFirst("Review".count)).trimmingCharacters(in: marks)
        if let ref = CodeReview.pullRequest(task.url)?.ref, text.hasPrefix(ref) {
            text = String(text.dropFirst(ref.count)).trimmingCharacters(in: marks)
        }
        return text
    }

    /// A card made for a review before reviews had a list of their own: its link is a pull
    /// request and the review sheet named it. One the user turned back into a card says `false`.
    static func isOldCard(_ task: TaskItem) -> Bool {
        task.review == nil && task.title.hasPrefix("Review") && CodeReview.pullRequest(task.url) != nil
    }

    /// What Clean Up does with a finished review.
    enum Cleanup: Equatable {
        /// Its worktrees are removed, then it is archived.
        case remove([TaskWorktree])
        /// No worktree of this Mac is left: it is only archived.
        case archive
        /// Not now, and why.
        case wait(String)
    }

    /// `live` are the review's sessions of this Mac whose worktree is still there, or may be (a
    /// runner that did not answer); `removable` those of them that can go now.
    static func cleanup(task: UUID, live: [AgentSession], removable: [AgentSession], busy: Bool) -> Cleanup {
        if live.isEmpty { return .archive }
        let ids = Set(removable.compactMap(\.worktreeId))
        guard live.allSatisfy({ $0.worktreeId.map(ids.contains) == true }) else {
            return .wait(busy ? "Its session is still at work. Stop it first." : "Its runner does not answer right now.")
        }
        return .remove(live.map { TaskWorktree(taskId: task, session: $0) })
    }
}

extension AppStore {
    static let reviewCardsConvertedKey = "reviewCardsConverted"

    var reviewEntries: [ReviewEntry] {
        Reviews.entries(tasks: tasks, requests: reviewRequests.open, spaces: projects)
    }

    /// The toolbar's number: reviews asked for and not started, and those whose session waits.
    var reviewsWaiting: Int {
        reviewEntries.filter { entry in
            guard let task = entry.task else { return true }
            return entry.group == .underWay && sessions(of: task).contains { status(of: $0)?.kind == .yourTurn }
        }.count
    }

    /// The review under way for a pull request, when there is one.
    func review(of pullRequest: CodeReview.PullRequest) -> TaskItem? {
        tasks.first { $0.isReview && !$0.archived && CodeReview.pullRequest($0.url) == pullRequest }
    }

    /// The task that stands for a review: the one already there for the pull request, under way
    /// again, else a new one. A Jira space would ask Jira about any reference every refresh, so
    /// there the pull request is named in the title instead.
    func reviewTask(for pullRequest: CodeReview.PullRequest, title: String, space: UUID?) -> TaskItem {
        if var known = review(of: pullRequest) {
            known.reviewEnded = nil
            return known
        }
        let heading = title.isEmpty ? pullRequest.ref : title
        let asRef = project(space)?.kind != .jira
        var task = TaskItem(projectId: space, ref: asRef ? pullRequest.ref : "",
                            title: asRef ? "Review: \(heading)" : "Review \(pullRequest.ref): \(title)",
                            url: pullRequest.url,
                            status: columns.first { $0.role == .inProgress }?.id ?? defaultColumnId)
        task.title = task.title.trimmingCharacters(in: CharacterSet(charactersIn: ": "))
        task.review = true
        return task
    }

    /// Once per Mac: the cards the review sheet used to make become reviews.
    func convertReviewCards() {
        guard !UserDefaults.standard.bool(forKey: Self.reviewCardsConvertedKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.reviewCardsConvertedKey)
        var changed = false
        for i in tasks.indices where Reviews.isOldCard(tasks[i]) {
            tasks[i].review = true
            changed = true
        }
        if changed { save() }
    }

    /// "Start Review" on a request's banner or row: starts the review with what the sheet would
    /// have filled in, without showing it. The press is the user's decision; nothing starts a
    /// review by itself. Where the sheet has something to ask (no space works in the repository,
    /// its runner waits for somebody to send the first message, or does not have the repository
    /// yet), the sheet opens instead, and the answer is false. With `show`, the Reviews tab opens
    /// on the review once it is listed: for a press somewhere that does not list it.
    @discardableResult
    func startReviewNow(_ link: String, show: Bool = false) async -> Bool {
        guard let pullRequest = CodeReview.pullRequest(link) else { return false }
        func underWay() -> Bool {
            guard let known = review(of: pullRequest), known.reviewEnded == nil,
                  !sessions(of: known).isEmpty || known.startRequest != nil else { return false }
            if show { openInbox = .reviews }
            return true
        }
        if underWay() { return true }
        guard let space = projects.first(where: { $0.owns(slug: pullRequest.slug) }) else { return showReviewSheet(link) }
        let runner = runner(for: space)
        guard runner.isAvailable, runner.capabilities.contains(.startsAlone),
              let repos = try? await runner.repos(),
              repos.contains(where: { $0.slug?.caseInsensitiveCompare(pullRequest.slug) == .orderedSame }) else {
            return showReviewSheet(link)
        }
        var title = reviewRequests.open.first { $0.id == Reviews.id(pullRequest) }?.title ?? ""
        if title.isEmpty, let page = URL(string: pullRequest.url) {
            title = await GitHub.pullRequestDetail(page, account: reviewAccount(pullRequest, space: space))?.title ?? ""
        }
        let prompt = CodeReview.prompt(template: CodeReview.template(space: space, app: codeReviewPrompt),
                                       pullRequest: pullRequest, title: title)
        guard runner.promptProblem(prompt) == nil else { return showReviewSheet(link) }
        // Pressed twice, or started from the sheet meanwhile.
        if underWay() { return true }
        let task = reviewTask(for: pullRequest, title: title, space: space.id)
        upsert(task)
        // A request for this Mac: the same start another Mac's request gets, with its errors
        // kept on the review and told.
        requestStart(SessionRequest(
            host: Machine.id, runner: runner.id, agent: agent(for: space, runner: runner, slug: pullRequest.slug).id,
            repoName: pullRequest.repoName, repoSlug: pullRequest.slug,
            name: Sessions.worktreeName(ref: "review-\(pullRequest.repoName)-\(pullRequest.number)", title: ""),
            prompt: prompt, comment: "Review \(pullRequest.ref) \(title)".trimmingCharacters(in: .whitespaces),
            pullRequest: pullRequest.number, review: true), for: task.id)
        if show { openInbox = .reviews }
        return true
    }

    /// The sheet is the main window's, and a banner's button does not bring the app forward.
    private func showReviewSheet(_ link: String) -> Bool {
        openReview = link
        NSApp.activate(ignoringOtherApps: true)
        return false
    }

    /// The account the review was asked of, which can read the repository for certain; else the
    /// repository's own, else the space's.
    func reviewAccount(_ pullRequest: CodeReview.PullRequest, space: Project?) -> String {
        reviewRequests.account(for: pullRequest) ?? launchSettings(space, slug: pullRequest.slug).account
    }

    func finishReview(_ id: UUID) { setReviewEnded(Reviews.done, id) }
    func reopenReview(_ id: UUID) { setReviewEnded(nil, id) }

    private func setReviewEnded(_ how: String?, _ id: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id && $0.isReview }) else { return }
        tasks[i].reviewEnded = how
        save()
    }

    /// Puts a review on the board as an ordinary card, for one that was never a review.
    func showReviewAsCard(_ id: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        // Not nil, which `Reviews.isOldCard` would take for a card not looked at yet.
        tasks[i].review = false
        tasks[i].reviewEnded = nil
        save()
    }

    func reviewCleanup(_ task: TaskItem) -> Reviews.Cleanup {
        let live = sessions(of: task).filter { !$0.isRemote && $0.worktreeId != nil && status(of: $0)?.kind != .gone }
        return Reviews.cleanup(task: task.id, live: live, removable: removableSessions(of: task),
                               busy: live.contains { status(of: $0)?.isBusy == true })
    }

    /// After worktrees were removed, in the cleanup window or by the banner's button: the finished
    /// reviews among their tasks that have none left.
    func archiveCleanedReviews(_ ids: [UUID]) {
        for id in Set(ids) {
            guard let task = task(id), task.isReview, !task.archived, task.reviewEnded != nil,
                  reviewCleanup(task) == .archive else { continue }
            archive(task: id)
        }
    }

    /// "Clean Up" on the banner of a review whose pull request ended. There is nobody to confirm
    /// with, so nothing is forced: a worktree with uncommitted changes stays, and the Reviews tab
    /// opens on what is left.
    func cleanUpReview(_ id: UUID) async {
        guard let task = task(id), task.isReview, !task.archived else { return }
        await refreshSessionStatuses(force: true)
        switch reviewCleanup(task) {
        case .archive: archive(task: id)
        case .remove(let items):
            _ = await removeWorktrees(items)
            archiveCleanedReviews([id])
            if self.task(id)?.archived != true { openInbox = .reviews }
        case .wait: openInbox = .reviews
        }
    }

    /// Asks GitHub whether the pull requests under review are still open, and says so once when
    /// one was merged or closed: its review is over and its worktree can go. Only on the lead Mac.
    func refreshReviewStates() async {
        guard isLead, !refreshingReviewStates else { return }
        refreshingReviewStates = true
        defer { refreshingReviewStates = false }
        // As for the requests: another Mac may have told it already.
        await waitForFirstSync()
        guard isLead else { return }
        for task in tasks where task.isReview && !task.archived && task.reviewEnded == nil {
            guard let pullRequest = CodeReview.pullRequest(task.url), let page = URL(string: pullRequest.url),
                  let detail = await GitHub.pullRequestDetail(page, account: reviewAccount(pullRequest, space: project(task.projectId))),
                  detail.state == Reviews.merged || detail.state == Reviews.closed,
                  // Asking takes a moment: finished or cleaned up by hand meanwhile.
                  let i = tasks.firstIndex(where: { $0.id == task.id }), !tasks[i].archived, tasks[i].reviewEnded == nil else { continue }
            tasks[i].reviewEnded = detail.state
            save()
            guard notify.pullRequests else { continue }
            Notifier.send(kind: .pullRequests,
                          title: "\(pullRequest.ref) was \(detail.state == Reviews.merged ? "merged" : "closed")",
                          subtitle: Reviews.title(of: task).isEmpty ? nil : Reviews.title(of: task), body: "Your review of it is over. Its worktree can be cleaned up.",
                          link: page, opens: [.reviews], cleanReview: task.id, task: task.id)
        }
    }
}

/// The Inbox's Reviews tab: the reviews asked of the user, the ones under way and the finished
/// ones. Their worktrees are removed in the cleanup window, like any other.
struct ReviewsInbox: View {
    @Environment(AppStore.self) private var store
    @State private var shown = Shown.all
    @State private var search = ""
    @State private var refreshing = false
    @Environment(\.openWindow) private var openWindow

    private enum Shown: String, CaseIterable {
        case all = "All", asked = "Asked", underWay = "Under Way", finished = "Finished"

        func takes(_ group: ReviewGroup) -> Bool {
            switch self {
            case .all: return true
            case .asked: return group == .asked
            case .underWay: return group == .underWay
            case .finished: return group == .finished
            }
        }
    }

    var body: some View {
        let space = store.inboxSpace
        let everything = store.reviewEntries
        let matching = everything.filter { (space == nil || $0.space == space) && $0.matches(search) }
        let listed = matching.filter { shown.takes($0.group) }
        let finished = matching.contains { $0.group == .finished }
        InboxPage(choices: Shown.allCases.map { choice in
                      InboxChoice(value: choice, label: choice.rawValue, count: matching.filter { choice.takes($0.group) }.count)
                  },
                  choice: $shown, search: $search, searchPrompt: "Search reviews",
                  empty: !listed.isEmpty ? nil : everything.isEmpty
                      ? ("No reviews", "eye", "Pull requests you are asked to review, and the reviews you start, show up here.")
                      : ("Nothing to show", "eye", "No review matches what is picked above."),
                  note: "Review requests are read from GitHub every five minutes.") {
            if finished {
                Button("Clean Up Worktrees…") { openWindow(id: "cleanup") }
                    .tint(nil)
                    .help("Open the window that removes worktrees no longer needed. A finished review is archived once its worktree is removed there.")
            }
            InboxRefresh(loading: refreshing) { Task { await refresh() } }
        } rows: {
            ForEach(ReviewGroup.allCases, id: \.self) { group in
                let rows = listed.filter { $0.group == group }
                if !rows.isEmpty {
                    Section("\(group.heading) (\(rows.count))") {
                        ForEach(rows) { entry in
                            ReviewRow(entry: entry, openTask: { store.openTask = $0 })
                        }
                    }
                }
            }
        }
    }

    private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        async let sessions: Void = store.refreshSessionStatuses(force: true)
        await store.refreshReviewRequests()
        await store.refreshReviewStates()
        await sessions
        refreshing = false
    }
}

/// The reviews in the toolbar's pull requests popup: the same three groups, without the search and the filters.
struct ReviewsPopup: View {
    @Environment(AppStore.self) private var store
    let close: () -> Void
    let showAll: () -> Void
    let openTask: (UUID) -> Void

    var body: some View {
        let entries = store.reviewEntries
        PopupList(title: "Reviews") {
            ShowAll(loading: false, help: "Open the Inbox, with the search and the filters (⌥⌘R)", action: showAll)
        } rows: {
            if entries.isEmpty {
                Text("No review is asked of you, and none is under way.").font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(ReviewGroup.allCases, id: \.self) { group in
                let rows = entries.filter { $0.group == group }
                if !rows.isEmpty {
                    Text("\(group.heading) (\(rows.count))")
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.top, 6)
                    ForEach(rows) { entry in
                        ReviewRow(entry: entry, close: close, openTask: openTask)
                        Divider()
                    }
                }
            }
        }
    }
}

/// A review in the toolbar's popup and in the Inbox. A click opens its session, or the pull
/// request while it has none.
struct ReviewRow: View {
    @Environment(AppStore.self) private var store
    let entry: ReviewEntry
    var close: () -> Void = {}
    let openTask: (UUID) -> Void
    @Environment(\.openWindow) private var openWindow
    @State private var replying = false
    @State private var text = ""
    @State private var problem: String?
    /// "Start Review" was pressed and the review is not listed yet: its runner is being asked.
    @State private var starting = false

    private var task: TaskItem? { entry.task }
    private var session: AgentSession? { task.flatMap { store.headlineSession(of: $0) } }
    private var status: SessionStatus? { session.flatMap { store.status(of: $0) } }
    private var waits: Bool { entry.group == .asked || (entry.group == .underWay && status?.kind == .yourTurn) }
    private var link: URL? { URL(string: entry.pullRequest.url) }

    var body: some View {
        InboxRow(icon: entry.group == .finished ? "checkmark.circle" : "eye", color: waits ? .orange : .secondary,
                 clearHelp: task == nil ? "Clear this request. It comes back if you are asked again." : nil,
                 onOpen: { open(.session, .link) },
                 onClear: { store.clearWaiting([AppStore.reviewPrefix + Reviews.id(entry.pullRequest)]) }) {
            Text(verbatim: "\(entry.pullRequest.ref) \(entry.title)".trimmingCharacters(in: .whitespaces)).lineLimit(1)
        } text: {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: [store.project(entry.space)?.name ?? "", standing].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(waits ? .orange : .secondary).lineLimit(2)
                if entry.group == .underWay, status?.kind == .yourTurn, let summary = status?.summary {
                    Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
                if let problem {
                    Text(problem).font(.caption).foregroundStyle(.red).lineLimit(3)
                }
            }
        } actions: {
            if replying, let worktree = session?.worktreeId {
                ReplyField(placeholder: "Your answer to \(session?.name ?? "the session")", text: $text,
                           send: { store.reply($0, toSession: worktree); replying = false; text = "" },
                           cancel: { replying = false })
            } else if starting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Starting…").font(.callout).foregroundStyle(.secondary)
                }
            } else {
                actions
            }
        }
    }

    /// The list stays open: the row moves to Under way once the review is listed, which is the
    /// answer to the press. Only the sheet, when the start needs the user, takes its place.
    private func startNow() {
        starting = true
        Task {
            let started = await store.startReviewNow(entry.pullRequest.url)
            starting = false
            if !started { close() }
        }
    }

    /// Where it stands, in a few words.
    private var standing: String {
        guard let task else { return entry.request?.asks ?? "" }
        var words: [String] = []
        switch task.reviewEnded {
        case Reviews.merged: words.append("Pull request merged")
        case Reviews.closed: words.append("Pull request closed without merging")
        case .some: words.append("Marked as finished")
        case nil: break
        }
        if let request = task.startRequest {
            words.append(request.error.map { "Not started: \($0)" } ?? "Starting on \(store.hostName(request.host))…")
        } else if let session {
            let place = session.isRemote ? " on \(store.hostName(session.host))" : ""
            words.append((status.map { $0.kind == .gone ? "Worktree removed" : $0.label } ?? "Session") + place)
        } else if task.reviewEnded == nil {
            words.append("No session")
        }
        return words.joined(separator: " · ")
    }

    private var actions: RowActions {
        let pullRequest = [RowAction("Open Pull Request") { open(.link) }]
        guard let task else {
            var start: [RowAction] = []
            if Runners.anyAvailable {
                start = [RowAction("Start Review") { startNow() },
                         RowAction(CodeReview.optionsButton) { close(); store.openReview = entry.pullRequest.url }]
            }
            return RowActions([start, pullRequest])
        }
        var first: [RowAction] = []
        var opens: [RowAction] = []
        var last: [RowAction] = []
        if let session, status?.kind != .gone {
            if !session.isRemote, let status, entry.group == .underWay, store.canReply(to: session, status: status) {
                first.append(RowAction("Reply…") { replying = true })
            }
            opens.append(RowAction("Open Session") { open(.session) })
            if store.canStop(session) {
                opens.append(RowAction("Stop Session") { Task { problem = await store.stop(session) } })
            }
        }
        opens += pullRequest + [RowAction("Open Details") { close(); openTask(task.id) }]
        if task.reviewEnded != nil {
            // With a worktree still here, the cleanup window removes it and archives the review;
            // Archive alone leaves the worktree to that window's archived tasks.
            if store.reviewCleanup(task) != .archive {
                first.append(RowAction("Clean Up Worktrees…") { close(); openWindow(id: "cleanup") })
            }
            if task.reviewEnded == Reviews.done { last.append(RowAction("Review Again") { store.reopenReview(task.id) }) }
            last.append(RowAction("Archive") { store.archive(task: task.id) })
        } else {
            if task.startRequest?.error != nil {
                first.append(RowAction("Try Again") { store.retryStartRequest(for: task.id) })
            } else if session == nil, task.startRequest == nil, Runners.anyAvailable {
                first.append(RowAction("Start Review…") { close(); store.openReview = entry.pullRequest.url })
            }
            last.append(RowAction("Mark as Finished") { store.finishReview(task.id) })
            last.append(RowAction("Show as a Card") { store.showReviewAsCard(task.id) })
        }
        return RowActions([first, opens, last])
    }

    private func open(_ targets: NoticeTarget...) {
        close()
        store.openNotice(NoticeClick(targets: targets, task: task?.id, session: session?.worktreeId, link: link, space: entry.space))
    }
}
