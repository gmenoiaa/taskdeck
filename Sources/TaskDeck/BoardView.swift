import SwiftUI
import AppKit

struct BoardView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var filter: UUID?
    /// The space last shown, so the board opens on it again.
    @AppStorage("boardSpace") private var savedSpace = ""
    @State private var editing: TaskItem?
    @State private var logging: TaskItem?
    @State private var details: TaskItem?
    /// The details open on the pull requests: set by a card's "+2 merged", cleared when they close.
    @State private var detailsTab = IssueDetailView.Tab.ticket
    @State private var showArchive = false
    @State private var showToday = false
    @State private var showPending = false
    @State private var showRunning = false
    @State private var showWaiting = false
    /// The popups of the pull requests' and the assigned tickets' toolbar buttons.
    @State private var showPullRequests = false
    @State private var showAssigned = false
    /// The window's tab: "overview" (the first page), "board" or "goals". Remembered between launches.
    @AppStorage("mainTab") private var tab = "overview"
    /// The goal open in the Goals tab, by id.
    @AppStorage("goalSelected") private var goalSelected = ""
    @State private var search = ""
    /// Not kept between launches: a board that opens with cards missing looks broken.
    @State private var filters: Set<BoardFilter> = []
    /// Only the cards of this goal. Not kept between launches, like the other filters.
    @State private var goalFilter: UUID?
    /// How lanes are ordered. Kept between launches and per Mac: it is a way of looking, not data.
    @AppStorage("boardSort") private var sortRaw = BoardSort.priority.rawValue
    private var sort: BoardSort { BoardSort(rawValue: sortRaw) ?? .priority }
    @FocusState private var searching: Bool
    /// The card the keyboard acts on. Nil until an arrow key or a click picks one.
    @State private var selected: UUID?
    @State private var deleting: TaskItem?
    @State private var startingSession: TaskItem?
    @State private var reviewingPullRequest = false
    /// The link the review sheet opens with, when it was pasted or dropped on the board.
    @State private var reviewLink: String?
    /// A ticket's link pasted on the board, with the new task it is for.
    @State private var pastedTicket: (task: UUID, link: String)?

    /// Every word typed has to appear somewhere in the task, in any order, ignoring case and accents.
    private func matches(_ task: TaskItem) -> Bool {
        // Ticked filters add up: a card shows when any of them fits, so "working" and "your turn"
        // together give every card with an agent that is doing or waiting for something.
        guard filters.isEmpty || filters.contains(where: { fits(task, $0) }) else { return false }
        // The goal narrows whatever else is ticked, rather than adding to it.
        if let goalFilter, task.goalId != goalFilter { return false }
        let words = search.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let text = [task.title, task.displayRef, task.ref, task.notesText, task.remoteStatus ?? "", task.remoteType ?? "",
                    task.due.map { "due " + Due.label($0) + (Due.daysLeft($0) < 0 ? " overdue" : "") } ?? "",
                    task.remoteAssignee ?? "", store.project(task.projectId)?.name ?? "",
                    store.goal(task.goalId)?.name ?? ""]
            .joined(separator: "\n")
        return words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

private func fits(_ task: TaskItem, _ filter: BoardFilter) -> Bool {
        func session(_ kind: SessionStatus.Kind) -> Bool {
            store.sessions(of: task).contains { store.status(of: $0)?.kind == kind }
        }
        switch filter {
        case .timer: return task.isRunning
        case .working: return session(.working)
        case .monitoring: return session(.monitoring)
        case .yourTurn: return session(.yourTurn)
        case .prOpen: return session(.prOpen) || task.pullRequestList.contains(where: \.isOpen)
        case .session: return !store.sessions(of: task).isEmpty
        // Finished work is not due any more, whatever its date says.
        case .due: return store.role(of: task.status) != .done && task.due.map { Due.daysLeft($0) <= 7 } == true
        }
    }

    /// How many cards on the board, in the current space, a filter would show.
    private func count(_ filter: BoardFilter) -> Int {
        store.columns.reduce(0) { $0 + store.tasks(in: $1.id, project: self.filter).filter { fits($0, filter) }.count }
    }

    /// The space whose standup the command opens: the one shown, or with "All spaces" the only
    /// space that has a standup.
    private var standupSpace: UUID? {
        if let filter { return store.project(filter)?.standup?.enabled == true ? filter : nil }
        let spaces = store.standupSpaces
        return spaces.count == 1 ? spaces[0].id : nil
    }

    /// Shows a task asked for from outside the window (a click on its reminder), and takes the request.
    private func showTask(_ id: UUID?) {
        guard let id else { return }
        let wanted = store.openTaskTab
        store.openTask = nil
        store.openTaskTab = nil
        guard let task = store.task(id) else { return }
        if let wanted { detailsTab = wanted }
        // Asked for from another window, this one may be behind it.
        openWindow(id: "main")
        tab = "board"
        if filter != nil, filter != task.projectId { filter = task.projectId }
        selected = id
        openCard(task)
    }

    private var filterMenu: some View {
        Menu {
            ForEach(BoardFilter.allCases) { item in
                let n = count(item)
                Toggle(n == 0 ? item.label : "\(item.label) (\(n))", isOn: Binding(
                    get: { filters.contains(item) },
                    set: { on in if on { filters.insert(item) } else { filters.remove(item) } }))
            }
            let goals = store.goals(in: filter).filter { $0.status != .done || $0.id == goalFilter }
            if !goals.isEmpty {
                Divider()
                Picker("Goal", selection: $goalFilter) {
                    Text("Any goal").tag(UUID?.none)
                    ForEach(goals) { goal in
                        Text(goal.displayName).tag(UUID?.some(goal.id))
                    }
                }
            }
            Divider()
            Button("Show All Cards") { filters = []; goalFilter = nil }.disabled(!filtering)
        } label: {
            Image(systemName: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .foregroundStyle(filtering ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(filterHelp)
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort lanes by", selection: $sortRaw) {
                ForEach(BoardSort.allCases) { item in
                    Text(item.label).tag(item.rawValue)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .foregroundStyle(sort == .priority ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.accent))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(sort == .priority ? "Sort lanes (now by priority)"
              : "Lanes sorted by \(sort.label.lowercased()). Dragging moves a card to a lane but keeps its priority.")
    }

    private var filtering: Bool { !filters.isEmpty || goalFilter != nil }

    private var filterHelp: String {
        var parts = BoardFilter.allCases.filter(filters.contains).map(\.label)
        if let goal = store.goal(goalFilter) { parts.append("goal “\(goal.displayName)”") }
        return parts.isEmpty ? "Filter the board" : "Showing only: " + parts.joined(separator: ", ")
    }

    /// From a card's goal chip: the goal in the Goals tab.
    private func openGoal(_ id: UUID) {
        goalSelected = id.uuidString
        tab = "goals"
    }

    /// From the Goals tab: the board showing only that goal's cards.
    private func showGoalOnBoard(_ id: UUID) {
        filters = []
        goalFilter = id
        tab = "board"
    }

    /// Goes to where a waiting thing is dealt with: the session in Orca, the Inbox's assigned
    /// tickets, or the card on the board (found by searching for it).
    private func open(_ item: AppStore.WaitingItem) {
        if item.kind == .assigned { openInbox(.assigned, space: filter); return }
        if let session = item.session, item.kind == .yourTurn {
            Task { await Runners.reveal(session) }
            return
        }
        if item.kind == .pullRequest, let link = item.link {
            Browser.open(link, space: store.project(item.task?.projectId))
            return
        }
        if item.kind == .reviewRequest, let link = item.link {
            store.openNoticeLink(link, space: nil)
            return
        }
        guard let task = item.task else { return }
        // The reminder stays on the list until it is cleared there or put off, and so does a comment.
        if item.kind == .reminder || item.kind == .ticketComment {
            if item.kind == .ticketComment { store.openTaskTab = .comments }
            showTask(task.id)
            return
        }
        showOnBoard(task.id)
    }

    /// Finds a task's card by searching for it, and takes the Inbox's request to.
    private func showOnBoard(_ id: UUID?) {
        guard let id else { return }
        store.showOnBoard = nil
        guard let task = store.task(id) else { return }
        tab = "board"
        if filter != nil, filter != task.projectId { filter = task.projectId }
        search = task.ref.isEmpty ? task.title : task.ref
    }

    private func openInbox(_ tab: InboxTab, space: UUID? = nil) {
        store.showInbox(tab, space: space)
        openWindow(id: "inbox")
    }

    // MARK: Keyboard

    /// The cards on screen, lane by lane, as filtered by space and search, archived ones last.
    private var lanes: [(column: BoardColumn, tasks: [TaskItem])] {
        store.columns.map { ($0, laneTasks($0.id) + archivedMatches(in: $0.id)) }
    }

    /// A lane's cards on the board, filtered and in the order picked.
    private func laneTasks(_ columnId: String) -> [TaskItem] {
        sort.apply(store.tasks(in: columnId, project: filter).filter(matches)) { store.project($0)?.name }
    }

    /// Archived tasks are off the board, but a search looks for them too: finding an old ticket
    /// should not mean knowing it was archived and opening the archive. They show only while
    /// something is typed, under the lane's own cards, most recently worked on first.
    private func archivedMatches(in columnId: String) -> [TaskItem] {
        guard !search.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        func lastActivity(_ task: TaskItem) -> Date { task.entries.map { $0.end ?? $0.start }.max() ?? task.createdAt }
        return store.tasks
            .filter { $0.archived && $0.status == columnId && (filter == nil || $0.projectId == filter) }
            .filter(matches)
            .sorted { lastActivity($0) > lastActivity($1) }
    }

    private func openCard(_ task: TaskItem) {
        details = task
    }

    /// Handles a key pressed in the main window while no text is being typed. True when used.
    private func key(_ event: NSEvent, inSearch: Bool) -> Bool {
        guard tab == "board" else { return false }
        let lanes = lanes
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let first = lanes.first { !$0.tasks.isEmpty }?.tasks.first
        if inSearch {
            // Down, Return or Tab leaves the field for the first card found.
            guard flags.isEmpty, [125, 36, 48].contains(event.keyCode), let first else { return false }
            event.window?.makeFirstResponder(nil)
            selected = first.id
            return true
        }
        // ⌘V with a link copied: a pull request's starts its review, a ticket's a new task. Any
        // other paste means nothing here.
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "v",
           let copied = NSPasteboard.general.string(forType: .string) {
            return paste(copied.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        var lane = 0, row = 0, current: TaskItem?
        for (l, entry) in lanes.enumerated() {
            if let r = entry.tasks.firstIndex(where: { $0.id == selected }) { lane = l; row = r; current = entry.tasks[r] }
        }
        let arrows: Set<UInt16> = [123, 124, 125, 126, 48]
        guard let task = current else {
            // Nothing picked yet: any arrow, or Tab, starts at the first card.
            guard flags.isEmpty || flags == .shift, arrows.contains(event.keyCode), let first else { return false }
            selected = first.id
            return true
        }
        let cards = lanes[lane].tasks
        // Tab goes lane by lane, to the top card, and round again at the end. macOS itself only
        // moves Tab between text fields, and the board has none.
        if event.keyCode == 48, flags.isEmpty || flags == .shift {
            let step = flags == .shift ? -1 : 1
            var l = lane
            repeat { l = (l + step + lanes.count) % lanes.count } while lanes[l].tasks.isEmpty && l != lane
            if let top = lanes[l].tasks.first { selected = top.id }
            return true
        }
        if flags == .command {
            // Reordering is for the board's own cards; an archived one is restored from its menu.
            guard !task.archived else { return false }
            // Moving up or down only means something in the priority order, which a sort hides.
            if sort != .priority, [125, 126].contains(event.keyCode) { NSSound.beep(); return true }
            switch event.keyCode {
            case 126: if row > 0 { store.place(task.id, before: cards[row - 1].id, in: task.status) }
            case 125: if row < cards.count - 1 {
                store.place(task.id, before: row + 2 < cards.count ? cards[row + 2].id : nil, in: task.status)
            }
            case 123: if lane > 0 { store.move(task.id, to: lanes[lane - 1].column.id) }
            case 124: if lane < lanes.count - 1 { store.move(task.id, to: lanes[lane + 1].column.id) }
            default: return false
            }
            return true
        }
        guard flags.isEmpty else { return false }
        switch event.keyCode {
        case 126: if row > 0 { selected = cards[row - 1].id }
        case 125: if row < cards.count - 1 { selected = cards[row + 1].id }
        case 123, 124:
            // The nearest lane that way with a card in it, at the same height when it has one.
            let step = event.keyCode == 123 ? -1 : 1
            var l = lane + step
            while l >= 0, l < lanes.count, lanes[l].tasks.isEmpty { l += step }
            if l >= 0, l < lanes.count { selected = lanes[l].tasks[min(row, lanes[l].tasks.count - 1)].id }
        case 36, 76: openCard(task)
        case 49: if !task.archived { store.toggleTimer(task.id) }
        case 53: selected = nil
        case 51, 117: deleting = task
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "e": editing = task
            case "o":
                guard let url = URL(string: task.url), !task.url.isEmpty else { return false }
                Browser.open(url, space: store.project(task.projectId))
            case "l":
                guard store.project(task.projectId)?.kind == .redmine else { return false }
                logging = task
            case "s":
                guard Runners.anyAvailable else { return false }
                startingSession = task
            case "c":
                guard !task.url.isEmpty else { return false }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(task.url, forType: .string)
            default: return false
            }
        }
        return true
    }

    private func focusSearch() {
        searching = true
        focusToolbarSearch(placeholder: "Search tasks")
    }

    private func paste(_ link: String) -> Bool {
        if Runners.anyAvailable, CodeReview.pullRequest(link) != nil {
            reviewPullRequest(link)
            return true
        }
        guard let space = ticketSpace(of: link) else { return false }
        // Already on the board: show the card instead of making a second one.
        let ref = LinkResolver.resolve(link, kind: space.kind, base: space.baseURL).ref
        if let known = store.tasks.first(where: { $0.projectId == space.id && !$0.archived && ($0.url == link || $0.ref == ref) }) {
            selected = known.id
            return true
        }
        var task = TaskItem(projectId: space.id, status: store.defaultColumnId)
        task.goalId = goalFilter
        pastedTicket = (task.id, link)
        editing = task
        return true
    }

    private func ticketSpace(of link: String) -> Project? {
        LinkResolver.space(of: link, among: store.projects, preferring: filter)
    }

    /// Opens the review sheet. Without a link the sheet looks at the clipboard itself.
    private func reviewPullRequest(_ link: String? = nil) {
        reviewLink = link
        reviewingPullRequest = true
    }

    private func showReview(_ link: String?) {
        guard let link else { return }
        store.openReview = nil
        // Asked for from the bell's list, which would stay in front of the sheet.
        showWaiting = false
        openWindow(id: "main")
        reviewPullRequest(link.isEmpty ? nil : link)
    }

    private func newTask() {
        newTask(goal: tab == "goals" ? UUID(uuidString: goalSelected).flatMap { store.goal($0)?.id } : nil)
    }

    private func newTask(goal: UUID?) {
        var task = TaskItem(projectId: filter ?? store.projects.first?.id, status: store.defaultColumnId)
        task.goalId = goal
        editing = task
    }

    /// Tracked time that is not on Redmine yet, in minutes worth showing.
    private var pendingSeconds: TimeInterval {
        let pending = store.pendingLogTasks.reduce(0) { $0 + $1.unloggedSeconds }
        return pending >= 60 ? pending : 0
    }

    /// Running timers: a red button of its own before the bell, there only while a timer runs,
    /// so a timer is seen even when its card is scrolled away, filtered out or on another tab.
    @ToolbarContentBuilder
    private var runningItem: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .primaryAction) {
                if !store.runningTasks.isEmpty {
                    Button { showRunning.toggle() } label: {
                        // Drawn by hand, like "New task": a tinted button style in the toolbar comes out oversized.
                        runningLabel
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .glassEffect(.regular.tint(Theme.accent).interactive(), in: .capsule)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(store.runningTasks.count == 1
                        ? "Timer running: \(store.runningTasks[0].title.isEmpty ? store.runningTasks[0].displayRef : store.runningTasks[0].title)"
                        : "Running timers")
                    .popover(isPresented: $showRunning, arrowEdge: .bottom) { runningList }
                }
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .primaryAction) {
                if !store.runningTasks.isEmpty {
                    Button { showRunning.toggle() } label: { runningLabel }
                        .help(store.runningTasks.count == 1
                        ? "Timer running: \(store.runningTasks[0].title.isEmpty ? store.runningTasks[0].displayRef : store.runningTasks[0].title)"
                        : "Running timers")
                        .buttonStyle(.borderedProminent).tint(Theme.accent)
                        .popover(isPresented: $showRunning, arrowEdge: .bottom) { runningList }
                }
            }
        }
    }

    /// One timer shows its clock; several show how many. The task's name is in the tooltip and the
    /// popover: in the button it took too much of the toolbar.
    private var runningLabel: some View {
        RunningTimerLabel().environment(store)
    }

    private var runningList: some View {
        RunningTimers { task in
            showRunning = false
            showTask(task.id)
        }
        .environment(store)
    }

    @ToolbarContentBuilder
    private var searchGap: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .navigation)
        }
    }

    /// A toolbar button's icon with how many things wait behind it; the icon alone when none do.
    private func counted(_ icon: String, _ count: Int) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
            if count > 0 { Text("\(count)").monospacedDigit() }
        }
    }

    /// What is worth a glance but not a place in the toolbar: today's time, the time to push, a
    /// sync that stopped, how the operator stands, whether this Mac is kept awake and the other Macs
    /// this one is syncing with. The running timer stays in the toolbar, where it is hard to miss.
    private var statusBar: some View {
        HStack(spacing: 14) {
            // With "All spaces", a click shows today's time per space.
            Button { if filter == nil { showToday.toggle() } } label: {
                HStack(spacing: 5) {
                    Image(systemName: "clock")
                    TodayTotal(project: filter)
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(filter == nil ? "Show today's time per space" : "Time tracked today in this space")
            .popover(isPresented: $showToday, arrowEdge: .top) {
                TodayBreakdown().environment(store)
            }
            if pendingSeconds > 0 {
                Button { showPending = true } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.circle")
                        Text("To push: \(Fmt.short(pendingSeconds))").monospacedDigit()
                    }
                    .foregroundStyle(Color.orange)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Time to push: tracked time that is not on Redmine yet (⌘L)")
                .accessibilityLabel("Time to push: \(Fmt.short(pendingSeconds))")
            }
            Spacer()
            SyncWarningView(compact: true)
            OperatorStatusView()
            KeepAwakeStatusView()
            ConnectedMacsView()
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .frame(height: 26)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    /// "New task": a red circle of its own, apart from the gray toolbar group.
    @ToolbarContentBuilder
    private var newTaskItem: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) {
                // A click makes a task; holding the button down shows the other ways to start work.
                Menu {
                    newTaskMenu
                } label: {
                    // Drawn by hand: a tinted button style in the toolbar comes out oversized and not round.
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .glassEffect(.regular.tint(Theme.accent).interactive(), in: .circle)
                        .contentShape(Circle())
                } primaryAction: {
                    newTask()
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .accessibilityLabel("New task")
                .help("New task (⌘N). Hold for more.")
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    newTaskMenu
                } label: {
                    Label("New task", systemImage: "plus")
                } primaryAction: {
                    newTask()
                }
                .help("New task (⌘N). Hold for more.")
                .buttonStyle(.borderedProminent).tint(Theme.accent)
            }
        }
    }

    @ViewBuilder
    private var newTaskMenu: some View {
        Button("New Task") { newTask() }
        Button("Review a Pull Request…") { reviewPullRequest() }
            .disabled(!Runners.anyAvailable)
    }

        var body: some View {
        @Bindable var store = store
        Group {
            if tab == "overview" {
                OverviewView(spaceId: filter, onDetails: { details = $0 }, onGoal: openGoal,
                             onLog: { logging = $0 }, onLogAll: { showPending = true },
                             onBoard: { tab = "board" })
            } else if tab == "goals" {
                GoalsView(spaceId: filter, selection: $goalSelected, onOpen: openCard, onNewTask: { newTask(goal: $0) },
                          onShowOnBoard: showGoalOnBoard)
            } else {
                GeometryReader { geo in
                    // Columns share the window width; with many columns they keep a readable width and scroll sideways.
                    let count = CGFloat(max(store.columns.count, 1))
                    let width = max(250, (geo.size.width - 24 - 12 * (count - 1)) / count)
                    ScrollViewReader { sideways in
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(store.columns) { column in
                                ColumnView(
                                    column: column,
                                    tasks: laneTasks(column.id),
                                    archived: archivedMatches(in: column.id),
                                    reorderable: sort == .priority,
                                    selected: selected,
                                    onSelect: { selected = $0.id },
                                    onEdit: { editing = $0 },
                                    onLog: { logging = $0 },
                                    onDetails: { details = $0 },
                                    onPullRequests: { detailsTab = .pullRequests; details = $0 },
                                    onShowArchive: { showArchive = true },
                                    onGoal: openGoal
                                )
                                .frame(width: width)
                                .id(column.id)
                            }
                        }
                        .padding(12)
                        .frame(height: geo.size.height)
                    }
                    // With many lanes the picked card's lane may be off to the side.
                    .onChange(of: selected) { _, new in
                        if let column = store.tasks.first(where: { $0.id == new })?.status {
                            withAnimation(.easeOut(duration: 0.15)) { sideways.scrollTo(column) }
                        }
                    }
                    }
                }
                .background(KeyCatcher(handler: key))
                .sheet(item: $startingSession) { task in
                    StartSessionView(taskId: task.id, detail: TicketCache.load(task.id)?.detail).environment(store)
                }
                .confirmationDialog("Delete “\(deleting.map { $0.title.isEmpty ? $0.displayRef : $0.title } ?? "")”?",
                                    isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                    Button("Delete task", role: .destructive) {
                        if let id = deleting?.id { store.delete(task: id) }
                        deleting = nil
                    }
                    Button("Cancel", role: .cancel) { deleting = nil }
                } message: {
                    Text("Its tracked time is deleted too. This cannot be undone.")
                }
            }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                StatusQuestionBanners()
                BackdateBanner()
            }
            .frame(maxWidth: 520).padding(.bottom, 16)
            .animation(.easeOut(duration: 0.2), value: store.backdateOffer)
            .animation(.easeOut(duration: 0.2), value: store.statusQuestions)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { statusBar }
        // The menu bar carries the shortcuts, so each shows next to its command there.
        .focusedSceneValue(\.board, BoardActions(
            newTask: newTask,
            reviewPullRequest: { reviewPullRequest() },
            logPending: pendingSeconds > 0 ? { showPending = true } : nil,
            showArchive: { showArchive = true },
            search: focusSearch,
            show: { tab = $0 },
            standup: standupSpace.map { id in { store.openStandup = id } },
            space: filter,
            showSpace: { filter = $0 }))
        .onAppear {
            // A space deleted since last time falls back to all spaces.
            if let id = UUID(uuidString: savedSpace), store.project(id) != nil { filter = id }
            // Asked for while the window was closed, by the menu bar or a notification.
            showReview(store.openReview)
            showTask(store.openTask)
            showOnBoard(store.showOnBoard)
        }
        .opensStandups()
        .onChange(of: store.openTask) { _, id in showTask(id) }
        .onChange(of: store.showOnBoard) { _, id in showOnBoard(id) }
        .onChange(of: filter) { _, new in savedSpace = new?.uuidString ?? "" }
        // The window keeps its name for Mission Control and the Window menu; the toolbar has no room for it.
        .modifier(NoToolbarTitle())
        // The results are cards, so typing a search from another tab moves to the board.
        .onChange(of: search) { _, new in
            if !new.trimmingCharacters(in: .whitespaces).isEmpty, tab != "board" { tab = "board" }
        }
        .onChange(of: filters) { _, new in
            if !new.isEmpty, tab == "overview" { tab = "board" }
        }
        // A goal deleted while the board shows only its cards would leave the board empty.
        .onChange(of: store.goals.map(\.id)) { _, ids in
            if let goalFilter, !ids.contains(goalFilter) { self.goalFilter = nil }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Picker("Space", selection: $filter) {
                    Text("All spaces").tag(UUID?.none)
                    ForEach(store.projects) { p in
                        Text(p.name).tag(UUID?.some(p.id))
                    }
                }
                .fixedSize()
            }
            // Keeps the search field a pill of its own: without it it shares the picker's glass.
            searchGap
            // A field of its own instead of the system search item: that one always sits last in the
            // toolbar and takes all the room left, and this one goes after the space picker at a fixed width.
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search tasks", text: $search)
                        .textFieldStyle(.plain)
                        .focused($searching)
                        .onExitCommand {
                            search = ""
                            searching = false
                        }
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .help("Clear the search")
                    }
                    sortMenu
                    filterMenu
                }
                .padding(.horizontal, 10)
                .frame(width: 232)
            }
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $tab) {
                    Text("Overview").tag("overview")
                    Text("Board").tag("board")
                    Text("Goals").tag("goals")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Overview (⌘1), board (⌘2) or goals (⌘3) of \(store.project(filter)?.name ?? "all spaces")")
            }
            // First on the right, so the buttons after it stay put when a timer starts or stops.
            runningItem
            ToolbarItemGroup(placement: .primaryAction) {
                let waiting = store.waitingItems.count + store.operatorState.notices.filter(\.open).count
                // Each number is the one its popup lists: pull requests of every space, as the
                // Inbox starts, and the tickets of the space shown here.
                let attention = store.pullRequestsNeedingAttention
                let assigned = store.assignedPending(in: filter).count
                Button { showWaiting.toggle() } label: {
                    counted(waiting == 0 ? "bell" : "bell.badge", waiting)
                }
                .help(waiting == 0 ? "Nothing is waiting for you" : "Waiting for you: \(waiting)")
                .popover(isPresented: $showWaiting, arrowEdge: .bottom) {
                    WaitingList(open: { item in
                        showWaiting = false
                        open(item)
                    }, showAll: {
                        showWaiting = false
                        openInbox(.notifications)
                    })
                    .environment(store)
                }
                Button { showPullRequests.toggle() } label: {
                    counted("arrow.triangle.pull", attention)
                }
                .accessibilityLabel(attention == 0 ? "Pull requests" : "Pull requests, \(attention) need your attention")
                .help(attention == 0 ? "Open pull requests" : "Open pull requests. Need your attention: \(attention)")
                .popover(isPresented: $showPullRequests, arrowEdge: .bottom) {
                    PullRequestsPopup(showAll: {
                        showPullRequests = false
                        openInbox(.pullRequests)
                    }, openTask: { id in
                        showPullRequests = false
                        showTask(id)
                    })
                    .environment(store)
                }
                // Refresh has no button: it is Tasks → Refresh (⌘R), and runs by itself every 15 minutes.
                Button { showAssigned.toggle() } label: {
                    counted("tray.and.arrow.down", assigned)
                }
                .accessibilityLabel(assigned == 0 ? "Assigned to me" : "Assigned to me, \(assigned) not on the board")
                .help(assigned == 0 ? "Tickets assigned to you" : "Tickets assigned to you, neither on the board nor ignored: \(assigned)")
                .popover(isPresented: $showAssigned, arrowEdge: .bottom) {
                    AssignedPopup(space: filter) {
                        showAssigned = false
                        openInbox(.assigned, space: filter)
                    }
                    .environment(store)
                }
            }
            newTaskItem
        }
        .onChange(of: store.singleTimer) { store.save() }
        .sheet(item: $editing) { task in
            TaskEditor(task: task, ticket: pastedTicket?.task == task.id ? pastedTicket?.link : nil).environment(store)
        }
        .sheet(item: $logging) { task in
            LogTimeView(taskId: task.id).environment(store)
        }
        .sheet(item: $details, onDismiss: { detailsTab = .ticket }) { task in
            IssueDetailView(taskId: task.id, tab: detailsTab).environment(store)
        }
        .sheet(isPresented: $showArchive) {
            ArchiveView().environment(store)
        }
        .sheet(isPresented: $showPending) {
            PendingTimeView().environment(store)
        }
        .sheet(isPresented: $reviewingPullRequest) {
            CodeReviewView(space: filter, link: reviewLink).environment(store)
        }
        .onChange(of: store.openReview) { _, link in showReview(link) }
    }
}

/// The Mac a session runs on, when it is not this one. Grey whatever the session's status: it
/// says where, not how it stands. Without a name (no room, or too long) the icon alone.
struct HostBadge: View {
    let name: String?

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "desktopcomputer").font(.system(size: 9, weight: .bold))
            if let name { Text(name).font(.caption.weight(.medium)) }
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 7).padding(.vertical, 2)
        .foregroundStyle(.secondary)
        .background(Color.secondary.opacity(0.15), in: Capsule())
    }
}

/// A task's pull requests as badges: one for each in `shown`, which tells how it stands
/// (`PullRequestPopover`), or opens it on GitHub where no task is given, and one
/// that only counts `rest` ("+2 merged"). A card lists every open one and counts the others, so a
/// merged pull request never hides one that still waits and the card stays short.
struct PullRequestBadges: View {
    let shown: [TaskPullRequest]
    var rest: [TaskPullRequest] = []
    let space: Project?
    /// The task they belong to. Nil in the menu bar's window, where a popover has no place: a
    /// click goes straight to GitHub there.
    var task: UUID?
    var compact = false
    var onRest: () -> Void = {}
    /// The one whose popover is open.
    @State private var showing: String?

    var body: some View {
        // The popover asks GitHub again, and an open one that turns out merged moves to `rest`:
        // its badge stays until the popover closes, or the answer would vanish as it arrives.
        let shown = shown + rest.filter { $0.id == showing }
        let rest = rest.filter { $0.id != showing }
        ForEach(shown, id: \.id) { pr in
            if let page = pr.url {
                Button {
                    if task == nil { Browser.open(page, space: space) } else { showing = pr.id }
                } label: {
                    PullRequestBadge(pr, compact: compact).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("\(pr.title ?? pr.label)\(pr.attention.map { " — \($0)" } ?? ""). Click to \(task == nil ? "open it" : "see how it stands").")
                .popover(isPresented: Binding(get: { showing == pr.id }, set: { if !$0, showing == pr.id { showing = nil } }),
                         arrowEdge: .bottom) {
                    if let task { PullRequestPopover(taskId: task, id: pr.id) }
                }
            }
        }
        if !rest.isEmpty {
            Button(action: onRest) {
                Text(TaskPullRequest.countLabel(rest))
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .foregroundStyle(.secondary)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("\(rest.count == 1 ? "1 more pull request" : "\(rest.count) more pull requests"): \(rest.map(\.label).joined(separator: ", ")). Click to see them all.")
        }
    }
}

/// A session's badges: its pull request, when it has one, and the session itself. Two badges so
/// both stay one click away: the pull request tells how it stands, the session opens in its runner.
struct SessionBadges: View {
    let session: AgentSession
    let status: SessionStatus?
    let space: Project?
    let count: Int
    /// The task's pull requests to show, where the badges stand for the whole task (a card):
    /// shown instead of the session's own, which may be an older one or none.
    var pullRequests: [TaskPullRequest] = []
    /// The task's other pull requests, which get one badge that counts them.
    var otherPullRequests: [TaskPullRequest] = []
    var onOtherPullRequests: () -> Void = {}
    /// The task `pullRequests` belong to; see `PullRequestBadges.task`.
    var task: UUID?
    var compact = false
    /// Hands the two badges to the parent one by one, so a `FlowLayout` can put the second on
    /// its own line. As one unit they were wider than a narrow card and pushed it out of its lane.
    var wraps = false
    @Environment(AppStore.self) private var store

    var body: some View {
        if wraps { badges } else { HStack(spacing: 4) { badges } }
    }

    @ViewBuilder
    private var badges: some View {
        if !pullRequests.isEmpty {
            PullRequestBadges(shown: pullRequests, rest: otherPullRequests, space: space, task: task, compact: compact,
                              onRest: onOtherPullRequests)
        } else if let status, let pr = status.prURL {
            Button { Browser.open(pr, space: space) } label: {
                PullRequestBadge(status: status, compact: compact).contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("\(status.isAboutPullRequest ? status.detail : "A pull request is open for this worktree.") Click to open it.")
        }
        if session.isRemote {
            // The worktree and the terminal are on the other Mac: a click opens it there over SSH,
            // or says why it cannot (`RemoteSession`).
            let mac = store.hostName(session.host)
            let opens = if case .ssh = store.remoteRoute(of: session) {
                "Click to open it here over SSH."
            } else {
                "Click to see why it cannot be opened from here."
            }
            let help = "Agent session “\(session.name)” in \(session.repoName) runs on \(mac). \(status?.isAboutPullRequest == true ? "" : status?.detail ?? "") \(opens)"
            Button { Task { await Runners.reveal(session) } } label: {
                SessionBadge(status: status, count: count, compact: compact, agentOnly: !pullRequests.isEmpty || status?.prURL != nil)
                    .fixedSize()
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(help)
            // A badge of its own: where the session runs is not part of how it stands, and in a
            // flow it can go on a line of its own on a narrow card.
            HostBadge(name: compact ? nil : store.badgeName(session.host))
                .help(help)
        } else {
            Button { Task { await Runners.reveal(session) } } label: {
                SessionBadge(status: status, count: count, compact: compact, agentOnly: !pullRequests.isEmpty || status?.prURL != nil)
                    .fixedSize()
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Agent session “\(session.name)” in \(session.repoName). \(status?.isAboutPullRequest == true ? "" : status?.detail ?? "") Click to open it in \(Runners.label(of: session)).")
        }
    }
}

/// The quick filters beside the search field.
enum BoardFilter: String, CaseIterable, Identifiable {
    case timer, working, monitoring, yourTurn, prOpen, session, due
    var id: String { rawValue }
    var label: String {
        switch self {
        case .timer: return "Timer running"
        case .working: return "Agent working"
        case .monitoring: return "Agent monitoring"
        case .yourTurn: return "Your turn"
        case .prOpen: return "Pull request open"
        case .session: return "Has an agent session"
        case .due: return "Due within a week or overdue"
        }
    }
}

/// How the cards in each lane are ordered. Only the view changes: the manual order (`order`) is
/// kept as it is, so going back to Priority finds every card where it was left.
enum BoardSort: String, CaseIterable, Identifiable {
    case priority, space, project, number
    var id: String { rawValue }

    var label: String {
        switch self {
        case .priority: return "Priority"
        case .space: return "Space"
        case .project: return "Project"
        case .number: return "Number"
        }
    }

    var help: String {
        switch self {
        case .priority: return "The order you set by dragging cards"
        case .space: return "By space, then priority"
        case .project: return "By the ticket's project or repository, then priority"
        case .number: return "By ticket number, lowest first"
        }
    }

    /// Cards in the same group keep their priority between them; cards without what is sorted on
    /// (no space, no ticket) go last.
    func apply(_ tasks: [TaskItem], spaceName: (UUID?) -> String?) -> [TaskItem] {
        func byText(_ key: (TaskItem) -> String?) -> [TaskItem] {
            let keys = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, key($0)) })
            return tasks.sorted { a, b in
                switch (keys[a.id] ?? nil, keys[b.id] ?? nil) {
                case let (x?, y?):
                    let c = x.localizedStandardCompare(y)
                    return c == .orderedSame ? a.order < b.order : c == .orderedAscending
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return a.order < b.order
                }
            }
        }
        switch self {
        case .priority:
            return tasks.sorted { $0.order < $1.order }
        case .space:
            return byText { spaceName($0.projectId) }
        case .project:
            // A Redmine ticket is a bare number: its space stands in for the project it is in.
            return byText { $0.ref.isEmpty ? nil : ($0.refProject ?? spaceName($0.projectId) ?? "") }
        case .number:
            return tasks.sorted { a, b in
                switch (a.refNumber, b.refNumber) {
                case let (x?, y?): return x == y ? a.order < b.order : x < y
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return a.order < b.order
                }
            }
        }
    }
}

/// Hides the window's name in the toolbar. Before macOS 15 it stays.
private struct NoToolbarTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.toolbar(removing: .title)
        } else {
            content
        }
    }
}

/// What the main window offers to the menu bar. Nil while another window is in front.
/// What the Dock badge counts, one line each. A click goes to where the thing is dealt with.
/// Finds the toolbar's search field in the window and gives it the keyboard. Focus state alone
/// does not do it: a toolbar item is hosted outside the view that owns the state, so setting
/// it from a menu command is not reliably carried over.
@MainActor
func focusToolbarSearch(placeholder: String) {
    guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
    func find(_ view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable, field.placeholderString == placeholder { return field }
        for child in view.subviews {
            if let found = find(child) { return found }
        }
        return nil
    }
    // The toolbar lives in the window's frame view, beside the content view rather than in it.
    let roots = [window.contentView?.superview].compactMap { $0 } + (window.toolbar?.items.compactMap(\.view) ?? [])
    for root in roots {
        if let field = find(root) {
            window.makeFirstResponder(field)
            // Like Find elsewhere: what is already typed is selected, ready to be replaced.
            field.currentEditor()?.selectAll(nil)
            return
        }
    }
}

/// Passes key presses in its window to a view. A window-level watch rather than SwiftUI focus:
/// a board or a list of rows is not a control, and focus does not settle on it reliably. Keys
/// typed into a text field are left alone, except in the one field named, which may hand over.
struct KeyCatcher: NSViewRepresentable {
    /// Placeholder of the text field whose keys are passed on too (with `inField` true).
    var field: String? = "Search tasks"
    /// True when the key was used and should go no further.
    let handler: (NSEvent, _ inField: Bool) -> Bool

    final class Coordinator {
        var handler: (NSEvent, Bool) -> Bool = { _, _ in false }
        weak var view: NSView?
        var monitor: Any?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        let fieldName = field
        coordinator.view = view
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Only the board's own window, and not while a sheet covers it.
            guard let window = coordinator.view?.window, event.window === window, window.attachedSheet == nil else { return event }
            var inSearch = false
            if let editor = window.firstResponder as? NSText {
                guard let field = editor.delegate as? NSTextField, fieldName != nil, field.placeholderString == fieldName else { return event }
                inSearch = true
            }
            return coordinator.handler(event, inSearch) ? nil : event
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // Refreshed on every pass, so the handler always sees the board as it is now.
        context.coordinator.handler = handler
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
}

struct BoardActions {
    var newTask: () -> Void
    var reviewPullRequest: () -> Void
    /// Nil when there is no time waiting to be logged.
    var logPending: (() -> Void)?
    var showArchive: () -> Void
    var search: () -> Void
    /// "overview", "board" or "goals".
    var show: (String) -> Void
    /// Opens the standup of the space shown; nil when it has none.
    var standup: (() -> Void)?
    /// The space shown, nil for all spaces.
    var space: UUID?
    var showSpace: (UUID?) -> Void
}

private struct BoardActionsKey: FocusedValueKey {
    typealias Value = BoardActions
}

extension FocusedValues {
    var board: BoardActions? {
        get { self[BoardActionsKey.self] }
        set { self[BoardActionsKey.self] = newValue }
    }
}

struct AppCommands: Commands {
    let store: AppStore
    @FocusedValue(\.board) private var board
    @Environment(\.openWindow) private var openWindow

    private func openInbox(_ tab: InboxTab) {
        store.showInbox(tab, space: board == nil ? store.inboxSpace : tab == .assigned ? board?.space : nil)
        openWindow(id: "inbox")
    }

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { Task { await store.checkForUpdate(userAsked: true) } }
        }
        // The app has one window, so "New" means a task.
        CommandGroup(replacing: .newItem) {
            Button("New Task") { board?.newTask() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(board == nil)
        }
        CommandMenu("Tasks") {
            // Each from the main window starts where its popup does; from the Inbox the space stays.
            Button("Show Notifications") { openInbox(.notifications) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Show Pull Requests") { openInbox(.pullRequests) }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Show Tickets Assigned to Me") { openInbox(.assigned) }
                .keyboardShortcut("i", modifiers: .command)
            Divider()
            Button("Review a Pull Request…") { board?.reviewPullRequest() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(board == nil || !Runners.anyAvailable)
            Button("Log Pending Time…") { board?.logPending?() }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(board?.logPending == nil)
            Button("Write Standup Update…") { board?.standup?() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(board?.standup == nil)
            Button("Refresh") { Task { await store.refreshEverything() } }
                .keyboardShortcut("r", modifiers: .command)
            Divider()
            Button("Stop All Timers") { store.stopAll() }
                .keyboardShortcut(".", modifiers: .command)
            Divider()
            Button("Show Archive") { board?.showArchive() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(board == nil)
            Button("Clean Up Worktrees…") { openWindow(id: "cleanup") }
                .disabled(!Runners.anyAvailable)
            Divider()
            Button("Start Operator") { Task { await store.startOperator() } }
                .disabled(!BoardAccess.enabled || store.operatorRunning || store.operatorStarting)
            Button("Open Operator") { Task { await store.openOperator() } }
                .disabled(store.operatorState.session == nil)
            Button("Operator Log") { openWindow(id: "operator") }
        }
        CommandGroup(before: .toolbar) {
            Button("Overview") { board?.show("overview") }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(board == nil)
            Button("Board") { board?.show("board") }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(board == nil)
            Button("Goals") { board?.show("goals") }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(board == nil)
            Divider()
            Button("Search Tasks") { board?.search() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(board == nil)
            Divider()
            // Toggles, so the space being shown carries a checkmark.
            Toggle("All Spaces", isOn: Binding(get: { board != nil && board?.space == nil },
                                               set: { _ in board?.showSpace(nil) }))
                .keyboardShortcut("0", modifiers: [.command, .option])
                .disabled(board == nil)
            ForEach(Array(store.projects.enumerated()), id: \.element.id) { index, space in
                let toggle = Toggle(space.name, isOn: Binding(get: { board?.space == space.id },
                                                              set: { _ in board?.showSpace(space.id) }))
                    .disabled(board == nil)
                // Only the first nine get a number key.
                if index < 9 {
                    toggle.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .option])
                } else {
                    toggle
                }
            }
            Divider()
        }
    }
}

/// Where a task stands in the agent queue: waiting its turn, waiting for the user to pick a
/// repository, or stopped by an error.
private struct QueueBadge: View {
    @Environment(AppStore.self) private var store
    let task: TaskItem
    /// The icon alone, for a tight row. Its words are in the tooltip.
    var compact = false
    @State private var picking = false

    /// The task is another Mac's to start: its repositories, retries and slots are there.
    private var elsewhere: String? {
        guard let host = task.runOn, host != Machine.id else { return nil }
        return store.hostName(host)
    }

    var body: some View {
        if task.queueNote == TaskItem.needsRepository, let elsewhere {
            chip("Pick repository on \(elsewhere)", icon: "questionmark.folder", color: .orange)
                .help("The ticket does not say which repository it is about. Pick one on \(elsewhere), or give the task to this Mac with Run on in its menu.")
        } else if task.queueNote == TaskItem.needsRepository {
            Button { picking = true } label: {
                chip("Pick repository", icon: "questionmark.folder", color: .orange)
            }
            .buttonStyle(.plain)
            .help("The ticket does not say which repository it is about. Click to choose one; the agent starts after that.")
            .popover(isPresented: $picking, arrowEdge: .bottom) {
                QueueRepositoryPicker(task: task) { picking = false }.environment(store)
            }
        } else if let note = task.queueNote {
            Button { store.retryQueued(task.id) } label: {
                chip("Not started", icon: "exclamationmark.triangle", color: .red)
            }
            .buttonStyle(.plain)
            .help("\(note) Click to try again.")
        } else if (task.sessions ?? []).contains(where: { $0.queued == true }) {
            // Started; the session badge next to this one says how it is going.
            EmptyView()
        } else if let elsewhere {
            chip("Queued on \(elsewhere)", icon: "hourglass", color: .secondary)
                .help("\(elsewhere) starts it when it has a free slot and TaskDeck is open there. Change it with Run on in the task's menu.")
        } else {
            chip("Queued", icon: "hourglass", color: .secondary)
                .help("Waiting for a free slot. Up to \(store.agentQueueLimit) queued sessions work at once.")
        }
    }

    @ViewBuilder
    private func chip(_ text: String, icon: String, color: Color) -> some View {
        if compact {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(color)
                .frame(width: 20, height: 20)
                .background(color.opacity(0.15), in: Circle())
                .contentShape(Circle())
        } else {
            words(text, icon: icon, color: color)
        }
    }

    private func words(_ text: String, icon: String, color: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 9, weight: .bold))
            Text(text).font(.caption.weight(.medium))
        }
        // No fixedSize: a Mac's name can make the chip wider than the card, and the flow layout
        // then gives it the line's width to cut the text short in.
        .lineLimit(1)
        .padding(.horizontal, 7).padding(.vertical, 2)
        .foregroundStyle(color)
        .background(color.opacity(0.15), in: Capsule())
        .contentShape(Capsule())
    }
}

/// Asks which repository a queued task belongs in: the space's own first, then the rest.
private struct QueueRepositoryPicker: View {
    @Environment(AppStore.self) private var store
    let task: TaskItem
    let done: () -> Void
    @State private var repos: [SessionRepo] = []
    @State private var failure: String?
    @State private var loaded = false

    var body: some View {
        let project = store.project(task.projectId)
        let own = store.spaceRepos(project, among: repos)
        let others = repos.filter { !(project?.owns($0) ?? false) }
        VStack(alignment: .leading, spacing: 8) {
            Text("Repository for \(task.displayRef.isEmpty ? "this task" : task.displayRef)").font(.headline)
            if let failure {
                Text(failure).font(.callout).foregroundStyle(.red)
            } else if !loaded {
                ProgressView().controlSize(.small)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        if !own.isEmpty {
                            Text(project?.name ?? "This space").font(.caption).foregroundStyle(.secondary)
                            ForEach(own) { row($0) }
                        }
                        if !others.isEmpty {
                            Text(own.isEmpty ? "Repositories" : "Other repositories")
                                .font(.caption).foregroundStyle(.secondary).padding(.top, own.isEmpty ? 0 : 6)
                            ForEach(others) { row($0) }
                        }
                    }
                }
                // A scroll view has no height of its own in a popover and collapsed to one line,
                // hiding every row; give it the height of its rows, up to a limit.
                .frame(height: min(280, CGFloat(repos.count) * 24 + 44))
            }
        }
        .padding(14)
        .frame(width: 300)
        .task {
            // The runner the queue will start the session in, so the id means something to it.
            do { repos = try await store.runner(for: store.project(task.projectId)).repos() } catch { failure = error.localizedDescription }
            loaded = true
        }
    }

    private func row(_ repo: SessionRepo) -> some View {
        Button {
            store.setQueueRepository(repo.id, for: task.id)
            done()
        } label: {
            Text(repo.name).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 3)
    }
}

struct ColumnView: View {
    @Environment(AppStore.self) private var store
    let column: BoardColumn
    let tasks: [TaskItem]
    /// Archived tasks that match the search, shown under the lane's cards.
    var archived: [TaskItem] = []
    /// False while the board is sorted by something other than priority: a card dropped among
    /// others then only changes lane, since where it lands says nothing about its priority.
    var reorderable = true
    var selected: UUID? = nil
    var onSelect: (TaskItem) -> Void = { _ in }
    let onEdit: (TaskItem) -> Void
    let onLog: (TaskItem) -> Void
    let onDetails: (TaskItem) -> Void
    var onPullRequests: (TaskItem) -> Void = { _ in }
    let onShowArchive: () -> Void
    var onGoal: (UUID) -> Void = { _ in }
    @State private var targeted = false
    /// The card a dragged task would be placed above, while one is held over it.
    @State private var dropAbove: UUID?
    @State private var dropAtEnd = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(column.displayName).font(.headline).lineLimit(1)
                Text("\(tasks.count)")
                    .font(.caption).monospacedDigit()
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                Spacer()
                if column.role == .done && !tasks.isEmpty {
                    Button("Archive") { store.archive(column: column.id) }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .help("Removes done tasks from the board (time history is kept)")
                }
                if column.role == .done && store.archivedCount > 0 {
                    Button(action: onShowArchive) {
                        Label("\(store.archivedCount)", systemImage: "archivebox")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help("Show archived tasks")
                }
            }
            .padding(.horizontal, 4)

            ScrollViewReader { lane in
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(tasks) { task in
                        TaskCard(task: task, selected: selected == task.id, onSelect: { onSelect(task) },
                                 onEdit: { onEdit(task) }, onLog: { onLog(task) }, onDetails: { onDetails(task) },
                                 onPullRequests: { onPullRequests(task) }, onGoal: onGoal)
                            // A line in the gap above the card shows where the dragged one lands.
                            .overlay(alignment: .top) {
                                if dropAbove == task.id {
                                    Capsule().fill(Theme.accent).frame(height: 3).offset(y: -5.5)
                                }
                            }
                            .dropDestination(for: String.self) { items, _ in
                                guard let raw = items.first else { return false }
                                if store.takeDrop(raw) { return true }
                                guard let id = UUID(uuidString: raw) else { return false }
                                if reorderable { store.place(id, before: task.id, in: column.id) } else { store.move(id, to: column.id) }
                                return true
                            } isTargeted: { over in
                                if over, reorderable { dropAbove = task.id } else if dropAbove == task.id { dropAbove = nil }
                                // The lane lights up instead, as for a drop anywhere else in it.
                                if !reorderable { targeted = over }
                            }
                    }
                    // Room under the last card to drop a task at the end of the lane.
                    Color.clear
                        .frame(height: 44)
                        .contentShape(Rectangle())
                        .overlay(alignment: .top) {
                            if dropAtEnd { Capsule().fill(Theme.accent).frame(height: 3).offset(y: -5.5) }
                        }
                        .dropDestination(for: String.self) { items, _ in
                            guard let raw = items.first else { return false }
                                if store.takeDrop(raw) { return true }
                                guard let id = UUID(uuidString: raw) else { return false }
                            if reorderable { store.place(id, before: nil, in: column.id) } else { store.move(id, to: column.id) }
                            return true
                        } isTargeted: { over in
                            dropAtEnd = over && reorderable
                            if !reorderable { targeted = over }
                        }
                    // No drop targets here: a card dropped among archived ones would land on the board anyway.
                    if !archived.isEmpty {
                        Label("Archived (\(archived.count))", systemImage: "archivebox")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                            .help("Archived tasks that match the search")
                        ForEach(archived) { task in
                            TaskCard(task: task, selected: selected == task.id, onSelect: { onSelect(task) },
                                     onEdit: { onEdit(task) }, onLog: { onLog(task) }, onDetails: { onDetails(task) },
                                     onPullRequests: { onPullRequests(task) }, onGoal: onGoal)
                        }
                    }
                }
                .padding(.bottom, 8)
                .animation(.easeOut(duration: 0.15), value: tasks.map(\.id) + archived.map(\.id))
            }
            // Keeps the card picked with the keyboard in view in a long lane.
            .onChange(of: selected) { _, new in
                if let new, (tasks + archived).contains(where: { $0.id == new }) {
                    withAnimation(.easeOut(duration: 0.15)) { lane.scrollTo(new) }
                }
            }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: Radius.column, style: .continuous)
                .fill(Color.primary.opacity(targeted ? 0.10 : 0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.column, style: .continuous)
                .strokeBorder(Theme.accent.opacity(targeted ? 0.8 : 0), lineWidth: 2)
        )
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first else { return false }
                                if store.takeDrop(raw) { return true }
                                guard let id = UUID(uuidString: raw) else { return false }
            store.move(id, to: column.id)
            return true
        } isTargeted: { targeted = $0 }
    }
}

struct TaskCard: View {
    @Environment(AppStore.self) private var store
    let task: TaskItem
    var selected = false
    var onSelect: () -> Void = {}
    let onEdit: () -> Void
    let onLog: () -> Void
    let onDetails: () -> Void
    /// Opens the details on the pull requests, for the ones the card only counts.
    var onPullRequests: () -> Void = {}
    /// Opens the task's goal in the Goals tab.
    var onGoal: (UUID) -> Void = { _ in }
    @State private var hovering = false
    @State private var confirmDelete = false
    @State private var startingSession = false
    @State private var creatingTicket = false
    @State private var pickingDue = false
    @State private var pickingReminder = false
    @State private var removingWorktrees: [TaskWorktree] = []

    /// The card's pills, each in words: time not logged, due date, missing estimate, goal, agent
    /// queue and session. Laid out by `footer`.
    @ViewBuilder
    private func pills(project: Project?) -> some View {
        if project?.kind == .redmine, Int(task.ref) != nil, task.unloggedSeconds >= 60 {
            // An "upload" arrow and the time not yet logged.
            Button(action: onLog) {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 9, weight: .bold))
                    Text(Fmt.short(task.unloggedSeconds))
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                }
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 7).padding(.vertical, 2)
                .foregroundStyle(Color.orange)
                .background(Color.orange.opacity(0.15), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("\(Fmt.short(task.unloggedSeconds)) not logged yet — click to log it to Redmine")
        }
        if let due = task.due, store.role(of: task.status) != .done {
            Button { pickingDue = true } label: { DueChip(date: due) }
                .buttonStyle(.plain)
                .help(Due.help(task) + " — click to change")
        }
        if let reminder = Reminders.shown(task) {
            Button { pickingReminder = true } label: { ReminderChip(reminder: reminder) }
                .buttonStyle(.plain)
                .help(Reminders.help(task) + " — click to change")
        }
        if let goal = store.goal(task.goalId) {
            Button { onGoal(goal.id) } label: { GoalChip(goal: goal) }
                .buttonStyle(.plain)
                .help("Goal: \(goal.displayName) — click to open it")
        }
        if store.role(of: task.status) == .agents {
            QueueBadge(task: task)
        }
        if let suggestion = store.operatorState.suggestion(for: task.id), !task.archived {
            SuggestionBadge(suggestion: suggestion)
        }
        if !task.archived {
            ReadinessBadge(task: task)
            ProductionBadge(task: task)
            if let mark = store.mergeableMark(task) {
                MergeableBadge(mark: mark, link: task.pullRequestList.first { $0.id == mark.pullRequest }?.url)
            }
        }
        if task.startRequest != nil {
            StartRequestBadge(task: task)
        }
        let pullRequests = task.cardPullRequests
        if let session = store.headlineSession(of: task) {
            SessionBadges(session: session, status: store.status(of: session), space: project,
                          count: store.sessions(of: task).count, pullRequests: pullRequests.shown,
                          otherPullRequests: pullRequests.rest, onOtherPullRequests: onPullRequests,
                          task: task.id, wraps: true)
        } else {
            // Pull requests added by their link, or whose sessions were all taken off the list.
            PullRequestBadges(shown: pullRequests.shown, rest: pullRequests.rest, space: project, task: task.id,
                              onRest: onPullRequests)
        }
    }

    /// Pills only: what needs doing on the left, the timer on the right. The pills always show in
    /// words and go onto more lines when the lane is narrow; icons alone did not say enough.
    private func footer(project: Project?, running: Bool) -> some View {
        // The timer is the flow's last view, pinned to the corner: the pills take the card's whole
        // width and only their last line makes room for it.
        FlowLayout(spacing: 6, lineSpacing: 5, pinsLast: !task.archived) {
            pills(project: project)
            // An archived task has no card on the board to stop a timer from, so none starts here.
            if !task.archived {
                Button {
                    store.toggleTimer(task.id)
                } label: {
                    if running {
                        // The clock sits in the button that stops it. It counts this sitting only; the
                        // task's whole time is in the top row.
                        HStack(spacing: 4) {
                            StretchClock(task: task)
                                .font(.caption.weight(.semibold)).monospacedDigit()
                            Image(systemName: "pause.fill").font(.system(size: 9, weight: .bold))
                        }
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .foregroundStyle(.white)
                        .background(Theme.accent, in: Capsule())
                        .contentShape(Capsule())
                    } else {
                        HStack(spacing: 3) {
                            Image(systemName: "play.fill").font(.system(size: 9, weight: .bold))
                            Text("Start").font(.caption.weight(.medium))
                        }
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .foregroundStyle(Theme.accent)
                        .background(Theme.accent.opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                    }
                }
                .buttonStyle(.plain)
                .help(!running ? "Start timer"
                      : store.timerHost(of: task).map { "Started on \(store.hostName($0)). Click to pause it there too: the other Mac stops it when they next sync." }
                      ?? "This sitting, since the timer was started. Click to pause.")
                // The running clock always shows, so it can always be stopped.
                .opacity(hovering || running ? 1 : 0)
            }
        }
    }

    /// Up to two letters for a person: "luiz.v" is LV, "Geiser Menoia" is GM.
    private func initials(_ name: String) -> String {
        let words = name.split { " ._-@".contains($0) }.prefix(2)
        return words.compactMap(\.first).map { String($0).uppercased() }.joined()
    }

    private func header(project: Project?, running: Bool, type showType: Bool, total showTotal: Bool) -> some View {
        HStack(spacing: 6) {
            // The project is shown by the colour strip on the card's left edge.
            if !task.displayRef.isEmpty {
                if let url = URL(string: task.url), !task.url.isEmpty {
                    TicketLink(text: task.displayRef, url: url, space: project)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .fixedSize()
                        .help(task.url)
                } else {
                    Text(task.displayRef).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            } else {
                // A task without a ticket has nothing to put here, which left the row looking
                // broken. Saying so fills the place the reference would, in the same colour.
                Text("No ticket")
                    .font(.caption.weight(.medium)).foregroundStyle(Theme.accent)
                    .lineLimit(1)
                    .fixedSize()
            }
            if showType, let type = task.remoteType, !type.isEmpty {
                // Plain text, not a second pill: two pills side by side read as two statuses.
                Text(type)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .help("Type in \(project?.kind.label ?? "the tracker")")
            }
            Spacer(minLength: 0)
            // The task's whole time lives here, apart from the pills below. While a timer runs it
            // shows only with earlier time: otherwise the clock below already is the total.
            if showTotal { TaskTotal(task: task, running: running) }
            if let status = task.remoteStatus, !status.isEmpty {
                // The one thing in this row that may be cut short; the rest keeps its width.
                Text(status.prefix(1).uppercased() + status.dropFirst())
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .foregroundStyle(.secondary)
                    .layoutPriority(-1)
                    .help("\(status) in \(project?.kind.label ?? "the tracker")")
            }
            // Initials, not the name: a name never fitted beside the rest and was cut to a letter
            // or two anyway. The full name is in the tooltip and in the ticket details.
            if let assignee = task.remoteAssignee, !assignee.isEmpty {
                Text(initials(assignee))
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .background(.quaternary, in: Circle())
                    .help("Assigned to \(assignee) in \(project?.kind.label ?? "the tracker")")
            }
        }
    }

    var body: some View {
        let project = store.project(task.projectId)
        let running = task.isRunning
        VStack(alignment: .leading, spacing: 6) {
            // The whole row when it fits; in a narrow column the type goes first, then the total.
            // A row wider than the card is not cut off but pushes the card out of its column.
            ViewThatFits(in: .horizontal) {
                header(project: project, running: running, type: true, total: true)
                header(project: project, running: running, type: false, total: true)
                header(project: project, running: running, type: false, total: false)
            }

            Text(task.title.isEmpty ? "(untitled)" : task.title)
                .font(.body)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)

            // The newest note, with how many more there are.
            if let latest = task.noteList.last {
                let more = task.noteList.count - 1
                Label {
                    Text((more > 0 ? "+\(more)  " : "") + latest.text.replacingOccurrences(of: "\n", with: " "))
                        .lineLimit(2)
                } icon: {
                    Image(systemName: "note.text")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(task.notesText)
            }

            footer(project: project, running: running)
        }
        .padding(10)
        // No edit button on the card: it covered the assignee. Edit is in the right-click menu (and E).
        // Running timer: a faint red wash over the card.
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
            .fill(Theme.accent.opacity(running ? 0.13 : 0)))
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(selected ? Theme.accent : Color.primary.opacity(0.08), lineWidth: selected ? 2 : 1)
        )
        // A strip in the project's colour down the left edge, cut to the card's rounded corners.
        .overlay(alignment: .leading) {
            if let project {
                Rectangle().fill(project.color).frame(width: 4)
                    .frame(maxHeight: .infinity)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                    .allowsHitTesting(false)
            }
        }
        // Faded: found by a search, but not on the board.
        .opacity(task.archived ? 0.6 : 1)
        .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onTapGesture(count: 2) { onDetails() }
        // After the double-click, so that one is recognised first. A click picks the card for the keyboard.
        .onTapGesture { onSelect() }
        .help(TicketFetcher.canFetch(project: project, task: task) ? "Double-click to see ticket details" : "Double-click to see the task's details")
        .draggable(task.id.uuidString)
        .contextMenu {
            let link = task.url.isEmpty ? nil : URL(string: task.url)
            if task.archived {
                Button("Restore to Board") { store.unarchive(task.id) }
            } else {
                Button(running ? "Pause timer" : "Start timer") { store.toggleTimer(task.id) }
            }
            // Only with something to log: otherwise the sheet opens empty.
            if project?.kind == .redmine, task.unloggedSeconds >= 60 {
                Button("Log time to Redmine…", action: onLog)
            }
            Divider()
            Button(TicketFetcher.canFetch(project: project, task: task) ? "View ticket details…" : "View details…", action: onDetails)
            if task.ref.isEmpty, let project, project.kind != .other {
                Button("Create in \(project.kind.label)…") { creatingTicket = true }
            }
            if let link {
                Button("Open ticket in browser") { Browser.open(link, space: project) }
                Button("Copy link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(link.absoluteString, forType: .string)
                }
            }
            Divider()
            Button("Start agent session…") { startingSession = true }
            if task.status == store.queueColumn?.id, store.knownHosts.count > 1 {
                Menu("Run on") {
                    ForEach(store.knownHosts, id: \.id) { host in
                        // A toggle, so the menu shows a checkmark on the current Mac.
                        Toggle(host.name, isOn: Binding(get: { (task.runOn ?? Machine.id) == host.id },
                                                        set: { if $0 { store.setRunOn(host.id, for: task.id) } }))
                    }
                }
            }
            if let session = store.headlineSession(of: task), Runners.of(session)?.capabilities.contains(.reveal) == true {
                Button("Open session in \(Runners.label(of: session))") { Task { await Runners.reveal(session) } }
            }
            if let pr = store.headlinePullRequest(of: task)?.url
                ?? store.sessions(of: task).compactMap({ store.status(of: $0)?.prURL }).last {
                Button("Open pull request in browser") { Browser.open(pr, space: project) }
            }
            let removable = store.removableSessions(of: task)
            if !removable.isEmpty {
                let runners = Set(removable.map(Runners.label(of:)))
                let place = runners.count == 1 ? " in \(runners.first ?? "")" : ""
                Button(removable.count == 1 ? "Remove Worktree\(place)…" : "Remove \(removable.count) Worktrees\(place)…") {
                    removingWorktrees = removable.map { TaskWorktree(taskId: task.id, session: $0) }
                }
            }
            Divider()
            Menu("Move to") {
                Button("Top of this lane") { store.moveToTop(task.id) }
                Button("Bottom of this lane") { store.place(task.id, before: nil, in: task.status) }
                Divider()
                ForEach(store.columns.filter { $0.id != task.status }) { c in
                    Button(c.displayName) { store.move(task.id, to: c.id) }
                }
            }
            Divider()
            Menu("Due date") { DueMenuItems(task: task) { pickingDue = true } }
            Menu("Remind me") { ReminderMenuItems(task: task) { pickingReminder = true } }
            if !store.goals.isEmpty {
                Menu("Goal") {
                    // Finished goals are left out, except the one the task is already in.
                    ForEach(store.goals.filter { $0.status != .done || $0.id == task.goalId }) { goal in
                        Toggle(goal.displayName, isOn: Binding(
                            get: { task.goalId == goal.id },
                            set: { on in store.setGoal(task.id, on ? goal.id : nil) }))
                    }
                    if let goal = task.goalId {
                        Divider()
                        Button("Open Goal") { onGoal(goal) }
                        Button("Remove from Goal") { store.setGoal(task.id, nil) }
                    }
                }
            }
            Button("Edit…", action: onEdit)
            if !task.archived {
                Button("Archive") { store.archive(task: task.id) }
            }
            Button("Delete…", role: .destructive) { confirmDelete = true }
        }
        .removingWorktrees($removingWorktrees)
        .sheet(isPresented: $creatingTicket) {
            CreateTicketView(taskId: task.id).environment(store)
        }
        .popover(isPresented: $pickingDue, arrowEdge: .trailing) {
            DuePicker(taskId: task.id).environment(store)
        }
        .popover(isPresented: $pickingReminder, arrowEdge: .trailing) {
            ReminderPicker(taskId: task.id).environment(store)
        }
        .sheet(isPresented: $startingSession) {
            // The ticket as last loaded in the details, when there is a copy: the prompt is
            // better with the description than with the title alone.
            StartSessionView(taskId: task.id, detail: TicketCache.load(task.id)?.detail).environment(store)
        }
        .confirmationDialog("Delete “\(task.title.isEmpty ? task.displayRef : task.title)”?", isPresented: $confirmDelete) {
            Button("Delete task", role: .destructive) {
                store.delete(task: task.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its tracked time is deleted too. This cannot be undone.")
        }
    }
}

/// Popover of the toolbar's "Today" total: time tracked today, per space.
/// The running timers, in the popover of the toolbar's timer button: each can be stopped or opened.
// The board's texts that follow `store.now`, which changes every second, each in a view of its own. Read in
// `BoardView` or `TaskCard` it redrew every card each second, and a card that is redrawn builds
// its right-click menu again, which closes the submenu that was open.

/// The toolbar button's text: one timer shows its clock, several show how many.
private struct RunningTimerLabel: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let running = store.runningTasks
        let text = running.count == 1
            ? Fmt.clock(running[0].currentStretch(now: store.now))
            : "\(running.count) timers"
        HStack(spacing: 6) {
            Image(systemName: "stopwatch.fill").font(.system(size: 13, weight: .semibold))
            Text(text).monospacedDigit().fontWeight(.semibold)
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(running.count == 1
            ? "Timer running on \(running[0].title): \(text)"
            : "\(running.count) timers running")
    }
}

/// Today's tracked time in the status bar, for one space or all of them.
private struct TodayTotal: View {
    @Environment(AppStore.self) private var store
    let project: UUID?

    var body: some View {
        Text("Today: \(Fmt.short(store.trackedToday(now: store.now, project: project)))").monospacedDigit()
    }
}

/// A running timer's clock for this sitting.
private struct StretchClock: View {
    @Environment(AppStore.self) private var store
    let task: TaskItem

    var body: some View {
        Text(Fmt.clock(task.currentStretch(now: store.now)))
    }
}

/// A task's whole time in the card's top row. While a timer runs it shows only with earlier
/// time: otherwise the card's clock already is the total.
private struct TaskTotal: View {
    @Environment(AppStore.self) private var store
    let task: TaskItem
    let running: Bool

    var body: some View {
        // A stopped task's total does not move, so it does not follow the clock.
        let now = running ? store.now : Date()
        if task.total(now: now) - (running ? task.currentStretch(now: now) : 0) >= 60 {
            Text(Fmt.short(task.total(now: now)))
                .font(.caption).monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .help("All time tracked on this task, this sitting included")
        }
    }
}

struct RunningTimers: View {
    @Environment(AppStore.self) private var store
    let onOpen: (TaskItem) -> Void

    var body: some View {
        let running = store.runningTasks
        VStack(alignment: .leading, spacing: 8) {
            Text("Running timers").font(.headline)
            if running.isEmpty {
                Text("No timer is running.").foregroundStyle(.secondary)
            }
            ForEach(running) { task in
                let project = store.project(task.projectId)
                HStack(spacing: 8) {
                    Button { onOpen(task) } label: {
                        HStack(spacing: 8) {
                            Circle().fill(project?.color ?? .gray).frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(task.title.isEmpty ? "(untitled)" : task.title).lineLimit(1)
                                Text([project?.name, task.displayRef.isEmpty ? nil : task.displayRef]
                                        .compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 12)
                            Text(Fmt.clock(task.currentStretch(now: store.now)))
                                .monospacedDigit().foregroundStyle(Theme.accent)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open the task")
                    Button { store.toggleTimer(task.id) } label: {
                        Image(systemName: "stop.circle.fill").font(.title3).foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                    .help("Stop the timer")
                }
            }
            if running.count > 1 {
                Divider()
                Button("Stop All Timers") { store.stopAll() }.tint(nil)
            }
        }
        .padding(14)
        .frame(width: 320)
    }
}

struct TodayBreakdown: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let now = store.now
        let total = store.trackedToday(now: now)
        let rows = store.projects
            .map { (project: $0, seconds: store.trackedToday(now: now, project: $0.id)) }
            .filter { $0.seconds >= 1 }
            .sorted { $0.seconds > $1.seconds }
        let other = total - rows.reduce(0) { $0 + $1.seconds }
        VStack(alignment: .leading, spacing: 8) {
            Text("Today by space").font(.headline)
            if total < 1 {
                Text("No time tracked today.").foregroundStyle(.secondary)
            }
            ForEach(rows, id: \.project.id) { row in
                line(row.project.name, row.seconds, color: row.project.color)
            }
            if other >= 1 { line("No space", other, color: .gray) }
            if total >= 1 {
                Divider()
                HStack {
                    Text("Total").fontWeight(.semibold)
                    Spacer(minLength: 24)
                    Text(Fmt.short(total)).monospacedDigit().fontWeight(.semibold)
                }
            }
        }
        .padding(14)
        .frame(minWidth: 220)
    }

    private func line(_ name: String, _ seconds: TimeInterval, color: Color) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(name)
            Spacer(minLength: 24)
            Text(Fmt.short(seconds)).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

/// A card's goal: a small flag and the goal's name, or the flag alone where the row is tight.
struct GoalChip: View {
    let goal: Goal
    var compact = false

    var body: some View {
        if compact {
            Image(systemName: "flag.fill")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .background(.quaternary, in: Circle())
                .contentShape(Circle())
        } else {
            HStack(spacing: 3) {
                Image(systemName: "flag.fill").font(.system(size: 9, weight: .bold))
                Text(goal.displayName).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.tail)
            }
            .padding(.horizontal, 7).padding(.vertical, 2)
            .foregroundStyle(.secondary)
            .background(.quaternary, in: Capsule())
            .contentShape(Capsule())
        }
    }
}
