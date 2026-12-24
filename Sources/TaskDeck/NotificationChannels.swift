import Foundation

/// One notification, as every channel gets it: plain text, and what it is about, so each channel
/// can be given only some kinds.
struct Notice {
    enum Kind: String, CaseIterable, Identifiable {
        case sessions, pullRequests, comments, assigned, reminders, standup, time
        /// What the operator session asks the user to look at: a pull request ready to merge,
        /// or something it is stuck on. Its own words, so no channel gets it unless chosen.
        case `operator`
        /// "Send a test": goes to every channel that is on, whatever kinds it takes.
        case test

        var id: String { rawValue }

        /// The kinds a channel can choose between.
        static let choosable: [Kind] = [.sessions, .pullRequests, .comments, .assigned, .reminders, .standup, .time, .operator]

        var label: String {
            switch self {
            case .sessions: return "Agent sessions"
            case .pullRequests: return "Pull requests"
            case .comments: return "Comments on tickets"
            case .assigned: return "Tickets assigned to me"
            case .reminders: return "Task reminders"
            case .standup: return "Daily standup"
            case .time: return "Time and timers"
            case .operator: return "Operator"
            case .test: return "Test"
            }
        }
    }

    var kind: Kind
    var title: String
    var subtitle: String?
    var body: String
    /// Where a click should go, when the notification is about something with a page.
    var link: URL?
    /// The banner's buttons, for a channel that can answer back. Never more than the banner offers.
    var actions: [Action] = []
    /// The worktree id of the session the banner's Reply field answers, when it has one.
    var reply: String?

    var text: String { [subtitle, body].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n") }

    /// One of the banner's buttons. A channel that offers it sends it back through the same
    /// handler as the banner (`perform`), so a phone can do exactly what the banner does.
    enum Action: Codable, Equatable {
        case startTimer(task: UUID, since: Date)
        case snoozeHour(task: UUID, reminder: UUID)
        case snoozeTomorrow(task: UUID, reminder: UUID)
        /// A `PullRequestAsk` by its raw name, so a saved one from a newer version still decodes.
        case ask(String, task: UUID, pullRequest: String)
        /// Asks the task's session to read the new comment on its ticket.
        case askTicket(task: UUID)
        case stopTimer(UUID)
        case moveToDone(UUID)

        var title: String {
            switch self {
            case .startTimer: return "Start Timer"
            case .snoozeHour: return "Snooze 1 Hour"
            case .snoozeTomorrow: return "Tomorrow Morning"
            case .ask(let name, _, _): return PullRequestAsk(rawValue: name)?.button ?? "Ask Session"
            case .askTicket: return TicketCommentAsk.button
            case .stopTimer: return "Stop Timer"
            case .moveToDone: return "Move to Done"
            }
        }

        /// The task the button is about, for the record of what was pressed away from the Mac.
        var task: UUID {
            switch self {
            case .startTimer(let task, _), .snoozeHour(let task, _), .snoozeTomorrow(let task, _),
                 .ask(_, let task, _), .askTicket(let task), .stopTimer(let task), .moveToDone(let task):
                return task
            }
        }

        /// Hands the button to the store, as the banner's button does. False when this version
        /// does not know the action.
        @MainActor func perform() -> Bool {
            switch self {
            case .startTimer(let task, let since): Notifier.onStart?(task, since)
            case .snoozeHour(let task, let reminder): Notifier.onReminder?(task, reminder, .hour)
            case .snoozeTomorrow(let task, let reminder): Notifier.onReminder?(task, reminder, .tomorrow)
            case .ask(let name, let task, let pullRequest):
                guard let ask = PullRequestAsk(rawValue: name) else { return false }
                Notifier.onAsk?(ask, pullRequest, task)
            case .askTicket(let task): Notifier.onAskTicket?(task)
            case .stopTimer(let task): Notifier.onStopTimer?(task)
            case .moveToDone(let task): Notifier.onMoveToDone?(task)
            }
            return true
        }
    }
}

/// Somewhere a notification goes besides the banner on this Mac: a phone, a chat. Adding a service
/// is one type that implements this and an entry in `Notifier.channels`.
protocol NotificationChannel: Sendable {
    /// Saved in `data.json` (`NotificationSettings.channels`); never change it.
    var id: String { get }
    var label: String { get }
    /// Whether the keys it needs are set.
    var isConfigured: Bool { get }
    /// What leaves this Mac when it is on, in plain words for the settings.
    var privacyNote: String { get }
    func deliver(_ notice: Notice) async throws
}

/// Whether a channel is on, and which kinds go to it. Kinds are saved as their raw names, so a
/// file from a newer version with a kind this one does not know still loads.
struct ChannelSettings: Codable, Equatable {
    var enabled = false
    var kinds: [String] = [Notice.Kind.sessions, .pullRequests, .comments, .assigned, .reminders].map(\.rawValue)
    /// Send only while the user is away from this Mac; the banner is enough while they are at it.
    /// Optional, like `awayMinutes`, so files saved before the option existed still load.
    var onlyWhenAway: Bool?
    /// How long without a key press or pointer movement counts as away.
    var awayMinutes: Int?

    var awayOnly: Bool { onlyWhenAway ?? false }
    var idleMinutes: Int { awayMinutes ?? 5 }

    /// Whether a notice of this kind goes to the channel now. A test always goes.
    func sends(_ kind: Notice.Kind) -> Bool {
        guard enabled else { return false }
        if kind == .test { return true }
        guard kinds.contains(kind.rawValue) else { return false }
        return !awayOnly || UserActivity.isAway(idleMinutes: idleMinutes)
    }
}

/// Pushover (pushover.net): one HTTPS request per notification, shown by its iPhone, Android and
/// desktop apps. Needs the user key of the account and the token of an application made there.
struct PushoverChannel: NotificationChannel {
    static let id = "pushover"
    var id: String { Self.id }
    let label = "Pushover"
    let privacyNote = "When this is on, the text of each notification sent to it (task and ticket titles, what an agent asked or answered, pull request and ticket comments) goes to Pushover's servers and from there to your devices."

    /// Keychain accounts, service `local.taskdeck`.
    static let userAccount = "pushover-user"
    static let tokenAccount = "pushover-token"

    var isConfigured: Bool {
        !(Keychain.get(account: Self.userAccount) ?? "").isEmpty && !(Keychain.get(account: Self.tokenAccount) ?? "").isEmpty
    }

    func deliver(_ notice: Notice) async throws {
        guard let user = Keychain.get(account: Self.userAccount), !user.isEmpty,
              let token = Keychain.get(account: Self.tokenAccount), !token.isEmpty else {
            throw ToolFailure.failed("The Pushover user key or application token is not set.")
        }
        // Pushover's limits: 250 characters of title, 1024 of message, 512 of link.
        var fields = [
            "token": token,
            "user": user,
            "title": String(notice.title.prefix(250)),
            "message": String((notice.text.isEmpty ? notice.title : notice.text).prefix(1024)),
        ]
        if let link = notice.link?.absoluteString, link.count <= 512 { fields["url"] = link }

        var request = URLRequest(url: URL(string: "https://api.pushover.net/1/messages.json")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.form(fields).utf8)
        request.timeoutInterval = 20

        let (data, response) = try await URLSession.shared.data(for: request)
        let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, reply?["status"] as? Int == 1 else {
            // Pushover explains a refusal in "errors"; the key and token are never part of it.
            let errors = (reply?["errors"] as? [String])?.joined(separator: " ")
            throw ToolFailure.failed(errors ?? "Pushover answered with status \(status).")
        }
    }

    private static func form(_ fields: [String: String]) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return fields.sorted { $0.key < $1.key }.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&")
    }
}
