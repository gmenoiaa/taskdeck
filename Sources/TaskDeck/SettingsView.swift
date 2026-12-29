import SwiftUI
import AppKit

/// App-wide settings (TaskDeck → Settings…, ⌘,): general options, timers, notifications, board columns, spaces, agents, reviews and AI.
struct SettingsView: View {
    @AppStorage("settingsTab") private var tab = "projects"

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings()
                .settingsPage()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag("general")
            TimerSettings()
                .settingsPage()
                .tabItem { Label("Timers", systemImage: "timer") }
                .tag("timers")
            NotificationSettingsTab()
                .settingsPage()
                .tabItem { Label("Notifications", systemImage: "bell") }
                .tag("notifications")
            BoardSettings()
                .settingsPage()
                .tabItem { Label("Board", systemImage: "rectangle.split.3x1") }
                .tag("board")
            ProjectsView()
                .frame(width: 560, height: 420)
                .settingsPage()
                .tabItem { Label("Spaces", systemImage: "folder") }
                .tag("projects")
            AgentSettings()
                .settingsPage()
                .tabItem { Label("Agents", systemImage: "terminal") }
                .tag("agents")
            ReviewSettings()
                .settingsPage()
                .tabItem { Label("Review", systemImage: "checklist") }
                .tag("review")
            AISettings()
                .settingsPage()
                .tabItem { Label("AI", systemImage: "sparkles") }
                .tag("ai")
            SyncSettings()
                .settingsPage()
                .tabItem { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }
                .tag("sync")
        }
    }
}

extension View {
    /// A Settings tab sizes the window to its content, so a long one grew past the bottom of the
    /// screen with no way to reach its last sections. Capped at what the screen leaves, the
    /// tab's form scrolls instead.
    func settingsPage() -> some View {
        // Asked for its ideal height (fixedSize), the frame gives the content's own height up to
        // the cap: a short tab keeps a short window, a long one stops at the cap.
        frame(maxHeight: SettingsView.maxPageHeight)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension SettingsView {
    /// Tall enough for most tabs whole, never more than the screen minus the window's title and tabs.
    static var maxPageHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        return max(360, min(680, screen - 160))
    }
}

/// The board's columns: rename, reorder, add, delete, and say what each one means.
private struct BoardSettings: View {
    @Environment(AppStore.self) private var store
    @State private var deleting: BoardColumn?

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 0) {
            List {
                ForEach($store.columns) { $column in
                    HStack(spacing: 10) {
                        Image(systemName: "line.3.horizontal")
                            .foregroundStyle(.tertiary)
                            .help("Drag to reorder")
                        TextField("Name", text: $column.name)
                            .textFieldStyle(.roundedBorder)
                        Picker("Meaning", selection: $column.role) {
                            ForEach(ColumnRole.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 140)
                        .help(column.role.hint)
                        Text("\(store.taskCount(in: column.id))")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 28, alignment: .trailing)
                            .help("Tasks in this column, archived ones included")
                        Button(role: .destructive) {
                            if store.taskCount(in: column.id) == 0 {
                                store.deleteColumn(column.id)
                            } else {
                                deleting = column
                            }
                        } label: { Image(systemName: "trash") }
                        .disabled(store.columns.count <= 1)
                        .help(store.columns.count <= 1 ? "The board needs at least one column" : "Delete this column")
                    }
                    .padding(.vertical, 2)
                }
                .onMove { store.columns.move(fromOffsets: $0, toOffset: $1) }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(ColumnRole.allCases) { role in
                        (Text(role.label).fontWeight(.semibold) + Text(" — \(role.hint)"))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack {
                    Spacer()
                    Button { store.addColumn() } label: { Label("Add column", systemImage: "plus") }
                }
            }
            .padding(14)
        }
        .frame(width: 560, height: 460)
        .onChange(of: store.columns) { store.save() }
        .confirmationDialog(
            "Delete column “\(deleting?.displayName ?? "")”?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
        ) {
            Button("Delete column", role: .destructive) {
                if let deleting { store.deleteColumn(deleting.id) }
                deleting = nil
            }
        } message: {
            Text("Its \(deleting.map { store.taskCount(in: $0.id) } ?? 0) tasks are kept and moved to another column.")
        }
    }
}

/// What is about this Mac and the app itself. Nothing here is saved in the data file.
private struct GeneralSettings: View {
    var body: some View {
        Form {
            KeepAwakeSection()
            UpdateSection()
            Section("Data") {
                LabeledContent("Tasks and tracked time") {
                    Button("Show data file in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([AppStore.dataURL])
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// How timers behave, and the reminder about working with none running.
private struct TimerSettings: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Timers") {
                Toggle("Only one timer at a time", isOn: $store.singleTimer)
                Toggle("Start the timer when a card moves to In progress", isOn: $store.notify.autoStartInProgress)
                Text("Not when the card comes from the agents' column: that was the agent's work, not yours starting.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Tickets") {
                Toggle("Ask to change the ticket's status when a card moves to another column", isOn: $store.notify.askStatusOnMove)
                Text("The question shows at the bottom of the board with the status that fits the column best, and changes nothing until you answer. The status you pick is offered the next time a card of that space goes to that column.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Forgotten timer") {
                Toggle("Remind me when I work with no timer", isOn: $store.notify.noTimer)
                if store.notify.noTimer {
                    Picker("After", selection: $store.notify.noTimerMinutes) {
                        ForEach([5, 10, 15, 20, 30], id: \.self) { Text("\($0) minutes at the Mac").tag($0) }
                    }
                    // One row for the two ends of the day.
                    LabeledContent("Working hours") {
                        HStack(spacing: 6) {
                            Picker("From", selection: $store.notify.workFrom) {
                                ForEach(5..<13, id: \.self) { Text("\($0):00").tag($0) }
                            }
                            Text("to").foregroundStyle(.secondary)
                            Picker("Until", selection: $store.notify.workTo) {
                                ForEach(13..<24, id: \.self) { Text("\($0):00").tag($0) }
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    Toggle("Also at weekends", isOn: $store.notify.noTimerWeekends)
                }
                Text("A notification, and a marked clock in the menu bar, when you have been using the Mac that long with nothing tracked. Five minutes without touching it, a locked screen or sleep count as being away. Also when you answer a session and its task has no timer running, at most every half hour for a task.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: store.singleTimer) { store.save() }
        .onChange(of: store.notify) { store.save() }
    }
}

/// A channel besides this Mac's banners: on or off, its keys, the kinds it gets, and a test of its own.
private struct ChannelSection: View {
    let channel: any NotificationChannel
    @Binding var settings: ChannelSettings
    @State private var user = ""
    @State private var token = ""
    @State private var botToken = ""
    @State private var testing = false
    @State private var result: (ok: Bool, text: String)?

    var body: some View {
        Section(channel.label) {
            Toggle("Send notifications to \(channel.label)", isOn: $settings.enabled)
            if channel.id == PushoverChannel.id {
                SecureField("User key", text: $user, prompt: Text("From pushover.net, top of the page"))
                    .onChange(of: user) { _, value in Keychain.set(value.trimmingCharacters(in: .whitespaces), account: PushoverChannel.userAccount) }
                SecureField("Application token", text: $token, prompt: Text("From an application made at pushover.net/apps"))
                    .onChange(of: token) { _, value in Keychain.set(value.trimmingCharacters(in: .whitespaces), account: PushoverChannel.tokenAccount) }
                Text("Install the Pushover app on the phone and sign in to the same account. Both keys are stored in the macOS Keychain, not in the data file.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if channel.id == TelegramChannel.id {
                TelegramSetup(token: $botToken)
            }
            if settings.enabled {
                ForEach(Notice.Kind.choosable) { kind in
                    Toggle(kind.label, isOn: Binding(
                        get: { settings.kinds.contains(kind.rawValue) },
                        set: { on in
                            settings.kinds.removeAll { $0 == kind.rawValue }
                            if on { settings.kinds.append(kind.rawValue) }
                        }))
                }
                Text("Only what is also turned on above is sent; these choose which of those go to \(channel.label) too. They are sent only while TaskDeck is running on this Mac and the Mac is awake.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Only when I am away from this Mac", isOn: Binding(
                    get: { settings.awayOnly }, set: { settings.onlyWhenAway = $0 ? true : nil }))
                if settings.awayOnly {
                    Picker("Away after", selection: Binding(
                        get: { settings.idleMinutes }, set: { settings.awayMinutes = $0 })) {
                        ForEach([2, 5, 10, 15, 30], id: \.self) { Text("\($0) minutes without using it").tag($0) }
                    }
                    Text("Away means the screen is locked or off, or no key was pressed and the pointer did not move for that long. While you are at the Mac, only the banner here shows. A Mac that is asleep sends nothing.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(channel.privacyNote).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Send a test to \(channel.label)") { Task { await test() } }
                    .disabled(testing || !configured)
                if testing { ProgressView().controlSize(.small) }
                if let result {
                    Label(result.text, systemImage: result.ok ? "checkmark.circle" : "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(result.ok ? Color.green : Color.red)
                        .lineLimit(2)
                }
            }
        }
        .onAppear {
            if channel.id == PushoverChannel.id {
                user = Keychain.get(account: PushoverChannel.userAccount) ?? ""
                token = Keychain.get(account: PushoverChannel.tokenAccount) ?? ""
            }
            if channel.id == TelegramChannel.id { botToken = TelegramChannel.token ?? "" }
        }
    }

    /// From the fields as typed: the Keychain is written in `onChange`, after the view has already
    /// been redrawn for the keystroke, so asking it here would lag one keystroke behind.
    private var configured: Bool {
        if channel.id == TelegramChannel.id {
            return !botToken.trimmingCharacters(in: .whitespaces).isEmpty && TelegramBot.shared.chat != nil
        }
        guard channel.id == PushoverChannel.id else { return channel.isConfigured }
        return !user.trimmingCharacters(in: .whitespaces).isEmpty && !token.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Straight to the channel, whether it is on or not, so the keys can be checked before turning it on.
    private func test() async {
        testing = true
        defer { testing = false }
        do {
            try await channel.deliver(Notice(kind: .test, title: "TaskDeck", body: "Notifications reach \(channel.label)."))
            result = (true, "Sent.")
        } catch {
            result = (false, error.localizedDescription)
        }
    }
}

/// The bot's token and the chat it talks to. The chat is connected by sending the bot a code
/// shown here, so a stranger who finds the bot cannot connect theirs.
private struct TelegramSetup: View {
    @Binding var token: String
    @AppStorage(TelegramRemote.key) private var remote = TelegramRemote.Level.off.rawValue
    private var bot: TelegramBot { TelegramBot.shared }

    var body: some View {
        SecureField("Bot token", text: $token, prompt: Text("From @BotFather in Telegram, after /newbot"))
            .onChange(of: token) { _, value in bot.setToken(value) }
        LabeledContent("Chat") {
            if bot.chat != nil {
                HStack {
                    Text(bot.isGroup ? "A group" : "Private chat").foregroundStyle(.secondary)
                    Button("Disconnect") { bot.disconnect() }
                }
            } else if let chat = bot.pairingLink(group: false), let group = bot.pairingLink(group: true) {
                HStack {
                    Link("Private Chat", destination: chat)
                    Link("Add to a Group", destination: group)
                    Button("Cancel") { bot.cancelPairing() }
                }
            } else {
                Button("Connect…") { Task { await bot.startPairing() } }
                    .disabled(token.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        if bot.chat == nil, let code = bot.pairingCode, let until = bot.pairingUntil {
            Text("Open a link on the phone. Private Chat opens the bot: press Start. Add to a Group lets you pick a group, or make one, and adds the bot there; for both Macs in one group, connect each Mac's bot to the same group. Or send the bot /start \(code). The code works until \(until.formatted(date: .omitted, time: .shortened)).")
                .font(.caption).foregroundStyle(.secondary)
        }
        if let problem = bot.problem {
            Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red)
        }
        Picker("Remote control", selection: $remote) {
            ForEach(TelegramRemote.Level.allCases) { Text($0.label).tag($0.rawValue) }
        }
        .onChange(of: remote) { bot.levelChanged() }
        Text(remoteNote).font(.caption).foregroundStyle(.secondary)
        Text("Make a bot with @BotFather (/newbot), paste its token, then connect the chat. Reply to a session's notification to answer it, press a notification's buttons, or send /waiting; besides what Remote control allows above, nothing else sent to the bot is acted on, and in a group only what you send counts. Each Mac needs a bot of its own: two Macs cannot read one bot, but both bots can be in one group, and a reply goes to the Mac whose message it answers. In a group, /waiting@ with the bot's name asks one Mac. Leave the bot's group privacy on in @BotFather, as it starts. Notices about shared things (reminders, pull requests, assigned tickets) come from the Mac you used last, so set up each Mac you want to hear from. The token is kept in this Mac's Keychain and is never shared with your other Macs.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

extension TelegramSetup {
    /// What the chosen level lets the chat do, and what it never does.
    fileprivate var remoteNote: String {
        let never = " Whatever is chosen, nothing sent from Telegram runs a command, merges, writes to a ticket or to GitHub, or answers an agent's permission or question with choices. What was done from Telegram is listed in the Inbox. This Mac only."
        switch TelegramRemote.Level(rawValue: remote) ?? .off {
        case .off:
            return "Off: the chat only answers notifications and takes /waiting." + never
        case .read:
            return "The chat can also list the board and this Mac's sessions (/tasks, /task, /sessions, /status), read a session's whole last answer, and write to any session here that is waiting for a message. Those lists and answers go to Telegram's servers." + never
        case .work:
            return "As Read and reply, and the chat can also put a not-started task in the agents' queue (a session then starts with nobody at the Mac), choose its repository, stop a working Claude Code session, and move a task to another column without asking about the ticket. Each of these is confirmed with a second button. Anyone who gets into your Telegram account can do the same." + never
        }
    }
}

/// One kind of pull request or ticket news: whether its session is told by itself, and in which words.
private struct AskSetting: View {
    @Environment(AppStore.self) private var store
    /// Its name in `NotificationSettings.askMessages`, and the text sent when there is none there.
    let name: String
    let template: String
    let label: String
    @Binding var isOn: Bool

    init(name: String, template: String, label: String, isOn: Binding<Bool>) {
        self.name = name
        self.template = template
        self.label = label
        _isOn = isOn
    }

    init(ask: PullRequestAsk, label: String, isOn: Binding<Bool>) {
        self.init(name: ask.rawValue, template: ask.template, label: label, isOn: isOn)
    }

    var body: some View {
        Toggle(label, isOn: $isOn)
        TextField("Message", text: Binding(
            get: { store.notify.askMessages[name] ?? "" },
            set: { store.notify.askMessages[name] = $0.isEmpty ? nil : $0 }),
            prompt: Text(template), axis: .vertical)
            .lineLimit(1...4)
            .labelsHidden()
    }
}

private struct NotificationSettingsTab: View {
    @Environment(AppStore.self) private var store
    @State private var sent: [Notifier.Sent] = []
    @State private var blocked: String?

    var body: some View {
        @Bindable var store = store
        Form {
            if let blocked {
                Section {
                    Label(blocked, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Button("Open Notification Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
            Section("Sound") {
                Picker("Sound", selection: $store.notify.sound) {
                    Text("macOS default").tag("")
                    Text("None").tag("none")
                    if !Notifier.sounds.isEmpty { Divider() }
                    ForEach(Notifier.sounds, id: \.self) { Text($0).tag($0) }
                }
                // Heard while choosing, so picking one does not need a test notification.
                .onChange(of: store.notify.sound) { _, name in
                    if !name.isEmpty, name != "none" { NSSound(named: name)?.play() }
                }
                Text("Used by every notification from TaskDeck. Focus and the settings in System Settings → Notifications still decide whether it plays.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Tickets and agents") {
                Toggle("Ticket assigned to me", isOn: $store.notify.assigned)
                    .help("Checked every 15 minutes while the app is open. Tickets you ignored are not reported.")
                Toggle("Comment on a ticket on the board", isOn: $store.notify.comments)
                    .help("In Redmine, Jira or GitHub, checked every 15 minutes for every task that is not archived. Your own comments and those by bots are not reported, nor the ones already there when a task is first looked at. It stays in the bell's list until you clear it, answer from the task's details or hand it to the session.")
                Toggle("Pull request reviewed, commented on, merged or closed, or its checks fail", isOn: $store.notify.pullRequests)
                    .help("For every pull request on a task's list, read from GitHub every five minutes while it is open. Also when it gets a merge conflict. Comments by bots and your own are not reported.")
                Toggle("Review of a pull request requested from me", isOn: $store.notify.reviewRequests)
                    .help("Asked of GitHub every five minutes, for every account gh is signed in to. The notification can start a review session. Requests that already stand when this is turned on are not reported, nor pull requests opened by bots.")
                if store.notify.reviewRequests {
                    Toggle("Also when it is requested from a team I am in", isOn: $store.notify.reviewRequestsTeams)
                }
                Toggle("Agent sessions", isOn: $store.notify.sessions)
                    .help("When an agent stops and it is your turn, when it opens a pull request, and when the agent queue cannot start a task or needs you to pick a repository.")
                Text("Tickets are checked every 15 minutes while the app is open. Agent sessions: when it is your turn, a pull request opens, or the queue needs you.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Ask the session without me") {
                AskSetting(ask: .checks, label: "When checks fail", isOn: $store.notify.autoAskChecks)
                AskSetting(ask: .conflict, label: "When a pull request gets a merge conflict", isOn: $store.notify.autoAskConflict)
                AskSetting(ask: .feedback, label: "When someone asks for changes or comments", isOn: $store.notify.autoAskFeedback)
                AskSetting(ask: .approved, label: "When a pull request is approved", isOn: $store.notify.autoAskApproved)
                AskSetting(ask: .merged, label: "When a pull request is merged", isOn: $store.notify.autoAskMerged)
                AskSetting(name: TicketCommentAsk.name, template: TicketCommentAsk.template,
                           label: "When someone comments on the ticket", isOn: $store.notify.autoAskComments)
                Text("Sends the pull request's session the message its banner's button would, as soon as the news arrives; the banner then says so. Only to a session on the Mac that watches the pull requests, and only where the runner takes messages (Orca). Not while the session waits on a question or a permission, and at most \(AppStore.autoAskLimit) times in two hours per pull request: then the banner has its button again. Works with the pull request notification above turned off too.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("A comment on the ticket goes to one session of the task: the one waiting for you, else the one working, else the newest. The message never has the comment's words, so the agent needs its own access to the tracker to read it. Anyone who can comment on the ticket can then steer what the agent reads: leave this off for public trackers.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Each message can be written in your own words; the button sends the same text. {number} and {url} stand for the pull request's number and address, {ref} and {url} for the ticket's in the message about a comment, and the address is added at the end of a text that names neither. Left empty, the message shown in grey is sent. The message about changes and comments also asks for the open SonarQube issues, when the pull request has any.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Time") {
                Toggle("Time not logged yet", isOn: $store.notify.unlogged)
                if store.notify.unlogged {
                    Picker("Remind me from", selection: $store.notify.unloggedHour) {
                        ForEach(12..<24, id: \.self) { Text("\($0):00").tag($0) }
                    }
                }
                Toggle("Timer running for a long time", isOn: $store.notify.longTimer)
                if store.notify.longTimer {
                    Picker("Remind me every", selection: $store.notify.longTimerHours) {
                        ForEach(1...6, id: \.self) { Text($0 == 1 ? "1 hour" : "\($0) hours").tag($0) }
                    }
                }
                Text("The reminder about working with no timer is in Timers.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Daily standup") {
                Toggle("Before a space's standup", isOn: $store.notify.standup)
                Text("The update is written first, so the reminder comes with it ready to copy. With this off, neither happens by itself. The meeting time, the days and how early to remind are set per space in Settings → Spaces.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Task reminders") {
                Toggle("When a task's reminder is due", isOn: $store.notify.reminders)
                Text("Set from a card's menu or the task's details. One that comes due while the Mac is asleep or locked is sent when you are back. With this off, a due reminder still shows in the bell's list.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Notifier.channels, id: \.id) { channel in
                ChannelSection(channel: channel, settings: Binding(
                    get: { store.notify.channels[channel.id] ?? ChannelSettings() },
                    set: { store.notify.channels[channel.id] = $0 }))
            }
            Section("Dock badge") {
                Picker("Shows", selection: $store.notify.badge) {
                    Text("Things waiting for me").tag(NotificationSettings.DockBadge.waiting)
                    Text("Running timer").tag(NotificationSettings.DockBadge.timer)
                    Text("Nothing").tag(NotificationSettings.DockBadge.none)
                }
                if store.notify.badge == .waiting {
                    Toggle("Count tickets assigned to me that are not on the board", isOn: $store.notify.badgeAssigned)
                    Toggle("Count pull requests that need a look", isOn: $store.notify.badgePullRequests)
                    Text("Always counted: sessions where it is your turn, new comments on tickets, task reminders that came due, and queued tasks that need a repository or did not start. A pull request needs a look while it is open with a review or comment you have not answered, failed checks or a merge conflict, and while your review of it is requested.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Check") {
                LabeledContent("If nothing appears, look in System Settings → Notifications, and at Focus.") {
                    Button(store.notify.channels.values.contains(where: \.enabled) ? "Send a test everywhere" : "Send a test") {
                        Notifier.send(kind: .test, title: "TaskDeck", body: "Notifications are working.")
                        sent = Notifier.recent()
                    }
                }
                DisclosureGroup("Recently sent (\(sent.count))") {
                    if sent.isEmpty {
                        Text("Nothing sent yet.").foregroundStyle(.secondary)
                    }
                    ForEach(sent) { item in
                        VStack(alignment: .leading, spacing: 1) {
                            HStack {
                                Text(item.title).fontWeight(.medium)
                                Spacer()
                                Text(item.date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                            Text(item.body).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            if let problem = item.problem {
                                Text(problem).font(.caption).foregroundStyle(.red)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        // A fixed height: the list of sent notifications scrolls inside it instead of growing the window.
        .frame(width: 560, height: 560)
        .task {
            sent = Notifier.recent()
            blocked = await Notifier.blocked()
        }
        .onChange(of: store.notify) { store.save() }
    }
}

private struct AgentSettings: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Sessions") {
                if Runners.hasChoice {
                    Picker("Run sessions in", selection: $store.sessionRunner) {
                        ForEach(Runners.all, id: \.id) { Text($0.label).tag($0.id) }
                    }
                }
                Picker("Agent", selection: $store.sessionAgent) {
                    ForEach(AgentKind.all, id: \.id) { Text($0.label).tag($0.id) }
                }
                Text("Used for spaces that do not choose their own (Edit space) and by the agent queue. You can still pick another agent each time you start a session.")
                    .font(.caption).foregroundStyle(.secondary)
                let chosen = Runners.resolve(store.sessionRunner)
                if !chosen.capabilities.contains(.startsAlone) {
                    Text("A session in \(chosen.label) needs somebody at this Mac to begin, so the agent queue and other Macs cannot start sessions in it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            TerminalSection()
            Section("Agent queue") {
                if !Runners.anyAvailable {
                    Text("Agent sessions need \(Runners.all.map(\.label).joined(separator: " or ")), which was not found on this Mac.").foregroundStyle(.secondary)
                } else if store.queueColumn == nil {
                    LabeledContent("Queue column") {
                        Button("Add a “For agents” column") { store.addQueueColumn() }
                    }
                    Text("A task dragged into that column is started as an agent session in its space's runner, without the Start session sheet, and then moves to In progress. Nothing starts by itself until the column exists.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    if store.knownHosts.count > 1 {
                        Picker("Queued tasks run on", selection: Binding(
                            get: { store.queueHost ?? "" }, set: { store.queueHost = $0.isEmpty ? nil : $0; store.save() })) {
                            Text("The Mac they are queued on").tag("")
                            ForEach(store.knownHosts, id: \.id) { Text($0.name).tag($0.id) }
                        }
                        Text("A task dragged into the queue goes to this Mac, and only that Mac starts it. Change one task with Run on in its menu. Each Mac uses its own repositories and Claude homes for a space; one that lacks them says so on the card.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Stepper("Sessions working at once: \(store.agentQueueLimit)",
                            value: $store.agentQueueLimit, in: 1...6)
                    Toggle("Run without asking for permission", isOn: $store.agentQueueSkipPermissions)
                    Text("On: the agent is started with Claude Code's --dangerously-skip-permissions, so it edits files and runs commands in the checkout without stopping to ask. The first message contains ticket text written by other people. Off: it stops at the first permission prompt and waits for you in the runner.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Ask Claude which repository a ticket is about", isOn: $store.agentQueueAskClaude)
                    Text("The queue first looks for a repository's name in the ticket. On: when that finds none, the ticket's text is sent to the Claude API with the names of the space's repositories. Either way, when it stays unclear the card asks you to pick one. Needs the API key in the AI tab.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            OperatorSection()
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: store.agentQueueLimit) { store.save() }
        .onChange(of: store.agentQueueSkipPermissions) { store.save() }
        .onChange(of: store.agentQueueAskClaude) { store.save() }
        .onChange(of: store.sessionRunner) { store.save() }
        .onChange(of: store.sessionAgent) { store.save() }
    }
}

/// The first message of the sessions that review a pull request.
private struct ReviewSettings: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Code review sessions") {
                TextEditor(text: $store.codeReviewPrompt)
                    .font(.callout.monospaced())
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 90, maxHeight: 200)
                Text("The first message of a session started with Tasks, Review a Pull Request. Leave empty for the standard one, which starts with “\(CodeReview.standardCommand)”. " + CodeReview.placeholderHelp + " A space can have its own (Edit space).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: store.codeReviewPrompt) { store.save() }
    }
}

private struct AISettings: View {
    @Environment(AppStore.self) private var store
    @State private var claudeKey = ""
    @State private var loaded = false

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Claude") {
                SecureField("API key", text: $claudeKey, prompt: Text("sk-ant-…"))
                Text("Used by “Explain” in the ticket details. Stored in the macOS Keychain. The ticket's text is sent to the Claude API only when you click Explain, or by the agent queue if you turned that on in Agents.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Model", selection: $store.claudeModel) {
                    ForEach(Claude.models) { Text($0.name).tag($0.id) }
                }
                if let model = Claude.models.first(where: { $0.id == store.claudeModel }) {
                    Text(model.note).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Time entry comments") {
                Picker("Propose a comment", selection: $store.autoLogComment) {
                    Text("When I click Generate").tag(false)
                    Text("Automatically").tag(true)
                }
                Text("Automatically: Claude writes a proposal as soon as a log screen opens, one request per task listed. Either way the Generate button stays next to the comment field.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Instructions for the AI") {
                TextEditor(text: $store.aiInstructions)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 110, maxHeight: 220)
                Text("Added to every AI request and given priority over the built-in style rules. For example: “Answer in Brazilian Portuguese.” or “I work mostly on the backend; point out database and API impact.”")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            Claude.adoptLegacyKey(from: store.projects)
            claudeKey = Claude.apiKey() ?? ""
            loaded = true
        }
        .onChange(of: claudeKey) {
            guard loaded else { return }
            Keychain.set(claudeKey.trimmingCharacters(in: .whitespacesAndNewlines), account: Claude.keyAccount)
        }
        .onChange(of: store.claudeModel) { store.save() }
        .onChange(of: store.aiInstructions) { store.save() }
        .onChange(of: store.autoLogComment) { store.save() }
    }
}

/// The terminal app sessions open in on this Mac.
private struct TerminalSection: View {
    @AppStorage(TerminalApp.key) private var chosen = ""

    var body: some View {
        let installed = TerminalApp.installed
        Section("Terminal") {
            Picker("Open sessions in", selection: $chosen) {
                Text(TerminalApp.defaultName.map { "The macOS default (\($0))" } ?? "The macOS default").tag("")
                ForEach(installed) { Text($0.name).tag($0.id) }
                // A terminal chosen earlier and since removed keeps its row, so the menu shows
                // what is saved; sessions open in the default until another is picked.
                if !chosen.isEmpty, !installed.contains(where: { $0.id == chosen }) {
                    Text("\(TerminalApp.known.first { $0.id == chosen }?.name ?? chosen) (not found)").tag(chosen)
                }
            }
            Text("A Claude Code session, and a session on another Mac, open in this app. Only terminals that macOS says open a .command file are listed. A session that is already open is found again by its tab in Terminal and iTerm; any other terminal is only brought to the front. This setting is for this Mac only.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Whether an operator session on this Mac may use the board (`board.sock`): this Mac's own choice.
private struct OperatorSection: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @AppStorage(BoardAccess.key) private var on = false
    @AppStorage(OperatorHome.Key.runner) private var runner = ""
    @AppStorage(OperatorHome.Key.agent) private var agent = ""
    @AppStorage(OperatorScouts.enabledKey) private var scouts = false
    @AppStorage(OperatorRevival.key) private var revive = true
    @AppStorage(OperatorScouts.limitKey) private var scoutLimit = 1
    @AppStorage(OperatorActions.queueBudgetKey) private var queueBudget = OperatorActions.defaultQueueBudget

    var body: some View {
        Section("Operator") {
            Toggle("Let an operator session use the board", isOn: $on)
            if on {
                Picker("Run the operator in", selection: $runner) {
                    Text("Same as sessions (\(Runners.resolve(store.sessionRunner).label))").tag("")
                    ForEach(Runners.all, id: \.id) { Text($0.label).tag($0.id) }
                }
                Picker("Operator agent", selection: $agent) {
                    Text("Same as sessions").tag("")
                    ForEach(store.operatorRunner.agents, id: \.id) { Text($0.label).tag($0.id) }
                }
                if !store.operatorRunner.capabilities.contains(.startsAlone) {
                    Text("A session in \(store.operatorRunner.label) needs you to begin it: Start opens it and waits for you to send the first message.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Get the operator going again when it stops", isOn: $revive)
                Text("An operator that neither works nor waits for news for a minute and a half is sent a message asking it to carry on, at most twice an hour. If it takes none, or stops again, its session is forgotten here and a new one started, at most three times in three hours. Each is a turn on your account. Not after your own Stop, not while it asks for a permission or a choice, and only in a runner that starts sessions alone.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Let the operator start scout and verifier sessions", isOn: $scouts)
                if scouts {
                    Stepper("At most \(max(scoutLimit, 1)) at a time", value: $scoutLimit, in: 1...OperatorScouts.maxLimit)
                }
                Text("A scout reads a task's code to find out whether it can start, in the space's runner, and changes nothing: Claude runs in plan mode, Codex in its read-only sandbox. It gets the ticket and its related tickets, never the task's notes. Each scout is a full session on your account, so it costs usage. Only runners that start sessions alone can run one, and a task is scouted again within a day only if its ticket changed. A verifier checks a deployed merge in production, in spaces that say how (Edit space, After merge); the same limit counts both.")
                    .font(.caption).foregroundStyle(.secondary)
                Stepper(queueBudget == 0 ? "The operator never queues tasks" : "The operator queues at most \(queueBudget) task\(queueBudget == 1 ? "" : "s") a day",
                        value: $queueBudget, in: 0...OperatorActions.maxQueueBudget)
                Text("Only in spaces set to “Suggest, move cards and run work”, and only tasks it judged ready. Each one starts an agent session through the agent queue, with the queue's own settings.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let problem = store.boardProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
            }
            let shared = store.projects.filter(\.operatorSees).map(\.name)
            if on {
                Text(shared.isEmpty
                     ? "No space is shared yet: turn it on in each space (Edit space, Operator)."
                     : "Shared spaces: \(shared.joined(separator: ", ")).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Processes of your user on this Mac can then run “TaskDeck board” to list the tasks of the spaces shared with the operator, with their sessions and pull requests, read their tickets and pull requests, wait for news on them, say whether they can start, suggest tasks to start, move cards and queue tasks and send sessions the fixed pull request messages where the space allows it, mark pull requests ready to merge, ask for you with a banner and write in the operator log. It never merges. They never get the tasks' notes, reminders or tracked time, and nothing is written to a tracker or to GitHub. Every change is written in the log. The operator itself is started from the steering wheel in the board's status bar, in its own folder (TaskDeck's Application Support folder, operator). These settings are for this Mac only.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("Operator log") {
                Button("Show") { openWindow(id: "operator") }
            }
        }
        .onChange(of: on) { store.applyBoardAccess() }
    }
}

/// Whether and when TaskDeck stops this Mac from sleeping by itself: this Mac's own choices.
private struct KeepAwakeSection: View {
    @Environment(AppStore.self) private var store
    @AppStorage(KeepAwake.Key.enabled) private var on = false
    @AppStorage(KeepAwake.Key.mode) private var mode = KeepAwake.Mode.always
    @AppStorage(KeepAwake.Key.sessions) private var sessions = true
    @AppStorage(KeepAwake.Key.queue) private var queue = true

    var body: some View {
        Section("Sleep") {
            Toggle("Keep this Mac awake", isOn: $on)
            if on {
                Picker("When", selection: $mode) {
                    Text("Whenever TaskDeck is open").tag(KeepAwake.Mode.always)
                    Text("Only while…").tag(KeepAwake.Mode.rules)
                }
                if mode == .rules {
                    Toggle("A session on this Mac is working or monitoring", isOn: $sessions)
                    Toggle("A task waits in \(queueName) to start on this Mac", isOn: $queue)
                }
                now
            }
            Text("The Mac does not go to sleep by itself, so sessions, sync and notifications carry on while you are away. The screen can still turn off, and closing the lid or choosing Sleep still puts it to sleep. These settings are for this Mac only.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: [on, sessions, queue]) { store.applyKeepAwake() }
        .onChange(of: mode) { store.applyKeepAwake() }
    }

    private var queueName: String {
        store.queueColumn.map { "“\($0.displayName)”" } ?? "the agents' column"
    }

    @ViewBuilder
    private var now: some View {
        switch store.keepAwake {
        case .awake(let reason):
            Label("Keeping this Mac awake now: \(reason).", systemImage: "cup.and.saucer.fill")
                .font(.caption).foregroundStyle(.secondary)
        case .refused:
            Label("macOS refused, so this Mac may still go to sleep.", systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.red)
        case .idle:
            Label(mode == .rules && !sessions && !queue
                  ? "No rule is ticked, so this Mac is never kept awake."
                  : "Not keeping this Mac awake now.", systemImage: "moon.zzz")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Updates from GitHub Releases: this Mac's own choices, the version, and where a check stands.
private struct UpdateSection: View {
    @Environment(AppStore.self) private var store
    @AppStorage("updateCheck") private var check = true
    @AppStorage("updateInstall") private var install = false

    var body: some View {
        Section("Updates") {
            LabeledContent("Version", value: AppVersion.label)
            Toggle("Check for updates automatically", isOn: $check)
            Toggle("Install updates without asking", isOn: $install)
                .disabled(!check)
            HStack {
                status
                Spacer()
                if case .ready = store.update {
                    Button("Install and Restart") { store.installUpdate() }
                } else {
                    Button("Check Now") { Task { await store.checkForUpdate(userAsked: true) } }
                        .disabled(busy)
                }
            }
            Text(AppVersion.isLocal
                 ? "This copy was built on this Mac, so it checks only when you ask. Updates come from the repository's GitHub Releases."
                 : "Every six hours this Mac asks GitHub for the latest release. A newer one is downloaded and checked: it must be signed with the same certificate as this copy. Without asking, it installs only while no timer runs on this Mac, and TaskDeck restarts. These settings are for this Mac only.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var busy: Bool {
        switch store.update {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    @ViewBuilder private var status: some View {
        switch store.update {
        case .idle: Text("Not checked yet").foregroundStyle(.secondary)
        case .checking: Text("Checking…").foregroundStyle(.secondary)
        case .upToDate(let date): Text("Up to date, checked \(date.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
        case .downloading(let info): Text("Downloading \(info.version)…").foregroundStyle(.secondary)
        case .ready(let info): Text("\(info.version) is ready to install")
        case .installing: Text("Installing…").foregroundStyle(.secondary)
        case .failed(let message): Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        }
    }
}
