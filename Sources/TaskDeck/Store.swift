import Foundation
import AppKit
import Observation

@MainActor
@Observable
final class AppStore {
    var projects: [Project] = []
    /// The repositories spaces point to (`Repositories.swift`), synced as records of their own.
    var repositories: [Repository] = []
    /// Settings Claude drafted for a repository and the user has not answered yet, by `Repository.id`
    /// (`RepositorySetup.swift`). Not saved: a draft is cheap to ask for again.
    var repositoryDrafts: [String: RepositoryDraft] = [:]
    var repositoryDraftsRunning: Set<String> = []
    var repositoryDraftProblems: [String: String] = [:]
    /// This Mac's side of them: checkout paths and chosen clones (`repositories.json`).
    var localRepositories: [String: LocalRepository] = LocalRepositories.load()
    var tasks: [TaskItem] = []
    var goals: [Goal] = []
    var columns: [BoardColumn] = BoardColumn.defaults
    var singleTimer = false
    /// Claude model used by AI features, and instructions added to every AI request.
    var claudeModel = Claude.defaultModel
    var aiInstructions = ""
    /// Propose the time-entry comment when a log screen opens, instead of only on "Generate".
    var autoLogComment = false
    /// The agent queue: how many of its sessions may work at once, whether they run without stopping
    /// for permission, and whether Claude is asked which repository a ticket is about.
    var agentQueueLimit = 2
    /// The first message of a code review session, for spaces without their own. Empty means
    /// `CodeReview.standardPrompt`.
    var codeReviewPrompt = ""
    var agentQueueSkipPermissions = true
    var agentQueueAskClaude = false
    /// The runner and the agent a space's sessions use when the space does not choose its own.
    var sessionRunner = Runners.defaultId
    var sessionAgent = AgentKind.claude.id
    @ObservationIgnored var processingQueue = false
    /// Whether `runStartRequests` is under way, so two rounds never start the same request.
    @ObservationIgnored var processingRequests = false
    /// Which notifications are sent.
    var notify = NotificationSettings() {
        didSet {
            Notifier.sound = notify.sound
            Notifier.channelSettings = notify.channels
            TelegramBot.shared.apply()
        }
    }
    /// What each session was doing at the last look, to notice when it stops or its pull request closes.
    @ObservationIgnored var sessionKinds: [String: SessionStatus.Kind] = [:]
    /// When each task's "session working, no timer" notice was last sent.
    @ObservationIgnored var answeredRemindedAt: [UUID: Date] = [:]
    /// When each pull request's session was last sent a message without being asked to, by pull
    /// request id: what keeps an agent that cannot fix its checks from being asked for ever.
    /// Banners waiting for the operator to tell the same news better (`OperatorHold`).
    @ObservationIgnored var heldNotices: [OperatorHold.Held] = []
    @ObservationIgnored var autoAsked: [String: [Date]] = [:]
    /// When the operator last answered each session, by `AgentSession.id`, which stays the same
    /// when a Claude Code session carries on under a new worktree id.
    @ObservationIgnored var operatorReplied: [UUID: [Date]] = [:]
    /// Tickets already seen as assigned to me; nil until the first look, which only takes note.
    @ObservationIgnored var knownAssigned: Set<String>?
    /// Reviews asked of the user on GitHub: those already seen, and those the bell lists.
    var reviewRequests = ReviewRequests()
    @ObservationIgnored var refreshingReviewRequests = false
    /// Waiting items the user cleared from the bell's list, by `WaitingItem.id`.
    var clearedWaiting: Set<String> = []
    /// Where reviews and comments were announced up to, by pull request page, from before each
    /// task kept its own list. Only read now: an entry moves to its `TaskPullRequest` when that
    /// is first recorded, so feedback announced by an older version is not announced again.
    var pullRequestFeedbackSeen: [String: Date] = [:]
    /// What each space's tracker lists as assigned to me, as of the last look (kept in `assigned.json`).
    var assignedTickets: [UUID: [RemoteTicket]] = [:]
    /// Why a space's tracker could not be read at the last look.
    var assignedErrors: [UUID: String] = [:]
    var refreshingAssigned = false
    /// Assigned tickets the user does not want on the board, by `RemoteTicket.id`.
    var ignoredAssigned: Set<String> = []
    /// When the end-of-day reminder about unlogged time was last sent.
    @ObservationIgnored var unloggedRemindedAt: Date?
    /// What the last review found, over every space.
    var review: Review?
    /// The Claude home whose login runs the review, as typed; empty for the default one.
    var reviewHome = ""
    var reviewModel = ClaudeCode.defaultModel
    /// Whether a session that stops starts a review by itself.
    var reviewWhenSessionStops = false
    var reviewing = false
    /// Review lines the user dismissed, by task id, with what each was about (`ReviewItem.key`).
    var reviewDismissed: [String: String] = [:]
    /// When a review last started, so automatic ones keep their distance.
    @ObservationIgnored var reviewRanAt: Date?
    /// Exactly what the last request to Claude held, to be read in the app. Not saved.
    var lastReviewPrompt: String?
    /// The last standup update written for each space, by space id.
    var standups: [UUID: StandupNote] = [:]
    /// When each space's standup reminder was last sent, so it comes once a day.
    @ObservationIgnored var standupRemindedAt: [UUID: Date] = [:]
    /// A space whose standup window should open: set by the menu bar, a command, the overview or a
    /// notification, and cleared once the window is asked for (`StandupOpener`). Not saved.
    var openStandup: UUID?
    /// How often each space's standup was asked for, so a window already open knows it was asked
    /// for again and can move on to the next meeting. Not saved.
    var standupRequests: [UUID: Int] = [:]
    /// A task the main window should show: set by a click on its reminder, and cleared by the
    /// window once it shows the task. Not saved.
    var openTask: UUID?
    /// The tab `openTask` opens on when not the ticket's; cleared with it.
    var openTaskTab: IssueDetailView.Tab?
    /// A task to find among the board's cards, rather than open: set by the Inbox, and cleared by
    /// the main window once it shows it. Not saved.
    var showOnBoard: UUID?
    /// What the Inbox window shows: its tab, and the space every tab lists (nil for all). Not saved.
    var inboxTab = InboxTab.notifications
    var inboxSpace: UUID?
    /// A request for the main window to open the review sheet: a pull request's link dropped on the
    /// board or of a review request, or an empty text from the menu bar, where the sheet looks at
    /// the clipboard itself.
    /// Cleared by the window once it shows the sheet. Not saved.
    var openReview: String?

    /// Takes a dropped text when it is a pull request's link. Cards are dragged as text too, so
    /// the board's drop targets ask this first.
    func takeDrop(_ text: String) -> Bool {
        guard Runners.anyAvailable, CodeReview.pullRequest(text) != nil else { return false }
        openReview = text
        return true
    }
    /// The overview's widgets in the user's order; empty means the default. Read it through
    /// `overviewPlacements`, which fills in widgets the file does not mention.
    var overviewLayout: [OverviewSlot] = []
    /// Since when the user has been at the Mac in one go; nil while away or idle. Not saved.
    var activeSince: Date? = Date()
    @ObservationIgnored var noTimerRemindedAt: Date?
    /// Set for a short while after a timer starts late: the choice to count from earlier.
    var backdateOffer: BackdateOffer?
    /// Whether a moved card's ticket should change status too, waiting for an answer. Not saved.
    var statusQuestions: [StatusQuestion] = []
    var isAway: Bool { !awayReasons.isEmpty }
    /// How many times a running entry has been reported as running long.
    @ObservationIgnored var longTimerReminders: [UUID: Int] = [:]
    /// Updated every second; views showing running timers read from here.
    var now = Date()

    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var statusLoop: Task<Void, Never>?
    @ObservationIgnored private var reviewRequestLoop: Task<Void, Never>?
    var refreshingStatuses = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// Live status of the runners' worktrees by id; nil until a runner answered, or when none can be reached.
    var sessionStatuses: [String: SessionStatus]?
    /// The runners that answered at the last refresh. A session of one that did not has no status.
    var answeredRunners: Set<String> = []
    /// Worktrees created in Orca that carry a task's ticket reference, by task id. Never saved: they
    /// are found again from Orca on every refresh.
    var linkedSessions: [UUID: [AgentSession]] = [:]
    /// Worktree ids being removed in Orca right now, so the views can show it is under way.
    var removingWorktrees: Set<String> = []
    /// Pull requests found by asking GitHub about a worktree's branch, by worktree id, for when
    /// Orca reports none.
    @ObservationIgnored private var pullRequests: [String: [GitHub.PullRequest]] = [:]
    /// What each stopped session's transcript ends on, by worktree id. Read again on every refresh.
    @ObservationIgnored private var transcripts: [String: SessionTranscript.Last] = [:]
    /// Title, description and dates of the tasks' pull requests, by their page, as read from
    /// GitHub since launch. The description is not saved, so a standup asks again for recent ones.
    @ObservationIgnored private var pullRequestDetails: [URL: GitHub.PullRequestDetail] = [:]
    @ObservationIgnored private var pullRequestAsked: [String: Date] = [:]
    /// Reviews and comments on the tasks' pull requests, by the pull request's page.
    @ObservationIgnored private var pullRequestFeedback: [URL: GitHub.PullRequestFeedback] = [:]
    /// When GitHub was last asked about each pull request, by `TaskPullRequest.id`, since launch.
    @ObservationIgnored private var pullRequestPolled: [String: Date] = [:]
    @ObservationIgnored private var pollingPullRequests = false
    /// When the accounts were last searched for open pull requests no task lists, since launch.
    @ObservationIgnored private var openPullRequestsSearched = Date.distantPast
    @ObservationIgnored private var searchingOpenPullRequests = false
    /// The developer's open pull requests on GitHub that no task lists, for the Pull Requests
    /// window. Never saved: the next search finds them again.
    var loosePullRequests: [TaskPullRequest] = []
    /// The developer's own GitHub logins, read from gh at most every hour.
    @ObservationIgnored private var githubLogins: (logins: Set<String>, at: Date)?
    @ObservationIgnored var knownRepos: [SessionRepo] = []
    @ObservationIgnored private var knownReposAt = Date.distantPast
    @ObservationIgnored private var sessionLoop: Task<Void, Never>?
    @ObservationIgnored private var refreshingSessions = false

    /// When the user left (sleep, lock or display off) with a timer running; nil while they are here.
    /// Saved, so a Mac that shut down while asleep still asks on the next launch.
    @ObservationIgnored private(set) var awaySince: Date?
    /// What currently keeps the user away. They are back when it is empty.
    @ObservationIgnored private var awayReasons: Set<String> = [] {
        didSet { UserActivity.screenAway = !awayReasons.isEmpty }
    }
    @ObservationIgnored private var askingAboutAway = false

    /// What `data.json` holds. Internal, not private: `SyncRecords.swift` reads and rebuilds it.
    struct Snapshot: Codable {
        var projects: [Project]
        var tasks: [TaskItem]
        var columns: [BoardColumn]?
        var singleTimer: Bool?
        var claudeModel: String?
        var aiInstructions: String?
        var autoLogComment: Bool?
        var awaySince: Date?
        var agentQueueLimit: Int?
        var agentQueueSkipPermissions: Bool?
        var agentQueueAskClaude: Bool?
        var notify: NotificationSettings?
        var knownAssigned: [String]?
        var clearedWaiting: [String]?
        var pullRequestFeedbackSeen: [String: Date]?
        var ignoredAssigned: [String]?
        var unloggedRemindedAt: Date?
        var goals: [Goal]?
        /// Keyed by the space's UUID string: dictionaries with UUID keys encode as arrays.
        var standups: [String: StandupNote]?
        var standupRemindedAt: [String: Date]?
        var review: Review?
        var reviewHome: String?
        var reviewModel: String?
        var reviewWhenSessionStops: Bool?
        var reviewDismissed: [String: String]?
        var overviewLayout: [OverviewSlot]?
        var codeReviewPrompt: String?
        var sessionRunner: String?
        var sessionAgent: String?
        /// The data version that wrote the file (`SyncSchema`); nil in files from before it existed, which are version 1.
        var schema: Int?
        /// When each synced record last changed or was deleted.
        var sync: SyncMeta?
        /// This Mac's sync: whether it is on, and the other Macs by tailnet name. Not synced.
        var syncEnabled: Bool?
        var syncPeers: [String]?
        /// What each Mac publishes about its sessions, by `Machine.id`, this Mac's own included.
        var hosts: [String: HostState]?
        var queueHost: String?
        var backgroundHost: String?
        var repositories: [Repository]? = nil
        var reviewRequests: ReviewRequests? = nil
    }

    /// Stamps of the synced records, and the records as last saved, to see what a save changes.
    @ObservationIgnored var syncMeta = SyncMeta()
    @ObservationIgnored var savedRecords: [String: Data] = [:] {
        didSet {
            guard savedRecords != oldValue else { return }
            recordsGeneration += 1
            cachedDigest = nil
        }
    }
    /// Counts changes to `savedRecords` in this run, so a watch can tell one happened without
    /// comparing the records (`PeerWatch.swift`).
    @ObservationIgnored var recordsGeneration = 0
    @ObservationIgnored var cachedDigest: String?
    /// Syncing with the user's other Macs over Tailscale (`PeerSync.swift`).
    var syncEnabled = false
    var syncPeers: [String] = []
    var peerStatus: [String: PeerStatus] = [:]
    /// The last keys filled in from another Mac (`KeyShare`). Not saved.
    var keysArrived: KeysArrival?
    /// What the user's other Macs publish about their sessions, by `Machine.id` (`Hosts.swift`).
    var hosts: [String: HostState] = [:]
    /// The Mac queued tasks run on; nil for the Mac they were queued on. Synced.
    var queueHost: String?
    /// The Mac that sends shared notices while the user is at none; nil to let the Macs agree on one. Synced.
    var backgroundHost: String?
    /// When each other Mac was last heard from, by `Machine.id`. Not saved.
    @ObservationIgnored var hostSeen: [String: Date] = [:]
    /// When this run of the app started: how long sync has had to work before it counts as broken.
    @ObservationIgnored let launchedAt = Date()
    /// When this Mac last woke from sleep: the time asleep is not time without sync. Not saved.
    @ObservationIgnored var wokeAt: Date?
    /// When an update was last looked for because another Mac runs a newer data version.
    @ObservationIgnored var newerPeerChecked: Date?
    /// This Mac's sessions as last published to the others; saved, so a restart does not republish.
    @ObservationIgnored var publishedHost: HostState?
    /// Where an update stands (`Updater.swift`), and the checked app waiting to be installed.
    var update: UpdateState = .idle
    /// Whether this Mac is being kept from sleeping now, and why.
    var keepAwake: KeepAwakeState = .idle
    @ObservationIgnored var updateStaged: URL?
    @ObservationIgnored var updateLoop: Task<Void, Never>?
    /// Why this Mac is not answering other Macs; nil while it listens.
    var syncServerProblem: String?
    var syncListening: String?
    @ObservationIgnored var peerServer: PeerServer?
    /// `board.sock`, open while this Mac shares its board with an operator (`BoardServer.swift`).
    @ObservationIgnored var boardServer: BoardServer?
    /// Why `board.sock` could not be opened; nil while it is open or not wanted.
    var boardProblem: String?
    /// What the operator did and said, this Mac's own (`OperatorLog.swift`).
    var operatorLog: [OperatorLogEntry] = []
    /// The notifications this Mac sent (`NoticeHistory`), oldest first.
    var noticeHistory: [SentNotice] = []
    /// The operator's session and suggestions on this Mac (`OperatorState.swift`).
    var operatorState = OperatorState()
    /// `board wait` calls open now: the operator is waiting for news.
    var operatorWaits = 0
    var operatorStarting = false
    /// Why the operator could not be started or stopped; nil when nothing went wrong.
    var operatorProblem: String?
    /// News on the board for `board wait` (`OperatorEvents.swift`).
    @ObservationIgnored let operatorEvents = OperatorEventLog()
    @ObservationIgnored var readinessCheckedAt = Date.distantPast
    @ObservationIgnored var deployCheckedAt = Date.distantPast
    @ObservationIgnored var deployChecking = false
    @ObservationIgnored var ticketsCheckedAt: [UUID: Date] = [:]
    /// Scouts whose answer is being read, so a second look does not read it twice.
    @ObservationIgnored var scoutsFinishing: Set<UUID> = []
    var scoutStarting: Set<UUID> = []
    @ObservationIgnored var syncTask: Task<Void, Never>?
    /// The first change the scheduled sync is waiting to send, so later ones cannot put it off
    /// past `syncMaxDelay`.
    @ObservationIgnored var syncPendingSince: Date?
    @ObservationIgnored var syncLoop: Task<Void, Never>?
    /// The watch on each other Mac (`PeerWatch.swift`), by peer as listed, with an id so a loop
    /// that ends does not remove the one that replaced it.
    @ObservationIgnored var watchLoops: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    /// The watch each other Mac holds here, by `Machine.id`: a newer one ends the older.
    @ObservationIgnored var watchTurns: [String: UUID] = [:]
    /// Set while merged records are put in place, so that save does not send them straight back.
    @ObservationIgnored var applyingSync = false
    /// The records as last sent to or received from the other Macs, to tell whether a save has anything new for them.
    @ObservationIgnored var syncedRecords: [String: Data] = [:]
    /// Why this run must not write `data.json`: it was written by a newer TaskDeck, whose fields
    /// this one would drop, or it could not be read and writing would replace it with almost nothing.
    @ObservationIgnored private(set) var saveBlocked: String?

    static var dataURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TaskDeck", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("data.json")
    }

    init() {
        load()
        if let saveBlocked {
            // After launch, so the alert has the app to sit on.
            Task { @MainActor in
                let alert = NSAlert()
                alert.messageText = "TaskDeck is not saving changes"
                alert.informativeText = saveBlocked
                alert.alertStyle = .warning
                alert.runModal()
            }
        }
        // After launch: listening and the first sync must not hold up the window.
        Task { @MainActor [weak self] in self?.applySyncSettings() }
        startUpdateChecks()
        applyKeepAwake()
        operatorLog = OperatorLog.load()
        noticeHistory = NoticeHistory.load()
        Notifier.onSent = { [weak self] notice in self?.keepSentNotice(notice) }
        operatorState = OperatorState.load()
        applyBoardAccess()
        // Said outright: whether `didSet` runs for values set during init is easy to get wrong.
        Notifier.sound = notify.sound
        Notifier.channelSettings = notify.channels
        loadAssigned()
        Notifier.setUp()
        Notifier.onStart = { [weak self] id, since in self?.startTimer(id, from: since) }
        Notifier.onStandup = { [weak self] id in self?.openStandup = id }
        Notifier.onSession = { [weak self] worktree in
            guard let self, let session = self.tasks.lazy.flatMap(self.sessions(of:)).first(where: { $0.worktreeId == worktree })
            else { return }
            Task { await Runners.reveal(session) }
        }
        Notifier.onAsk = { [weak self] ask, pr, task in self?.ask(ask, pullRequest: pr, task: task) }
        Notifier.onAskTicket = { [weak self] task in self?.askAboutComment(task: task) }
        Notifier.onReply = { [weak self] text, session in self?.reply(text, toSession: session) }
        Notifier.onStopTimer = { [weak self] id in self?.stopTimer(id) }
        Notifier.onMoveToDone = { [weak self] id in self?.moveToDone(id) }
        Notifier.onReview = { [weak self] link in self?.openReview = link }
        Notifier.onLink = { [weak self] link, space in self?.openNoticeLink(link, space: space) }
        Notifier.onOperator = { [weak self] action, notice, text in self?.answerOperatorNotice(action, notice, text: text) }
        Notifier.onOperatorChoice = { [weak self] choice, question, notice in self?.pickOperatorChoice(choice, question: question, notice) }
        Notifier.onReminder = { [weak self] task, id, snooze in self?.answerReminder(task: task, id: id, snooze: snooze) }
        TelegramBot.shared.store = self
        TelegramBot.shared.apply()
        Runners.openRemote = { [weak self] session in await self?.openRemote(session) }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.now = Date()
                self?.updateDockBadge()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t

        // Keep the trackers' own statuses fresh: at launch and every 15 minutes.
        statusLoop = Task { [weak self] in
            while !Task.isCancelled {
                // The trackers' statuses are saved on the tasks and sync: one Mac asks. Each Mac
                // asks for its own list of assigned tickets, which does not sync.
                if self?.isLead == true { await self?.refreshRemoteStatuses() }
                await self?.refreshAssigned()
                try? await Task.sleep(for: .seconds(15 * 60))
            }
        }

        // Somebody waits for these, so sooner than the trackers, and whether or not the app is in front.
        reviewRequestLoop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshReviewRequests()
                try? await Task.sleep(for: .seconds(5 * 60))
            }
        }

        // Agent sessions change by the minute. Only while the app is in front: nobody sees the cards otherwise.
        // The agent queue also needs them while the app is in the background, at a slower pace.
        sessionLoop = Task { [weak self] in
            var round = 0
            while !Task.isCancelled {
                round += 1
                // In the background only what someone is waiting to hear about is worth asking Orca for.
                if NSApplication.shared.isActive || (self?.watchesSessionsInBackground == true && round % 3 == 0) {
                    await self?.refreshSessionStatuses()
                    // After Orca, which may have just reported a new one; and also when Orca is
                    // closed, since the pull requests are saved with their tasks. One Mac asks
                    // GitHub and announces; the answers sync to the others.
                    if self?.isLead == true {
                        await self?.linkOpenPullRequests()
                        await self?.refreshPullRequestStatuses()
                    }
                    self?.noticeSessionChanges()
                    await self?.runAgentQueue()
                }
                // After the statuses are fresh, so stopped sessions are news at once.
                self?.observeOperatorBoard()
                // Whatever the app is doing: the user asked from another Mac and waits for it.
                await self?.runStartRequests()
                self?.noticeTimers()
                self?.noticeStandups()
                self?.noticeReminders()
                self?.trackPresence()
                self?.noticeNoTimer()
                self?.applyKeepAwake()
                try? await Task.sleep(for: .seconds(10))
            }
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    // Using the app proves the user is back, even if a wake or unlock notice never came.
                    if let self, self.awaySince != nil {
                        self.awayReasons.removeAll()
                        self.askAboutAway(until: Date())
                    }
                    await self?.refreshSessionStatuses()
                }
            })

        // A closed app cannot count time.
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Quitting while away (a restart during sleep): nobody is there to ask, so the
                    // time away is left out, as it was before the question existed.
                    if let self, let since = self.awaySince {
                        self.cutAway(at: since, resumeAt: nil)
                        self.awaySince = nil
                    }
                    self?.flushHeldNotices()
                    self?.stopAll()
                    self?.save()
                    self?.boardServer?.stop()
                }
            })

        // Sleep, a locked screen or a dark display mean the user walked away. Timers keep running;
        // the user decides what to do with that time when they are back.
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let leaving: [(NotificationCenter, Notification.Name, String)] = [
            (workspace, NSWorkspace.willSleepNotification, "sleep"),
            (workspace, NSWorkspace.screensDidSleepNotification, "display"),
            (distributed, Notification.Name("com.apple.screenIsLocked"), "lock"),
        ]
        let returning: [(NotificationCenter, Notification.Name, String)] = [
            (workspace, NSWorkspace.didWakeNotification, "sleep"),
            (workspace, NSWorkspace.screensDidWakeNotification, "display"),
            (distributed, Notification.Name("com.apple.screenIsUnlocked"), "lock"),
        ]
        for (center, name, reason) in leaving {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.left(reason) }
            })
        }
        for (center, name, reason) in returning {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.returned(reason) }
            })
        }
        // Left over from a run that ended while the user was away (shutdown during sleep, a crash).
        if awaySince != nil {
            Task { @MainActor [weak self] in self?.askAboutAway(until: Date()) }
        }
    }

    // MARK: Away

    private func left(_ reason: String) {
        awayReasons.insert(reason)
        activeSince = nil
        // Before the Mac sleeps, if it can: the other Macs should take over the notices now.
        publishHostState()
        if syncEnabled { Task { await syncNow() } }
        // The first sign counts: the display goes dark some time before the Mac sleeps.
        guard awaySince == nil, tasks.contains(where: \.isRunning) else { return }
        awaySince = Date()
        save()
    }

    private func returned(_ reason: String) {
        awayReasons.remove(reason)
        if reason == "sleep" { syncAfterWake() }
        if awayReasons.isEmpty, activeSince == nil { activeSince = Date() }
        // A display that wakes behind a locked screen is not the user being back.
        guard awayReasons.isEmpty, awaySince != nil else { return }
        let back = Date()
        // After the handler, so the alert does not hold up the system's notification.
        Task { @MainActor [weak self] in self?.askAboutAway(until: back) }
    }

    /// Asks what to do with the time a timer ran while the user was away.
    private func askAboutAway(until back: Date) {
        guard !askingAboutAway, let since = awaySince else { return }
        let running = tasks.filter { task in task.entries.contains { $0.end == nil && $0.start < since } }
        let away = back.timeIntervalSince(since)
        // Nothing to decide: no timer was running through it, or it was a glance away.
        guard !running.isEmpty, away >= 120 else {
            awaySince = nil
            save()
            return
        }
        askingAboutAway = true
        defer { askingAboutAway = false }

        let clock = since.formatted(date: Calendar.current.isDate(since, inSameDayAs: back) ? .omitted : .abbreviated,
                                    time: .shortened)
        let what = running.count == 1
            ? "The timer on “\("\(running[0].displayRef) \(running[0].title)".trimmingCharacters(in: .whitespaces))”"
            : "\(running.count) timers"
        let alert = NSAlert()
        alert.messageText = "You were away for \(Fmt.short(away))"
        alert.informativeText = """
            \(what) kept running since \(clock).

            Pause stops it at \(clock), so the time away is not counted. \
            Continue from Now also leaves the time away out, and keeps the timer running. \
            Keep Running counts the time away.
            """
        alert.addButton(withTitle: "Pause")
        alert.addButton(withTitle: "Continue from Now")
        alert.addButton(withTitle: "Keep Running")
        NSApplication.shared.activate(ignoringOtherApps: true)
        let answer = alert.runModal()

        awaySince = nil
        switch answer {
        case .alertFirstButtonReturn: cutAway(at: since, resumeAt: nil)
        case .alertSecondButtonReturn: cutAway(at: since, resumeAt: back)
        default: break
        }
        now = Date()
        updateDockBadge()
        save()
    }

    /// Ends the stretches that ran through the time away at the moment the user left, and optionally
    /// starts new ones from when they came back.
    private func cutAway(at since: Date, resumeAt back: Date?) {
        for i in tasks.indices {
            var cut = false
            // Only this Mac's timers: being away from this Mac says nothing about another one.
            for j in tasks[i].entries.indices where tasks[i].entries[j].end == nil && tasks[i].entries[j].isLocal
                && tasks[i].entries[j].start < since {
                tasks[i].entries[j].end = since
                cut = true
            }
            if cut, let back { tasks[i].entries.append(TimeEntry(start: back, machine: Machine.id)) }
        }
    }

    // MARK: Persistence

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let data = try? Data(contentsOf: Self.dataURL)
        let (read, blocked) = Self.read(data, decoder: decoder)
        saveBlocked = blocked
        if let snap = read {
            adopt(snap)
        } else if data == nil, !FileManager.default.fileExists(atPath: Self.dataURL.path) {
            projects = [
                Project(name: "Onerhino", kind: .redmine, colorIndex: 6),
                Project(name: "Aries/Slate", kind: .jira, colorIndex: 0),
                Project(name: "Apideck", kind: .github, colorIndex: 3),
            ]
            save()
        }
    }

    /// Puts a snapshot's contents in place: at launch, and after merging another Mac's records.
    /// The records it holds count as saved, so the next save stamps only what changes after it.
    func adopt(_ snap: Snapshot) {
        syncMeta = snap.sync ?? SyncMeta()
        savedRecords = snap.syncRecords()
        projects = snap.projects
        repositories = snap.repositories ?? []
        tasks = snap.tasks
        if let saved = snap.columns, !saved.isEmpty { columns = saved }
        adoptOrphans()
        singleTimer = snap.singleTimer ?? false
        claudeModel = snap.claudeModel ?? Claude.defaultModel
        aiInstructions = snap.aiInstructions ?? ""
        autoLogComment = snap.autoLogComment ?? false
        awaySince = snap.awaySince
        agentQueueLimit = snap.agentQueueLimit ?? 2
        agentQueueSkipPermissions = snap.agentQueueSkipPermissions ?? true
        agentQueueAskClaude = snap.agentQueueAskClaude ?? false
        notify = snap.notify ?? NotificationSettings()
        knownAssigned = snap.knownAssigned.map(Set.init)
        reviewRequests = snap.reviewRequests ?? ReviewRequests()
        clearedWaiting = Set(snap.clearedWaiting ?? [])
        pullRequestFeedbackSeen = snap.pullRequestFeedbackSeen ?? [:]
        ignoredAssigned = Set(snap.ignoredAssigned ?? [])
        unloggedRemindedAt = snap.unloggedRemindedAt
        goals = snap.goals ?? []
        standups = Self.byUUID(snap.standups)
        standupRemindedAt = Self.byUUID(snap.standupRemindedAt)
        review = snap.review
        reviewHome = snap.reviewHome ?? ""
        reviewModel = snap.reviewModel ?? ClaudeCode.defaultModel
        reviewWhenSessionStops = snap.reviewWhenSessionStops ?? false
        reviewDismissed = snap.reviewDismissed ?? [:]
        overviewLayout = snap.overviewLayout ?? []
        codeReviewPrompt = snap.codeReviewPrompt ?? ""
        sessionRunner = snap.sessionRunner ?? Runners.defaultId
        sessionAgent = snap.sessionAgent ?? AgentKind.claude.id
        syncEnabled = snap.syncEnabled ?? false
        syncPeers = snap.syncPeers ?? []
        hosts = (snap.hosts ?? [:]).filter { $0.key != Machine.id }
        queueHost = snap.queueHost
        backgroundHost = snap.backgroundHost
        publishedHost = snap.hosts?[Machine.id]
    }

    /// What a data file holds, and why it must not be saved over: it comes from a newer TaskDeck,
    /// whose fields this one would drop, or it cannot be read, and saving would replace it with
    /// almost nothing. No file at all is neither: a first launch.
    static func read(_ data: Data?, decoder: JSONDecoder) -> (snapshot: Snapshot?, blocked: String?) {
        guard let data else { return (nil, nil) }
        guard let snap = try? decoder.decode(Snapshot.self, from: data) else {
            return (nil, "Your data file could not be read, so TaskDeck saves no changes rather than replace it. It is at \(dataURL.path).")
        }
        if (snap.schema ?? 1) > SyncSchema.current {
            return (snap, "Your data was saved by a newer version of TaskDeck (data version \(snap.schema ?? 1); this one knows \(SyncSchema.current)). This version shows it but saves no changes, so it cannot drop what it does not know. Install the newer version.")
        }
        return (snap, nil)
    }

    func save() {
        guard saveBlocked == nil else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var snap = makeSnapshot()
        // What changed since the last save gets the time of this one; what is gone, a deletion.
        let records = snap.syncRecords()
        syncMeta = SyncMerge.stamp(syncMeta, before: savedRecords, after: records)
        savedRecords = records
        snap.schema = SyncSchema.current
        snap.sync = syncMeta
        if let data = try? encoder.encode(snap) {
            try? data.write(to: Self.dataURL, options: .atomic)
        }
        if !applyingSync, changedSinceSync(records) { scheduleSync() }
    }

    /// Everything that is saved, as it stands now, with the stamps of the last save.
    func makeSnapshot() -> Snapshot {
        var snap = Snapshot(projects: projects, tasks: tasks, columns: columns, singleTimer: singleTimer,
                            claudeModel: claudeModel, aiInstructions: aiInstructions, autoLogComment: autoLogComment,
                            awaySince: awaySince, agentQueueLimit: agentQueueLimit,
                            agentQueueSkipPermissions: agentQueueSkipPermissions,
                            agentQueueAskClaude: agentQueueAskClaude, notify: notify,
                            knownAssigned: knownAssigned.map { $0.sorted() },
                            clearedWaiting: clearedWaiting.isEmpty ? nil : clearedWaiting.sorted(),
                            pullRequestFeedbackSeen: pullRequestFeedbackSeen.isEmpty ? nil : pullRequestFeedbackSeen,
                            ignoredAssigned: ignoredAssigned.isEmpty ? nil : ignoredAssigned.sorted(), unloggedRemindedAt: unloggedRemindedAt,
                            goals: goals.isEmpty ? nil : goals,
                            standups: standups.isEmpty ? nil : Self.byString(standups),
                            standupRemindedAt: standupRemindedAt.isEmpty ? nil : Self.byString(standupRemindedAt),
                            review: review, reviewHome: reviewHome.isEmpty ? nil : reviewHome,
                            reviewModel: reviewModel, reviewWhenSessionStops: reviewWhenSessionStops,
                            reviewDismissed: reviewDismissed.isEmpty ? nil : reviewDismissed,
                            overviewLayout: overviewLayout.isEmpty ? nil : overviewLayout,
                            codeReviewPrompt: codeReviewPrompt.isEmpty ? nil : codeReviewPrompt,
                            sessionRunner: sessionRunner, sessionAgent: sessionAgent)
        snap.syncEnabled = syncEnabled ? true : nil
        snap.syncPeers = syncPeers.isEmpty ? nil : syncPeers
        var allHosts = hosts
        allHosts[Machine.id] = publishedHost
        snap.hosts = allHosts.isEmpty ? nil : allHosts
        snap.queueHost = queueHost
        snap.backgroundHost = backgroundHost
        snap.repositories = repositories.isEmpty ? nil : repositories
        snap.reviewRequests = reviewRequests.isEmpty ? nil : reviewRequests
        snap.schema = SyncSchema.current
        snap.sync = syncMeta
        return snap
    }

    private static func byUUID<Value>(_ saved: [String: Value]?) -> [UUID: Value] {
        var out: [UUID: Value] = [:]
        for (key, value) in saved ?? [:] { if let id = UUID(uuidString: key) { out[id] = value } }
        return out
    }

    private static func byString<Value>(_ values: [UUID: Value]) -> [String: Value] {
        Dictionary(uniqueKeysWithValues: values.map { ($0.key.uuidString, $0.value) })
    }

    // MARK: Projects

    func project(_ id: UUID?) -> Project? {
        guard let id else { return nil }
        return projects.first { $0.id == id }
    }

    func upsert(_ project: Project) {
        if let i = projects.firstIndex(where: { $0.id == project.id }) {
            projects[i] = project
        } else {
            projects.append(project)
        }
        save()
    }

    func delete(project: Project) {
        projects.removeAll { $0.id == project.id }
        for i in tasks.indices where tasks[i].projectId == project.id {
            tasks[i].projectId = nil
        }
        standups[project.id] = nil
        standupRemindedAt[project.id] = nil
        Keychain.delete(account: project.keychainAccount)
        Keychain.delete(account: Claude.legacyKeyAccount(project))
        save()
    }

    // MARK: Tasks

    func task(_ id: UUID) -> TaskItem? { tasks.first { $0.id == id } }

    func tasks(in columnId: String, project filter: UUID?) -> [TaskItem] {
        tasks.filter { $0.status == columnId && !$0.archived && (filter == nil || $0.projectId == filter) }
            .sorted { $0.order < $1.order }
    }

    private var nextOrder: Double { (tasks.map(\.order).max() ?? 0) + 1 }

    func upsert(_ task: TaskItem) {
        var task = task
        if let i = tasks.firstIndex(where: { $0.id == task.id }) {
            let moved = tasks[i].status != task.status
            // The move log is the store's: an edited copy may hold an older one.
            task.moves = tasks[i].moves
            // So are the comment marks: an older one would tell the same comments again.
            task.commentMarks = tasks[i].commentMarks
            if moved {
                task.order = nextOrder
                task.queueNote = nil
                task.noteMove(to: task.status)
                if role(of: task.status) == .agents { task.runOn = queueTarget }
            }
            tasks[i] = task
            if role(of: task.status) == .done { closeEntries(at: i) }
        } else {
            task.order = nextOrder
            tasks.append(task)
        }
        save()
    }

    func delete(task id: UUID) {
        tasks.removeAll { $0.id == id }
        TicketCache.remove(id)
        save()
    }

    func move(_ id: UUID, to columnId: String) {
        guard let i = tasks.firstIndex(where: { $0.id == id }), column(columnId) != nil else { return }
        // A search shows archived cards too; moving one is putting it back on the board, even
        // into the lane it was archived from.
        guard tasks[i].status != columnId || tasks[i].archived else { return }
        let changedColumn = tasks[i].status != columnId
        tasks[i].archived = false
        let from = role(of: tasks[i].status)
        tasks[i].status = columnId
        tasks[i].noteMove(to: columnId)
        tasks[i].order = nextOrder
        // Moving a card to In progress is saying "I am on this now". Not from the agents' lane:
        // that card was the agent's work, and picking it up is not the user starting on it.
        if notify.autoStartInProgress, role(of: columnId) == .inProgress, from != .agents, !tasks[i].isRunning {
            begin(i)
            now = Date()
            updateDockBadge()
        }
        // Dragging a task back into the queue is how a failed start is tried again.
        tasks[i].queueNote = nil
        if role(of: columnId) == .agents { tasks[i].runOn = queueTarget }
        if role(of: columnId) == .done { closeEntries(at: i) }
        save()
        // Only here, where the user moved the card: the agent queue and merges set the column themselves.
        if changedColumn, let column = column(columnId) { askStatus(afterMoving: id, to: column) }
    }

    /// A move asked for through `board.sock`. Like the moves the app makes itself (the agent queue,
    /// a merge) it asks nothing about the ticket and sends nothing to the tracker, and it starts
    /// no timer: the operator moving a card is not the user starting on it. Entering the agents'
    /// column queues the task as a drag does; Done stops this Mac's timer on it.
    func operatorMove(_ id: UUID, to columnId: String) {
        guard let i = tasks.firstIndex(where: { $0.id == id }), column(columnId) != nil,
              !tasks[i].archived, tasks[i].status != columnId else { return }
        tasks[i].status = columnId
        tasks[i].noteMove(to: columnId)
        tasks[i].order = nextOrder
        tasks[i].queueNote = nil
        if role(of: columnId) == .agents { tasks[i].runOn = queueTarget }
        if role(of: columnId) == .done { closeEntries(at: i, localOnly: true) }
        save()
    }

    /// Puts a task just above another one in a column, or last when `target` is nil, changing
    /// its column if needed.
    func place(_ id: UUID, before target: UUID?, in columnId: String) {
        guard id != target, column(columnId) != nil, tasks.contains(where: { $0.id == id }) else { return }
        move(id, to: columnId)
        // The whole column, not only the space being shown: `order` is shared by every space.
        var ids = tasks.filter { $0.status == columnId && !$0.archived && $0.id != id }
            .sorted { $0.order < $1.order }
            .map(\.id)
        ids.insert(id, at: target.flatMap { ids.firstIndex(of: $0) } ?? ids.count)
        // Renumbered rather than squeezed between two neighbours: tasks can share an `order`,
        // and then there is no value in between. Order is only ever compared inside a column.
        for (position, taskId) in ids.enumerated() {
            if let i = tasks.firstIndex(where: { $0.id == taskId }) { tasks[i].order = Double(position + 1) }
        }
        save()
    }

    /// Puts a task first in its own column.
    func moveToTop(_ id: UUID) {
        guard let task = task(id) else { return }
        let first = tasks.filter { $0.status == task.status && !$0.archived && $0.id != id }
            .min { $0.order < $1.order }
        guard let first else { return }
        place(id, before: first.id, in: task.status)
    }

    /// Takes one task off the board, keeping its time history. A running timer is stopped:
    /// an archived task has no card to stop it from.
    func archive(task id: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        closeEntries(at: i)
        tasks[i].archived = true
        save()
    }

    /// "Move to Done" on a merged pull request's banner: a move like dragging the card, so the
    /// ticket's status question follows. The board's first Done column.
    func moveToDone(_ id: UUID) {
        guard let task = task(id), !task.archived, role(of: task.status) != .done,
              let done = columns.first(where: { $0.role == .done }) else { return }
        move(id, to: done.id)
    }

    func archive(column columnId: String) {
        for i in tasks.indices where tasks[i].status == columnId {
            tasks[i].archived = true
        }
        save()
    }

    // MARK: Goals

    func goal(_ id: UUID?) -> Goal? {
        guard let id else { return nil }
        return goals.first { $0.id == id }
    }

    /// A goal's tasks, archived ones included: they are part of what was done for it.
    func tasks(of goalId: UUID) -> [TaskItem] {
        tasks.filter { $0.goalId == goalId }.sorted { $0.order < $1.order }
    }

    func isDone(_ task: TaskItem) -> Bool { task.archived || role(of: task.status) == .done }

    /// Goals to show for a space: those with a task in it, and those with no task yet, which
    /// would otherwise be nowhere to be found. Active first, finished last.
    func goals(in space: UUID?) -> [Goal] {
        let rank: [GoalStatus: Int] = [.active: 0, .paused: 1, .done: 2]
        return goals.filter { goal in
            guard let space else { return true }
            let mine = tasks.filter { $0.goalId == goal.id }
            return mine.isEmpty || mine.contains { $0.projectId == space }
        }
        .sorted { (rank[$0.status] ?? 0, $0.createdAt) < (rank[$1.status] ?? 0, $1.createdAt) }
    }

    func addGoal() -> Goal {
        let goal = Goal()
        goals.append(goal)
        save()
        return goal
    }

    func updateGoal(_ id: UUID, _ change: (inout Goal) -> Void) {
        guard let i = goals.firstIndex(where: { $0.id == id }) else { return }
        var goal = goals[i]
        change(&goal)
        guard goal != goals[i] else { return }
        goals[i] = goal
        save()
    }

    /// Deletes the goal with its notes and links. Its tasks stay on the board, without a goal.
    func delete(goal id: UUID) {
        goals.removeAll { $0.id == id }
        for i in tasks.indices where tasks[i].goalId == id { tasks[i].goalId = nil }
        save()
    }

    /// The board task for a tracker ticket, if there is one, archived ones included.
    func task(project: UUID, ref: String) -> TaskItem? {
        tasks.first { $0.projectId == project && $0.ref.caseInsensitiveCompare(ref) == .orderedSame }
    }

    /// Makes a goal from a tracker's epic (or adds to `goalId`): the epic's link goes in its notes and
    /// links, the chosen children become its tasks. Children already on the board join the goal
    /// where they are, even from another goal; new ones go to the first column, or to the done
    /// column when the tracker says they are finished.
    @discardableResult
    func importEpic(_ epic: EpicTickets, project: Project, children: [EpicTickets.Child], into goalId: UUID?) -> UUID {
        let id: UUID
        if let goalId, let i = goals.firstIndex(where: { $0.id == goalId }) {
            id = goalId
            // The first epic added to a goal made by hand becomes its source, for later updates.
            if goals[i].source == nil {
                goals[i].source = GoalSource(projectId: project.id, ref: epic.ref, url: epic.url)
                goals[i].items.append(GoalItem(kind: .link, title: "\(project.kind.label) \(epic.ref): \(epic.title)", url: epic.url))
            }
        } else {
            var goal = Goal(name: epic.title)
            goal.source = GoalSource(projectId: project.id, ref: epic.ref, url: epic.url)
            goal.items = [GoalItem(kind: .link, title: "\(project.kind.label) \(epic.ref): \(epic.title)", url: epic.url)]
            goals.append(goal)
            id = goal.id
        }
        let done = columns.first { $0.role == .done }?.id ?? defaultColumnId
        for child in children {
            if let i = tasks.firstIndex(where: { $0.projectId == project.id && $0.ref.caseInsensitiveCompare(child.ref) == .orderedSame }) {
                tasks[i].goalId = id
                continue
            }
            var task = TaskItem(projectId: project.id, ref: child.ref, title: child.title, url: child.url,
                                status: child.closed ? done : defaultColumnId,
                                // GitHub's list only says open or closed; the refresh fetches the real state.
                                remoteStatus: project.kind == .github ? nil : child.status, remoteType: child.type)
            task.goalId = id
            task.order = nextOrder
            tasks.append(task)
        }
        save()
        Task { await refreshRemoteStatuses() }
        return id
    }

    func setStanding(_ goalId: UUID, _ text: String?) {
        updateGoal(goalId) {
            $0.standing = text
            $0.standingAt = text == nil ? nil : Date()
        }
    }

    func setStandup(_ spaceId: UUID, _ note: StandupNote) {
        standups[spaceId] = note
        save()
    }

    func setGoal(_ taskId: UUID, _ goalId: UUID?) {
        guard let i = tasks.firstIndex(where: { $0.id == taskId }), tasks[i].goalId != goalId else { return }
        tasks[i].goalId = goalId
        save()
    }

    // MARK: Columns

    func column(_ id: String) -> BoardColumn? { columns.first { $0.id == id } }

    func role(of columnId: String) -> ColumnRole { column(columnId)?.role ?? .normal }

    /// Where new and imported tasks go: the first not-started column, or simply the first one.
    var defaultColumnId: String {
        (columns.first { $0.role == .backlog } ?? columns.first)?.id ?? "todo"
    }

    func taskCount(in columnId: String) -> Int { tasks.filter { $0.status == columnId }.count }

    func addColumn() {
        columns.append(BoardColumn(name: "New column"))
        save()
    }

    /// Removes a column and moves its tasks (archived ones too) to another column. The last column stays.
    func deleteColumn(_ id: String) {
        guard columns.count > 1, let index = columns.firstIndex(where: { $0.id == id }) else { return }
        columns.remove(at: index)
        adoptOrphans()
        save()
    }

    /// Puts tasks whose column no longer exists into the default column.
    private func adoptOrphans() {
        let known = Set(columns.map(\.id))
        let fallback = defaultColumnId
        for i in tasks.indices where !known.contains(tasks[i].status) {
            tasks[i].status = fallback
        }
    }

    var archivedCount: Int { tasks.filter(\.archived).count }

    func unarchive(_ id: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].archived = false
        tasks[i].order = nextOrder
        save()
    }

    // MARK: Timers

    var runningTasks: [TaskItem] { tasks.filter(\.isRunning) }

    /// Dock badge: how many things wait for me, or (by choice) the running timer — the time since
    /// the single running timer was started, or how many are running.
    /// Called every second by the ticker and right after a timer starts or stops.
    private func updateDockBadge() {
        forgetCleared()
        let label: String?
        switch notify.badge {
        case .none:
            label = nil
        case .waiting:
            let count = waitingCount
            label = count == 0 ? nil : "\(count)"
        case .timer:
            let running = runningTasks
            switch running.count {
            case 0: label = nil
            // The current stretch only (since the last start), not the task's total.
            case 1: label = Fmt.hm(running[0].entries.last { $0.end == nil }?.duration(now: now) ?? 0)
            default: label = "\(running.count)"
            }
        }
        let tile = NSApplication.shared.dockTile
        if tile.badgeLabel != label { tile.badgeLabel = label }
    }

    /// `localOnly`: leave alone a timer another Mac started, which that Mac stops.
    private func closeEntries(at i: Int, localOnly: Bool = false) {
        let end = Date()
        for j in tasks[i].entries.indices where tasks[i].entries[j].end == nil && (!localOnly || tasks[i].entries[j].isLocal) {
            tasks[i].entries[j].end = end
        }
        // Discard accidental clicks (< 1s).
        tasks[i].entries.removeAll { ($0.end ?? .distantFuture).timeIntervalSince($0.start) < 1 }
    }

    func toggleTimer(_ id: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        if tasks[i].isRunning {
            closeEntries(at: i)
        } else {
            begin(i)
        }
        now = Date()
        updateDockBadge()
        save()
    }

    /// Stops this Mac's running timer on a task, from the "Timer still running" banner.
    func stopTimer(_ id: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id }), tasks[i].entries.contains(where: { $0.end == nil && $0.isLocal }) else { return }
        closeEntries(at: i, localOnly: true)
        now = Date()
        updateDockBadge()
        save()
    }

    /// Starts the timer of the task at `i`, and offers to count from earlier when there is a gap.
    private func begin(_ i: Int) {
        // Before anything is stopped or started: afterwards there is no gap left to see.
        let earlier = backdateOptions()
        if singleTimer {
            for k in tasks.indices where tasks[k].isRunning { closeEntries(at: k) }
        }
        let entry = TimeEntry(start: Date(), machine: Machine.id)
        tasks[i].entries.append(entry)
        // Starting work on a not-started or done task moves it to the In progress column, if there is one.
        let current = role(of: tasks[i].status)
        if current == .backlog || current == .done,
           let target = columns.first(where: { $0.role == .inProgress }) {
            tasks[i].status = target.id
            tasks[i].noteMove(to: target.id)
            tasks[i].order = nextOrder
        }
        tasks[i].archived = false
        backdateOffer = earlier.isEmpty ? nil
            : BackdateOffer(taskId: tasks[i].id, entryId: entry.id, options: earlier, made: Date())
    }

    /// This Mac's timers: quitting here, or "Stop All" here, does not stop work on another Mac.
    func stopAll() {
        var changed = false
        for i in tasks.indices where tasks[i].entries.contains(where: { $0.end == nil && $0.isLocal }) {
            closeEntries(at: i, localOnly: true)
            changed = true
        }
        if changed { save() }
        updateDockBadge()
    }

    /// Changes when a stretch started or ended. A running stretch stays running; an entry never ends before it starts.
    func updateEntry(task id: UUID, _ entry: TimeEntry) {
        guard let i = tasks.firstIndex(where: { $0.id == id }),
              let j = tasks[i].entries.firstIndex(where: { $0.id == entry.id }) else { return }
        let current = tasks[i].entries[j]
        var updated = current
        let limit = current.end ?? Date()
        updated.start = min(entry.start, limit)
        if current.end != nil, let end = entry.end { updated.end = max(end, updated.start) }
        guard updated != current else { return }
        tasks[i].entries[j] = updated
        now = Date()
        updateDockBadge()
        save()
    }

    /// Adds a finished stretch typed in by hand. It is an entry like the timer's: it counts in
    /// the totals and waits to be logged.
    func addEntry(task id: UUID, _ entry: TimeEntry) {
        guard let i = tasks.firstIndex(where: { $0.id == id }), entry.end != nil else { return }
        tasks[i].entries.append(entry)
        now = Date()
        updateDockBadge()
        save()
    }

    func deleteEntry(task id: UUID, entry entryId: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].entries.removeAll { $0.id == entryId }
        now = Date()
        updateDockBadge()
        save()
    }

    func setNotes(_ id: UUID, _ notes: [TaskNote]) {
        guard let i = tasks.firstIndex(where: { $0.id == id }), tasks[i].noteList != notes else { return }
        tasks[i].noteList = notes
        save()
    }

    func setExplanation(_ id: UUID, _ text: String?) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].explanation = text
        save()
    }

    // MARK: Agent sessions

    /// Records a session that Orca just started, and remembers the repository for the task's project.
    /// `claudeHome` is remembered too when the session ran Claude (nil leaves the project's value alone).
    /// `remember` is false for a code review: somebody else's repository, reviewed once, should not
    /// become the space's own or the one preselected for its next session.
    func addSession(_ session: AgentSession, to id: UUID, repoId: String, claudeHome: String? = nil,
                    githubAccount: String, remember: Bool = true) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].sessions = (tasks[i].sessions ?? []) + [session]
        if remember, let p = projects.firstIndex(where: { $0.id == tasks[i].projectId }) {
            // A repository used for a space's task belongs to that space from then on, in that runner.
            let runner = session.runnerId
            if runner == OrcaRunner.id { projects[p].orcaRepoId = repoId }
            let ids = projects[p].repoIds(on: runner)
            // Last used last: the start sheet preselects it next time.
            projects[p].setRepoIds(ids.filter { $0 != repoId } + [repoId], on: runner)
            // And the repository itself, by name, so every runner and every Mac count it as the space's.
            if let slug = knownRepos.first(where: { $0.runner == runner && $0.id == repoId })?.slug, Repository.isSlug(slug) {
                if repository(slug) == nil { repositories.append(Repository(slug: slug)); repositories.sort { $0.id < $1.id } }
                if !projects[p].lists(slug) { projects[p].repositoryKeys = (projects[p].repositoryKeys ?? []) + [Repository.key(slug)] }
            }
            // Where the repository has its own account or home, what was used here says nothing
            // about the space's, which its other repositories follow.
            let record = knownRepos.first { $0.runner == runner && $0.id == repoId }.flatMap { repository($0.slug) }
            if record?.account == nil { projects[p].githubAccount = githubAccount.isEmpty ? nil : githubAccount }
            if let claudeHome, record.flatMap({ Repository.text(localRepositories[$0.id]?.claudeHome) }) == nil {
                projects[p].claudeHome = claudeHome.isEmpty ? nil : claudeHome
            }
        }
        save()
        Task { await refreshSessionStatuses() }
    }

    /// Asks Orca about every worktree, but only when a task has a session or a space has repositories
    /// whose worktrees could belong to a task.
    /// `force` is the refresh button: it also asks GitHub again about every session without waiting
    /// out the five minutes, and reads Orca's repositories again.
    func refreshSessionStatuses(force: Bool = false) async {
        await refreshSessions(force: force)
        // Otherwise the session loop asks GitHub, a few pull requests at a time.
        if force { await refreshPullRequestStatuses(force: true) }
    }

    private func refreshSessions(force: Bool) async {
        let runners = Runners.all.filter(\.isAvailable)
        guard !runners.isEmpty else { return }
        if force {
            // A background refresh may be half-way; let it finish (a few seconds at most) and then run this one.
            for _ in 0..<50 where refreshingSessions { try? await Task.sleep(for: .milliseconds(100)) }
            pullRequestAsked.removeAll()
            knownReposAt = .distantPast
        }
        guard !refreshingSessions else { return }
        let spaces = projects.filter { $0.hasRepositories || !($0.githubOrg ?? "").isEmpty }
        // With sync on, the repositories are published for the other Macs' start sheets.
        guard !spaces.isEmpty || !queueWaiting.isEmpty || syncEnabled || operatorState.session != nil
                || operatorState.scouts.contains(where: { $0.removed != true })
                || tasks.contains(where: { !$0.archived && !($0.sessions ?? []).isEmpty }) else { return }
        refreshingSessions = true
        defer { refreshingSessions = false }
        var trees: [SessionWorktree] = []
        var answered: Set<String> = []
        for runner in runners {
            guard let list = try? await runner.worktrees() else { continue }
            trees += list
            answered.insert(runner.id)
        }
        if answeredRunners != answered { answeredRunners = answered }
        guard !answered.isEmpty else {
            // No runner answering (closed, not installed): show no status rather than a stale one.
            if sessionStatuses != nil { sessionStatuses = nil }
            return
        }
        // Repositories change rarely; they are needed for organisations and for asking GitHub.
        if Date().timeIntervalSince(knownReposAt) > 300 {
            var repos: [SessionRepo] = []
            for runner in runners where answered.contains(runner.id) {
                // One that fails keeps what it listed last time.
                if let list = try? await runner.repos() { repos += list } else { repos += knownRepos.filter { $0.runner == runner.id } }
            }
            knownRepos = repos
            knownReposAt = Date()
            convertRepositoriesIfNeeded()
            moveVerifyTextIfNeeded()
        }
        link(trees, spaces: spaces)
        await readTranscripts(trees)
        publish(trees)
        if await askGitHub(trees, limit: force ? 40 : 3) { publish(trees) }
        recordPullRequests(trees)
        publishHostState()
    }

    /// Adds the pull requests Orca and the branch lookups report to their tasks' lists. Nothing is
    /// taken off here: a pull request stays after its branch gets another one or its worktree goes.
    private func recordPullRequests(_ trees: [SessionWorktree]) {
        guard let statuses = sessionStatuses else { return }
        let byId = Dictionary(trees.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let slugs = Dictionary(knownRepos.compactMap { repo in repo.slug.map { (repo.id, $0) } },
                               uniquingKeysWith: { first, _ in first })
        var changed = false
        for i in tasks.indices where !tasks[i].archived {
            for session in sessions(of: tasks[i]) {
                guard let id = session.worktreeId, let tree = byId[id], let slug = slugs[tree.repoId] else { continue }
                // Orca's own first, then everything GitHub lists for the branch. The state is
                // nil while Orca's status is about the agent, which hides the pull request's.
                var found: [(number: Int, state: String?, draft: Bool)] = []
                if let status = tree.status.prNumber == nil ? nil : statuses[id], let number = status.prNumber {
                    let state: String?
                    switch status.kind {
                    case .prOpen: state = "open"
                    case .prMerged: state = "merged"
                    case .prClosed: state = "closed"
                    default: state = nil
                    }
                    found.append((number, state, status.prDraft))
                }
                for pr in pullRequests[id] ?? [] where !found.contains(where: { $0.number == pr.number }) {
                    found.append((pr.number, pr.state, pr.draft))
                }
                for item in found {
                    var entry = TaskPullRequest(slug: slug, number: item.number, worktreeId: id, account: session.githubAccount)
                    if let j = tasks[i].pullRequests?.firstIndex(where: { $0.id == entry.id }) {
                        guard let state = item.state, let known = tasks[i].pullRequests?[j], known.state != state else { continue }
                        if known.checkedAt == nil {
                            // GitHub has not answered yet: Orca's word is all there is.
                            tasks[i].pullRequests?[j].state = state
                            tasks[i].pullRequests?[j].draft = item.draft
                            changed = true
                        } else if Date().timeIntervalSince(pullRequestPolled[known.id] ?? .distantPast) > 60 {
                            // Orca saw it change first: GitHub is asked on the next round, not in five minutes.
                            pullRequestPolled[known.id] = nil
                        }
                        continue
                    }
                    entry.state = item.state
                    entry.draft = item.state == nil ? nil : item.draft
                    if let page = entry.url?.absoluteString { entry.feedbackSeenAt = pullRequestFeedbackSeen.removeValue(forKey: page) }
                    tasks[i].pullRequests = (tasks[i].pullRequests ?? []) + [entry]
                    changed = true
                }
            }
        }
        if changed { save() }
    }

    // MARK: Pull requests on GitHub

    /// One pull request to ask GitHub about.
    private struct PullRequestQuestion {
        let id: String
        let slug: String
        let number: Int
        let account: String?
    }

    private func question(_ pr: TaskPullRequest, of task: TaskItem) -> PullRequestQuestion {
        PullRequestQuestion(id: pr.id, slug: pr.slug, number: pr.number,
                            account: pr.account ?? gitHubAccount(project(task.projectId), slug: pr.slug))
    }

    /// Asks GitHub about the pull requests of the tasks on the board, from the saved lists: Orca
    /// need not be running, and a pull request whose worktree is gone is still watched. An open
    /// one at most every five minutes and a few per call; a merged one never again; one closed
    /// without merging once a day, since it can be reopened. `force` is the refresh button: every
    /// one that is not merged, now.
    func refreshPullRequestStatuses(force: Bool = false) async {
        if force {
            pullRequestPolled.removeAll()
            await linkOpenPullRequests(force: true)
        }
        let now = Date()
        var due: [PullRequestQuestion] = []
        for task in tasks where !task.archived {
            for pr in task.pullRequests ?? [] where pr.hidden != true && !due.contains(where: { $0.id == pr.id }) {
                if isDue(pr, force: force, now: now) { due.append(question(pr, of: task)) }
            }
        }
        await askGitHub(about: Array(due.prefix(force ? 40 : 5)))
    }

    private func isDue(_ pr: TaskPullRequest, force: Bool, now: Date) -> Bool {
        if let checked = pr.checkedAt {
            if pr.state == "merged" { return false }
            if pr.state == "closed", !force, now.timeIntervalSince(checked) < 86400 { return false }
        }
        if let asked = pullRequestPolled[pr.id], now.timeIntervalSince(asked) < 300 { return false }
        return true
    }

    /// The same for the Inbox, which also lists what the round above leaves out:
    /// the ones no task lists, and the ones of archived tasks, read until they end. By itself
    /// (`force` is its button) it reads the board's only on the lead Mac, which announces what is
    /// new in them; the others get the answers by sync.
    func refreshAllPullRequests(force: Bool) async {
        if force { pullRequestPolled.removeAll() }
        await linkOpenPullRequests(force: force)
        let now = Date()
        var due: [PullRequestQuestion] = []
        for task in tasks where task.archived || force || isLead {
            for pr in task.pullRequestList where !due.contains(where: { $0.id == pr.id }) {
                if task.archived, pr.state == "closed", pr.checkedAt != nil { continue }
                if isDue(pr, force: force, now: now) { due.append(question(pr, of: task)) }
            }
        }
        for pr in loosePullRequests where !due.contains(where: { $0.id == pr.id }) && isDue(pr, force: force, now: now) {
            due.append(PullRequestQuestion(id: pr.id, slug: pr.slug, number: pr.number, account: pr.account))
        }
        await askGitHub(about: Array(due.prefix(100)))
    }

    /// Searches every GitHub account gh is signed in to for the open pull requests the developer
    /// wrote, and adds each one no task lists yet to the task it names: the ticket's address in
    /// its title or description, or the ticket reference in its branch, title or description.
    /// This is what finds a pull request no session of this app led to. One nothing names, or
    /// that names several tasks alike, is left alone. Every ten minutes at most; `force` is the
    /// refresh button. Returns how many were linked.
    @discardableResult
    func linkOpenPullRequests(force: Bool = false) async -> Int {
        guard !searchingOpenPullRequests,
              force || Date().timeIntervalSince(openPullRequestsSearched) > 600 else { return 0 }
        searchingOpenPullRequests = true
        defer { searchingOpenPullRequests = false }
        openPullRequestsSearched = Date()
        var found: [(pr: GitHub.OpenPullRequest, account: String)] = []
        let accounts = await GitHub.accounts()
        // None means gh is missing or did not answer, not that there are no pull requests.
        guard !accounts.isEmpty else { return 0 }
        var silent: Set<String> = []
        for account in accounts {
            // An account that did not answer is skipped; the next round asks it again.
            guard let open = await GitHub.openPullRequests(account: account) else { silent.insert(account); continue }
            for pr in open where !found.contains(where: { $0.pr.id == pr.id }) {
                found.append((pr, account))
            }
        }
        // By itself only the lead Mac links, or two would add the same one at once; another Mac
        // gets here for its Inbox.
        let linked = isLead || force ? link(found) : 0
        let loose = PullRequestOverview.loose(found: found, known: loosePullRequests, silent: silent, tasks: tasks)
        if loose != loosePullRequests { loosePullRequests = loose }
        return linked
    }

    /// Adds the pull requests to the tasks they name. One a task already lists is skipped, also
    /// when that task is archived or the pull request was taken off its list by hand: either way
    /// someone already decided where it belongs.
    private func link(_ found: [(pr: GitHub.OpenPullRequest, account: String)]) -> Int {
        let listed = Set(tasks.flatMap { $0.pullRequests ?? [] }.map(\.id))
        let open = tasks.filter { !$0.archived }
        var linked = 0
        for (pr, account) in found where !listed.contains(pr.id) {
            guard let id = PullRequestLinks.task(for: pr, among: open, spaces: projects),
                  let i = tasks.firstIndex(where: { $0.id == id }) else { continue }
            var entry = TaskPullRequest(slug: pr.slug, number: pr.number, account: account)
            // Shown at once; `checkedAt` stays nil, so the next round reads the rest from GitHub.
            entry.title = pr.title
            entry.state = "open"
            entry.draft = pr.draft
            entry.createdAt = pr.createdAt
            tasks[i].pullRequests = (tasks[i].pullRequests ?? []) + [entry]
            linked += 1
        }
        if linked > 0 { save() }
        return linked
    }

    /// Reads the pull requests from GitHub, a few at a time, and keeps and announces what they say.
    /// Returns the answers by pull request; one GitHub did not answer about is missing.
    @discardableResult
    private func askGitHub(about due: [PullRequestQuestion]) async -> [String: GitHub.PullRequestReport] {
        guard !due.isEmpty else { return [:] }
        // One at a time; a round under way is over in a few seconds.
        for _ in 0..<100 where pollingPullRequests { try? await Task.sleep(for: .milliseconds(100)) }
        guard !pollingPullRequests else { return [:] }
        pollingPullRequests = true
        defer { pollingPullRequests = false }
        if Date().timeIntervalSince(githubLogins?.at ?? .distantPast) > 3600 {
            githubLogins = (await GitHub.logins(), Date())
        }
        let mine = githubLogins?.logins ?? []
        for item in due { pullRequestPolled[item.id] = Date() }
        var changed = false
        var reports: [String: GitHub.PullRequestReport] = [:]
        await withTaskGroup(of: (String, GitHub.PullRequestReport?).self) { group in
            var next = 0
            func add() {
                guard next < due.count else { return }
                let item = due[next]
                next += 1
                group.addTask {
                    (item.id, await GitHub.pullRequestReport(slug: item.slug, number: item.number, account: item.account, mine: mine))
                }
            }
            for _ in 0..<Self.spaceRefreshWidth { add() }
            for await (id, report) in group {
                // A failed question keeps what was known.
                if let report {
                    reports[id] = report
                    if received(report, for: id) { changed = true }
                }
                add()
            }
        }
        if changed { save() }
        return reports
    }

    /// Asks GitHub about one of a task's pull requests now, however recently it was read: the
    /// user is looking at it (`PullRequestPopover`). Nil when GitHub did not answer.
    func readPullRequest(_ id: String, of taskId: UUID) async -> GitHub.PullRequestReport? {
        guard let task = task(taskId), let pr = task.pullRequestList.first(where: { $0.id == id }) else { return nil }
        return await askGitHub(about: [question(pr, of: task)])[id]
    }

    /// Keeps GitHub's answer on every task that lists the pull request, and announces what is new
    /// in it once. Returns whether any task lists it.
    private func received(_ report: GitHub.PullRequestReport, for id: String) -> Bool {
        var said = false
        for i in tasks.indices {
            guard let j = tasks[i].pullRequests?.firstIndex(where: { $0.id == id }),
                  let old = tasks[i].pullRequests?[j] else { continue }
            var pr = old
            pr.take(report)
            if let page = pr.url {
                pullRequestFeedback[page] = report.feedback
                pullRequestDetails[page] = report.detail
            }
            noticePullRequest(report, old: old, new: &pr, task: tasks[i], announce: !said && !tasks[i].archived)
            said = true
            tasks[i].pullRequests?[j] = pr
        }
        // One no task lists is only shown, so nothing is announced or saved.
        if let i = loosePullRequests.firstIndex(where: { $0.id == id }) { loosePullRequests[i].take(report) }
        return said
    }

    /// The pull request a card shows: the newest one.
    func headlinePullRequest(of task: TaskItem) -> TaskPullRequest? { task.headlinePullRequest }

    /// Adds a pull request to a task by its address on GitHub, and asks GitHub about it. False
    /// when the text is not a pull request's address.
    @discardableResult
    func addPullRequest(link: String, to taskId: UUID) -> Bool {
        guard let parsed = CodeReview.pullRequest(link), let i = tasks.firstIndex(where: { $0.id == taskId }) else { return false }
        let entry = TaskPullRequest(slug: parsed.slug, number: parsed.number)
        if let j = tasks[i].pullRequests?.firstIndex(where: { $0.id == entry.id }) {
            tasks[i].pullRequests?[j].hidden = nil
        } else {
            tasks[i].pullRequests = (tasks[i].pullRequests ?? []) + [entry]
        }
        save()
        let ask = question(entry, of: tasks[i])
        Task { await askGitHub(about: [ask]) }
        return true
    }

    /// Takes a pull request off a task's list. It is kept, hidden, so that Orca reporting it
    /// again does not bring it back.
    func forgetPullRequest(_ id: String, from taskId: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == taskId }),
              let j = tasks[i].pullRequests?.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].pullRequests?[j].hidden = true
        save()
    }

    /// Reviews and comments on a session's open pull request, as last read from GitHub.
    func feedback(of session: AgentSession) -> GitHub.PullRequestFeedback? {
        status(of: session)?.prURL.flatMap { pullRequestFeedback[$0] }
    }

    /// Matches worktrees created in Orca to tasks: same space, and the ticket reference in the name or branch.
    private func link(_ trees: [SessionWorktree], spaces: [Project]) {
        // The operator's and its scouts' checkouts are not a task's work, whatever they are named.
        let saved = Set(tasks.flatMap { $0.sessions ?? [] }.compactMap(\.worktreeId)).union(operatorWorktreeIds)
        let known = Dictionary(linkedSessions.values.flatMap { $0 }.compactMap { s in s.worktreeId.map { ($0, s.id) } },
                               uniquingKeysWith: { first, _ in first })
        var fresh: [UUID: [AgentSession]] = [:]
        for space in spaces {
            let owned = Set(knownRepos.filter(space.owns).map { "\($0.runner) \($0.id)" })
            // The main checkout is the repository itself, not work on one ticket.
            let candidates = trees.filter { tree in
                (space.repoIds(on: tree.runner).contains(tree.repoId) || owned.contains("\(tree.runner) \(tree.repoId)"))
                    && !tree.isMain && !saved.contains(tree.id)
            }
            guard !candidates.isEmpty else { continue }
            // Archived tasks too: their worktrees are the ones left to clean up.
            for task in tasks where task.projectId == space.id && !task.ref.isEmpty {
                let found = candidates
                    .filter { Sessions.mentions(task.ref, in: $0.name) || Sessions.mentions(task.ref, in: $0.branch) }
                    .sorted { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }
                    .map { tree in
                        // The same id as last time, so the views do not rebuild their rows every refresh.
                        AgentSession(id: known[tree.id] ?? UUID(), worktreeId: tree.id, path: tree.path,
                                     name: tree.name, repoName: tree.repoName, agent: "",
                                     startedAt: tree.createdAt ?? .distantPast, runner: tree.runner)
                    }
                if !found.isEmpty { fresh[task.id] = found }
            }
        }
        if linkedSessions != fresh { linkedSessions = fresh }
    }

    /// Reads what the agent last said from Claude Code's transcript, for the sessions of tasks
    /// that stopped: Orca knows the answer only of agents its own launcher started. Read even
    /// when Orca has the answer: only the transcript says what the agent is waiting for, a
    /// question or something it left running. A file that has not changed is not read again.
    private func readTranscripts(_ trees: [SessionWorktree]) async {
        let sessions = tasks.filter { !$0.archived }.flatMap(sessions(of:))
        let mine = Set(sessions.compactMap(\.worktreeId))
        let homes = SessionTranscript.homes(Array(Set(sessions.compactMap(\.claudeHome))).sorted())
        var fresh: [String: SessionTranscript.Last] = [:]
        for tree in trees where mine.contains(tree.id) && tree.status.kind != .working {
            fresh[tree.id] = await SessionTranscript.last(worktree: tree.path, homes: homes)
        }
        transcripts = fresh
    }

    /// Turns Orca's answer into the statuses the views read, with GitHub's pull request where Orca has none.
    private func publish(_ trees: [SessionWorktree]) {
        var fresh: [String: SessionStatus] = [:]
        let slugs = Dictionary(knownRepos.compactMap { repo in repo.slug.map { (repo.id, $0) } },
                               uniquingKeysWith: { first, _ in first })
        for tree in trees {
            var status = tree.status
            if let last = transcripts[tree.id] {
                // Orca's own answer wins where it has one: it is tied to the agent's terminal,
                // while the transcript is found by folder.
                if (status.lastMessage ?? "").isEmpty { status.lastMessage = last.message }
                if status.kind == .yourTurn { status.ask = last.ask }
                status.running = last.running
            }
            if status.prNumber == nil, let pr = GitHub.current(pullRequests[tree.id] ?? []) {
                status.prNumber = pr.number
                status.prDraft = pr.draft && pr.state == "open"
                if status.kind == .idle {
                    status.kind = pr.state == "open" ? .prOpen : pr.state == "merged" ? .prMerged : .prClosed
                }
            }
            if let number = status.prNumber, let slug = slugs[tree.repoId] {
                status.prURL = URL(string: "https://github.com/\(slug)/pull/\(number)")
            }
            fresh[tree.id] = status
        }
        if sessionStatuses != fresh { sessionStatuses = fresh }
    }

    /// Asks GitHub for the pull requests of the sessions' branches, as the space's GitHub account:
    /// Orca reports one per worktree at most, and for some none. A few per background refresh;
    /// each at most every five minutes while it has none or an open one, otherwise every hour. Returns whether anything changed.
    private func askGitHub(_ trees: [SessionWorktree], limit: Int) async -> Bool {
        let byId = Dictionary(trees.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let slugs = Dictionary(knownRepos.compactMap { repo in repo.slug.map { (repo.id, $0) } },
                               uniquingKeysWith: { first, _ in first })
        var due: [(tree: SessionWorktree, slug: String, account: String?)] = []
        for task in tasks where !task.archived {
            for session in sessions(of: task) {
                guard let id = session.worktreeId, let tree = byId[id], !tree.branch.isEmpty,
                      tree.status.kind != .working, let slug = slugs[tree.repoId] else { continue }
                // Where Orca reports one, or the one found has ended, the answer is only wanted
                // for the task's list: the branch's earlier pull requests, or a new one after a merge.
                let ended = GitHub.current(pullRequests[id] ?? []).map { $0.state != "open" } ?? false
                let rarely = ended || tree.status.prNumber != nil
                if let asked = pullRequestAsked[id], Date().timeIntervalSince(asked) < (rarely ? 3600 : 300) { continue }
                if due.contains(where: { $0.tree.id == id }) { continue }
                due.append((tree, slug, session.githubAccount ?? gitHubAccount(project(task.projectId), slug: slug)))
            }
        }
        var changed = false
        for item in due.prefix(limit) {
            pullRequestAsked[item.tree.id] = Date()
            // A failed question keeps what was known; only a real answer replaces it.
            guard let answer = await GitHub.pullRequests(slug: item.slug, branch: item.tree.branch, account: item.account) else { continue }
            if pullRequests[item.tree.id] ?? [] != answer || pullRequests[item.tree.id] == nil {
                pullRequests[item.tree.id] = answer
                changed = true
            }
        }
        return changed
    }

    /// A task's sessions: those started here, then worktrees created in Orca that carry its reference.
    func sessions(of task: TaskItem) -> [AgentSession] {
        (task.sessions ?? []) + (linkedSessions[task.id] ?? []) + remoteSessions(of: task)
    }

    /// The task's sessions on the user's other Macs, as they published them.
    func remoteSessions(of task: TaskItem) -> [AgentSession] {
        hosts.sorted { $0.key < $1.key }.flatMap { host, state in
            (state.sessions[task.id.uuidString] ?? []).map { $0.session(host: host) }
        }
    }

    /// The runner a space's new sessions start in: the space's own choice, else the app's.
    func runner(for project: Project?) -> any SessionRunner {
        Runners.resolve(project?.sessionRunner ?? sessionRunner)
    }

    /// The agent a new session starts with, among those the runner can start: the repository's own
    /// choice, else the space's, else the app's, else the runner's first.
    func agent(for project: Project?, runner: any SessionRunner, slug: String? = nil) -> AgentKind {
        let wanted = launchSettings(project, slug: slug).agent ?? sessionAgent
        return runner.agents.first { $0.id == wanted } ?? runner.agents.first ?? .claude
    }

    /// The live status of a session; nil when its runner did not answer or the session has no worktree id.
    func status(of session: AgentSession) -> SessionStatus? {
        if session.isRemote, let host = session.host {
            return hosts[host]?.sessions.values.lazy.flatMap { $0 }.first { $0.id == session.id }?.status
        }
        guard let all = sessionStatuses, let id = session.worktreeId,
              answeredRunners.contains(session.runnerId) else { return nil }
        return all[id] ?? .gone
    }

    /// The session a card should show: one that waits for the user first, then one that is working,
    /// then one that waits on its own work, otherwise the newest.
    func headlineSession(of task: TaskItem) -> AgentSession? {
        let sessions = sessions(of: task)
        return sessions.last { status(of: $0)?.kind == .yourTurn }
            ?? sessions.last { status(of: $0)?.kind == .working }
            ?? sessions.last { status(of: $0)?.kind == .monitoring }
            ?? sessions.last
    }

    /// The task's worktrees that can be removed now: Orca answered, the worktree is still there,
    /// and no agent is working in it or waiting there on something it left running.
    func removableSessions(of task: TaskItem) -> [AgentSession] {
        sessions(of: task).filter { session in
            guard let id = session.worktreeId, let runner = Runners.of(session),
                  runner.capabilities.contains(.removeWorktree), runner.canRemove(worktreeId: id),
                  let kind = status(of: session)?.kind else { return false }
            return kind != .gone && kind != .working && kind != .monitoring
        }
    }

    /// Worktrees left behind by archived tasks. One that a task still on the board also points
    /// to (the same ticket brought back) is that task's work, so it is left alone.
    var archivedWorktrees: [TaskWorktree] {
        let inUse = Set(tasks.filter { !$0.archived }.flatMap(sessions(of:)).compactMap(\.worktreeId))
        var seen = Set<String>()
        return tasks.filter(\.archived).flatMap { task in
            removableSessions(of: task).compactMap { session -> TaskWorktree? in
                guard let id = session.worktreeId, !inUse.contains(id), seen.insert(id).inserted else { return nil }
                return TaskWorktree(taskId: task.id, session: session)
            }
        }
    }

    /// Removes worktrees in Orca one by one and forgets them here. Returns the ones Orca refused,
    /// usually because of uncommitted changes, with its reason.
    func removeWorktrees(_ items: [TaskWorktree], force: Bool = false) async -> [(item: TaskWorktree, reason: String)] {
        var failures: [(item: TaskWorktree, reason: String)] = []
        for item in items {
            guard let id = item.session.worktreeId, !removingWorktrees.contains(id) else { continue }
            removingWorktrees.insert(id)
            defer { removingWorktrees.remove(id) }
            do {
                guard let runner = Runners.of(item.session) else { continue }
                try await runner.removeWorktree(id: id, force: force)
                if let i = tasks.firstIndex(where: { $0.id == item.taskId }) {
                    tasks[i].sessions?.removeAll { $0.worktreeId == id }
                }
                linkedSessions[item.taskId]?.removeAll { $0.worktreeId == id }
                sessionStatuses?[id] = nil
            } catch {
                failures.append((item, error.localizedDescription))
            }
        }
        save()
        await refreshSessionStatuses(force: true)
        return failures
    }

    /// Forgets a session here. The worktree and its branch stay in the runner.
    /// Whether a session can be stopped from here: this Mac's own, in a runner that stops
    /// sessions, with an agent working in it or waiting on something it left running.
    func canStop(_ session: AgentSession) -> Bool {
        guard session.worktreeId != nil, let runner = Runners.of(session), runner.capabilities.contains(.stop) else { return false }
        return status(of: session)?.isBusy == true
    }

    /// Stops a session's agent and reads the statuses again, so the row can offer to remove it.
    /// Returns the runner's reason when it refused.
    func stop(_ session: AgentSession) async -> String? {
        guard let runner = Runners.of(session) else { return "This session runs on another Mac." }
        do {
            try await runner.stop(session)
        } catch {
            return error.localizedDescription
        }
        await refreshSessionStatuses(force: true)
        return nil
    }

    func removeSession(_ sessionId: UUID, from id: UUID) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].sessions?.removeAll { $0.id == sessionId }
        save()
    }

    // MARK: Tracker status

    /// Sets the task's own due date; nil goes back to the tracker's, if it has one.
    func setDue(_ id: UUID, _ date: Date?) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].dueDate = date.map { Calendar.current.startOfDay(for: $0) }
        save()
    }

    /// Records what the tracker says about a ticket: its status and who it is assigned to.
    func setRemote(_ id: UUID, from detail: TicketDetail) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        var changed = false
        if let status = detail.status, !status.isEmpty, tasks[i].remoteStatus != status {
            tasks[i].remoteStatus = status
            changed = true
        }
        if let type = detail.kindLabel, !type.isEmpty, tasks[i].remoteType != type {
            tasks[i].remoteType = type
            changed = true
        }
        if detail.tracksEstimate, tasks[i].estimateGap != detail.estimateGap {
            tasks[i].estimateGap = detail.estimateGap
            changed = true
        }
        if tasks[i].remoteDue != Due.day(detail.dueDay) {
            tasks[i].remoteDue = Due.day(detail.dueDay)
            changed = true
        }
        // A successful fetch with no assignee means the ticket is unassigned now.
        if tasks[i].remoteAssignee != detail.assignee {
            tasks[i].remoteAssignee = detail.assignee
            changed = true
        }
        if changed { save() }
    }

    /// Re-reads the tracker status of every task on the board, one request at a time.
    /// The refresh button: sessions and pull requests alongside the tickets, so one click brings
    /// everything up to date.
    func refreshEverything() async {
        async let sessions: Void = refreshSessionStatuses(force: true)
        async let reviews: Void = refreshReviewRequests()
        await refreshRemoteStatuses()
        await sessions
        await reviews
    }

    func refreshRemoteStatuses() async {
        guard !refreshingStatuses else { return }
        refreshingStatuses = true
        var read: [(task: TaskItem, detail: TicketDetail)] = []
        let targets = tasks.filter { !$0.archived && TicketFetcher.canFetch(project: project($0.projectId), task: $0) }
        for task in targets {
            guard let project = project(task.projectId) else { continue }
            // A ticket that fails (no credentials, offline, deleted) just keeps its last known status.
            if let detail = try? await TicketFetcher.fetch(project: project, ref: task.ref, url: task.url) {
                received(detail, for: task.id)
                read.append((task, detail))
            }
        }
        // Before looking for comments, which may wait for a sync: the tickets are up to date now.
        refreshingStatuses = false
        await noticeTicketComments(read)
    }

    /// A ticket read from its tracker: its status goes on the card, and the whole ticket into the
    /// cache, so the details, the goal report and the standup have its latest description and
    /// comments without another request. The cached edit choices stay: this read does not fetch them.
    func received(_ detail: TicketDetail, for id: UUID) {
        TicketCache.save(.init(detail: detail, options: TicketCache.load(id)?.options), for: id)
        setRemote(id, from: detail)
    }

    /// How many tickets a space refresh reads at once: quicker than one by one, without a burst
    /// a tracker could take for abuse.
    private static let spaceRefreshWidth = 4

    /// Reads every open ticket of a space again, with the agents' state and the tickets assigned
    /// in that tracker, so a standup is written from what the trackers say now. Returns how many
    /// tickets could not be read; those keep their last saved copy.
    func refreshSpace(_ spaceId: UUID) async -> (failed: Int, total: Int) {
        guard let space = project(spaceId) else { return (0, 0) }
        let targets = tasks.filter { $0.projectId == spaceId && !$0.archived && TicketFetcher.canFetch(project: space, task: $0) }
        // The pull requests are known only once the sessions are.
        async let sessions: Void = { await self.refreshSessionStatuses(force: true); await self.refreshPullRequests(space: space) }()
        async let assigned: Void = refreshAssigned(space: space)
        @Sendable func read(_ task: TaskItem) async -> (UUID, TicketDetail?) {
            (task.id, try? await TicketFetcher.fetch(project: space, ref: task.ref, url: task.url))
        }
        var failed = 0
        await withTaskGroup(of: (UUID, TicketDetail?).self) { group in
            var next = 0
            for task in targets.prefix(Self.spaceRefreshWidth) { group.addTask { await read(task) } }
            next = min(Self.spaceRefreshWidth, targets.count)
            for await (id, detail) in group {
                if let detail { received(detail, for: id) } else { failed += 1 }
                if next < targets.count {
                    let task = targets[next]
                    next += 1
                    group.addTask { await read(task) }
                }
            }
        }
        _ = await (sessions, assigned)
        return (failed, targets.count)
    }

    /// The pull request of an agent session, as last read from GitHub.
    func pullRequest(of session: AgentSession) -> GitHub.PullRequestDetail? {
        guard let page = status(of: session)?.prURL else { return nil }
        if let read = pullRequestDetails[page] { return read }
        // Not read since launch: what was saved says the same, less the description.
        guard let saved = tasks.lazy.compactMap({ $0.pullRequests?.first { $0.url == page && $0.checkedAt != nil } }).first,
              let state = saved.state else { return nil }
        return GitHub.PullRequestDetail(number: saved.number, title: saved.title ?? "", body: "", state: state,
                                      draft: saved.draft ?? false, createdAt: saved.createdAt,
                                      mergedAt: saved.mergedAt, closedAt: saved.closedAt)
    }

    /// Reads a space's pull requests from GitHub for a standup: the open ones, and the ones that
    /// ended lately and were not read since launch, for their descriptions.
    func refreshPullRequests(space: Project) async {
        let now = Date()
        var due: [PullRequestQuestion] = []
        for task in tasks where task.projectId == space.id {
            for pr in task.pullRequests ?? [] where pr.hidden != true && !due.contains(where: { $0.id == pr.id }) {
                if let page = pr.url, let known = pullRequestDetails[page], known.state != "open" { continue }
                // An end long before any standup's period: the saved dates say all there is to say.
                if pr.checkedAt != nil, !pr.isOpen, now.timeIntervalSince(pr.mergedAt ?? pr.closedAt ?? .distantPast) > 14 * 86400 { continue }
                if let asked = pullRequestPolled[pr.id], now.timeIntervalSince(asked) < 60 { continue }
                due.append(question(pr, of: task))
            }
        }
        await askGitHub(about: due)
    }

    /// Redmine tasks with tracked time that was not sent yet, most pending time first.
    var pendingLogTasks: [TaskItem] {
        tasks.filter { task in
            task.unloggedSeconds > 0 && Int(task.ref) != nil && project(task.projectId)?.kind == .redmine
        }
        .sorted { $0.unloggedSeconds > $1.unloggedSeconds }
    }

    func markLogged(task id: UUID, entries ids: Set<UUID>) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        let stamp = Date()
        for j in tasks[i].entries.indices where ids.contains(tasks[i].entries[j].id) {
            tasks[i].entries[j].loggedAt = stamp
        }
        save()
    }

    /// Time tracked today, for every project or only the given one.
    func trackedToday(now: Date, project: UUID? = nil) -> TimeInterval {
        let dayStart = Calendar.current.startOfDay(for: now)
        return tracked(in: DateInterval(start: dayStart, end: max(now, dayStart)), now: now, project: project)
    }

    /// Time tracked inside a period, for every space or only the given one. Archived tasks count:
    /// the time was still spent.
    func tracked(in period: DateInterval, now: Date, project: UUID? = nil) -> TimeInterval {
        tasks.reduce(0) { sum, task in
            project == nil || task.projectId == project ? sum + task.tracked(in: period, now: now) : sum
        }
    }
}
