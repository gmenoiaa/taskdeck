import Foundation

/// Telegram: a bot of the user's own, one per Mac, that gets each notification in the user's chat
/// with it and takes back only what the banner takes: its buttons, and a reply to a session.
/// Plus `/waiting`, which reads what the bell lists. Nothing typed there is ever run.
struct TelegramChannel: NotificationChannel {
    static let id = "telegram"
    var id: String { Self.id }
    let label = "Telegram"
    let privacyNote = "When this is on, the text of each notification sent to it (task and ticket titles, what an agent asked or answered, pull request and ticket comments) goes to Telegram's servers and to the chat you connected, where everyone in it can read it: keep a group to yourself. Chats with a bot are not end-to-end encrypted. What you send back comes the same way and is taken only from you, in the chat you connected: a reply to a session's notification, a notification's buttons, and /waiting."

    /// Keychain accounts, service `local.taskdeck`. Per Mac, and deliberately not in
    /// `KeyShare.appAccounts`: two Macs reading one bot take each other's messages, so each Mac
    /// has a bot of its own.
    static let tokenAccount = "telegram-token"
    /// The chat that was connected: a private chat with the bot, or a group the user added it to
    /// (a group's id is below zero).
    static let chatAccount = "telegram-chat"
    /// The user's own Telegram id: in a group, only what they send counts.
    static let userAccount = "telegram-user"

    static var token: String? { Keychain.get(account: tokenAccount).flatMap { $0.isEmpty ? nil : $0 } }
    static var chat: Int64? { Keychain.get(account: chatAccount).flatMap { Int64($0) } }
    /// A private chat connected before groups were offered saved no user: its id is the user's.
    static var user: Int64? {
        Keychain.get(account: userAccount).flatMap { Int64($0) } ?? chat.flatMap { $0 > 0 ? $0 : nil }
    }

    var isConfigured: Bool { Self.token != nil && Self.chat != nil }

    func deliver(_ notice: Notice) async throws {
        guard let token = Self.token else { throw ToolFailure.failed("The Telegram bot token is not set.") }
        guard let chat = Self.chat else { throw ToolFailure.failed("No Telegram chat is connected yet.") }
        let text = TelegramInbox.text(of: notice), buttons = notice.actions.map(\.title)
        let message: Int
        do {
            message = try await TelegramAPI.send(text, buttons: buttons, to: chat, token: token)
        } catch let refusal as TelegramAPI.Refusal where refusal.movedTo != nil {
            // A group that became a supergroup has a new id; Telegram says which.
            let moved = refusal.movedTo!
            await TelegramBot.shared.chatMoved(from: chat, to: moved)
            message = try await TelegramAPI.send(text, buttons: buttons, to: moved, token: token)
        }
        if !notice.actions.isEmpty || notice.reply != nil {
            await TelegramInbox.remember(.init(message: message, date: Date(), actions: notice.actions, reply: notice.reply))
        }
    }
}

/// The few calls of the Bot API this needs, over HTTPS. The token is part of every address, so
/// no error text that leaves here may contain it.
enum TelegramAPI {
    struct Refusal: LocalizedError {
        let text: String
        let code: Int
        /// A group that became a supergroup: the id to send to instead.
        var movedTo: Int64?
        var errorDescription: String? { text }
        /// Another program reads this bot's updates (or a webhook is set): only one can.
        var conflict: Bool { code == 409 }
        var badToken: Bool { code == 401 || code == 404 }
    }

    /// A bot token is the bot's number, a colon and its secret.
    static func isToken(_ text: String) -> Bool {
        text.range(of: #"^[0-9]+:[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil
    }

    /// The number before the colon: public, the same as the bot's user id.
    static func botId(_ token: String) -> String { String(token.prefix { $0 != ":" }) }

    static func call(_ method: String, _ body: [String: Any], token: String, timeout: TimeInterval = 20) async throws -> Any {
        guard isToken(token), let url = URL(string: "https://api.telegram.org/bot\(token)/\(method)") else {
            throw ToolFailure.failed("That does not look like a bot token. @BotFather gives one like 123456789:AAE…")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = timeout
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError {
            // URLError's text is about the connection; the address is only in its userInfo.
            throw ToolFailure.failed(error.localizedDescription.replacingOccurrences(of: token, with: "…"))
        }
        let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard reply?["ok"] as? Bool == true, let result = reply?["result"] else {
            let code = reply?["error_code"] as? Int ?? (response as? HTTPURLResponse)?.statusCode ?? 0
            let text = (reply?["description"] as? String).map { "Telegram: \($0)" } ?? "Telegram answered with status \(code)."
            let moved = ((reply?["parameters"] as? [String: Any])?["migrate_to_chat_id"] as? NSNumber)?.int64Value
            throw Refusal(text: text.replacingOccurrences(of: token, with: "…"), code: code, movedTo: moved)
        }
        return result
    }

    /// Sends plain text, never parsed as Markdown or HTML: titles and agents' words are not ours to format.
    /// Returns the message's id, which a reply or a button press names.
    static func send(_ text: String, buttons: [String] = [], to chat: Int64, token: String) async throws -> Int {
        var body: [String: Any] = ["chat_id": chat, "text": text, "link_preview_options": ["is_disabled": true]]
        if !buttons.isEmpty {
            body["reply_markup"] = ["inline_keyboard": buttons.enumerated().map { index, title in
                [["text": title, "callback_data": TelegramInbox.buttonData(index)]]
            }]
        }
        let result = try await call("sendMessage", body, token: token)
        guard let id = (result as? [String: Any])?["message_id"] as? Int else {
            throw ToolFailure.failed("Telegram took the message but did not say which it was.")
        }
        return id
    }

    /// The bot's user name, for the link that connects the chat.
    static func botName(token: String) async throws -> String {
        let result = try await call("getMe", [:], token: token)
        guard let name = (result as? [String: Any])?["username"] as? String else {
            throw ToolFailure.failed("Telegram did not give the bot's name.")
        }
        return name
    }

    /// Waits up to 50 seconds for news after `offset`: a long poll, so nothing listens on this Mac.
    static func updates(after offset: Int?, token: String) async throws -> [Update] {
        var body: [String: Any] = ["timeout": 50, "allowed_updates": ["message", "callback_query"]]
        if let offset { body["offset"] = offset + 1 }
        let result = try await call("getUpdates", body, token: token, timeout: 65)
        let data = try JSONSerialization.data(withJSONObject: result)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([Update].self, from: data)
    }

    /// The small note a button press shows on the phone; Telegram wants one for every press.
    static func answer(_ callback: String, _ text: String, token: String) async throws {
        _ = try await call("answerCallbackQuery", ["callback_query_id": callback, "text": text], token: token)
    }

    /// Takes the buttons off a message once one was used.
    static func clearButtons(_ message: Int, chat: Int64, token: String) async throws {
        _ = try await call("editMessageReplyMarkup", ["chat_id": chat, "message_id": message,
                                                      "reply_markup": ["inline_keyboard": [[String: String]]()]], token: token)
    }

    struct Update: Decodable {
        let updateId: Int
        var message: Message?
        var callbackQuery: Callback?
    }

    struct Message: Decodable {
        let messageId: Int
        /// Seconds since 1970, when it was sent.
        let date: Int
        let chat: Chat
        var from: User?
        var text: String?
        var replyToMessage: Replied?
        /// A group became a supergroup, which has this id from now on.
        var migrateToChatId: Int64?
    }

    struct Replied: Decodable { let messageId: Int; var from: User? }
    struct Chat: Decodable {
        let id: Int64
        let type: String
        var isGroup: Bool { type == "group" || type == "supergroup" }
    }
    struct User: Decodable { let id: Int64; var isBot: Bool? }

    struct Callback: Decodable {
        let id: String
        let from: User
        var message: Message?
        var data: String?
    }
}

/// What comes back from the chat, and the messages it can name. Kept apart from the polling so
/// the rules about who may say what can be tested.
enum TelegramInbox {
    /// A message that offers something: which buttons, and which session a reply goes to.
    /// Per Mac, in `UserDefaults`, so a reply still finds its session after the app restarts.
    struct Sent: Codable, Equatable {
        var message: Int
        var date: Date
        var actions: [Notice.Action]
        var reply: String?
        /// A button was pressed: its message offers nothing more.
        var used: Bool?
    }

    /// What one update asks for.
    enum Command: Equatable {
        /// Not from the connected chat, or nothing to act on. Never answered: a stranger who
        /// finds the bot learns nothing.
        case ignore
        /// "/start <code>" while connecting: this chat, and the user who sent it, become the connected ones.
        case pair(chat: Int64, user: Int64)
        /// The connected group became a supergroup with this id.
        case moved(to: Int64)
        case help
        case waiting
        /// Text sent as a reply to one of the bot's messages.
        case reply(String, to: Int, sent: Date)
        case button(callback: String, message: Int, index: Int)
        /// A press from the connected chat that names no button of ours.
        case unknownButton(callback: String)
    }

    /// A reply older than this is not sent: the Mac was asleep or off, and the session has moved on.
    static let maxReplyAge: TimeInterval = 15 * 60
    private static let sentKey = "telegramSent"

    static func buttonData(_ index: Int) -> String { "a\(index)" }

    /// Who and what is connected, and which bot this is.
    struct Context {
        var chat: Int64?
        var user: Int64?
        /// The code being waited for, while connecting.
        var pairing: String?
        var botId: Int64
        /// The bot's user name, to tell a command meant for it from one for another bot in a group.
        var botName: String?
    }

    static func command(for update: TelegramAPI.Update, in context: Context) -> Command {
        if let callback = update.callbackQuery {
            guard let chat = context.chat, let user = context.user, callback.from.id == user else { return .ignore }
            guard let message = callback.message, message.chat.id == chat,
                  let data = callback.data, data.hasPrefix("a"), let index = Int(data.dropFirst()) else {
                return .unknownButton(callback: callback.id)
            }
            return .button(callback: callback.id, message: message.messageId, index: index)
        }
        guard let message = update.message, message.chat.type == "private" || message.chat.isGroup else { return .ignore }
        let group = message.chat.isGroup
        if let moved = message.migrateToChatId {
            return group && message.chat.id == context.chat ? .moved(to: moved) : .ignore
        }
        // Only a person writing as themselves: in a private chat that is the chat's own id.
        guard let from = message.from, from.isBot != true, group || from.id == message.chat.id,
              let text = message.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return .ignore }

        // "/waiting", "/waiting@SomeBot", "/start CODE": the name, whom it is for, and the rest.
        var command: (name: String, rest: String)?
        if text.hasPrefix("/") {
            let word = text.dropFirst().prefix { $0 != " " && $0 != "\n" }
            let parts = word.split(separator: "@", maxSplits: 1).map(String.init)
            if parts.count == 2, parts[1].lowercased() != context.botName?.lowercased() { return .ignore }
            command = ((parts.first ?? "").lowercased(), String(text.dropFirst(word.count + 1)).trimmingCharacters(in: .whitespaces))
        }

        guard let chat = context.chat, let user = context.user else {
            guard let pairing = context.pairing, let command, command.name == "start", command.rest == pairing else { return .ignore }
            return .pair(chat: message.chat.id, user: from.id)
        }
        guard message.chat.id == chat, from.id == user else { return .ignore }
        if let command { return command.name == "waiting" ? .waiting : .help }
        if let replied = message.replyToMessage, replied.from?.id == context.botId {
            return .reply(text, to: replied.messageId, sent: Date(timeIntervalSince1970: TimeInterval(message.date)))
        }
        // In a group the user also talks to people, or answers another Mac's bot: none of ours.
        return group ? .ignore : .help
    }

    /// Plain text: the title, what the banner says under it, the link, and how to answer.
    static func text(of notice: Notice) -> String {
        var lines = [notice.title]
        if !notice.text.isEmpty { lines.append(notice.text) }
        if let link = notice.link { lines.append(link.absoluteString) }
        if notice.reply != nil { lines.append("Reply to this message to answer the session.") }
        // Telegram takes 4096 characters.
        return String(lines.joined(separator: "\n").prefix(4000))
    }

    @MainActor static func remember(_ sent: Sent) {
        var list = all().filter { $0.message != sent.message && Date().timeIntervalSince($0.date) < 7 * 86400 }
        list.append(sent)
        save(Array(list.suffix(200)))
    }

    @MainActor static func sent(_ message: Int) -> Sent? { all().first { $0.message == message } }

    @MainActor static func markUsed(_ message: Int) {
        save(all().map { var s = $0; if s.message == message { s.used = true }; return s })
    }

    /// When the chat or the bot changes, old messages name nothing any more.
    @MainActor static func forget() { UserDefaults.standard.removeObject(forKey: sentKey) }

    @MainActor private static func all() -> [Sent] {
        guard let data = UserDefaults.standard.data(forKey: sentKey) else { return [] }
        return (try? JSONDecoder().decode([Sent].self, from: data)) ?? []
    }

    @MainActor private static func save(_ list: [Sent]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: sentKey)
    }
}

/// Reads the bot's chat while the channel is on, or while a chat is being connected: one long
/// poll after another, as a client, so nothing on this Mac listens for Telegram.
@Observable @MainActor final class TelegramBot {
    static let shared = TelegramBot()

    /// The connected chat and user, mirrored from the Keychain so the settings redraw when they change.
    private(set) var chat: Int64? = TelegramChannel.chat
    private(set) var user: Int64? = TelegramChannel.user
    var isGroup: Bool { (chat ?? 0) < 0 }
    /// While connecting: what to send as "/start <code>", and until when it is taken.
    private(set) var pairingCode: String?
    private(set) var pairingUntil: Date?
    private(set) var botName: String?
    /// Why the chat is not being read, in words; nil while all is well.
    private(set) var problem: String?

    @ObservationIgnored weak var store: AppStore?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var loopToken: String?

    private static let pairingMinutes = 10.0

    /// The link that opens the chat with the bot and sends "/start <code>" when Start is pressed;
    /// with `group`, the one that adds the bot to a group the user picks and sends it there.
    func pairingLink(group: Bool) -> URL? {
        guard let botName, let pairingCode else { return nil }
        return URL(string: "https://t.me/\(botName)?\(group ? "startgroup" : "start")=\(pairingCode)")
    }

    private var pairing: String? {
        guard let pairingCode, let pairingUntil, pairingUntil > Date() else { return nil }
        return pairingCode
    }

    /// Starts or stops reading, as the settings now say. Cheap: called on every settings change.
    func apply() {
        let token = TelegramChannel.token
        let enabled = Notifier.channelSettings[TelegramChannel.id]?.enabled ?? false
        let wanted = token != nil && (pairing != nil || (chat != nil && enabled))
        if wanted, token == loopToken, loop != nil { return }
        loop?.cancel()
        loop = nil
        loopToken = nil
        guard wanted, let token else { return }
        loopToken = token
        loop = Task { [weak self] in await self?.poll(token: token) }
    }

    /// A new token is another bot, so the chat has to be connected again.
    func setToken(_ value: String) {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value != (TelegramChannel.token ?? "") else { return }
        Keychain.set(value, account: TelegramChannel.tokenAccount)
        disconnect()
        botName = nil
        problem = nil
    }

    func startPairing() async {
        guard let token = TelegramChannel.token else { return }
        do {
            botName = try await TelegramAPI.botName(token: token)
            problem = nil
        } catch {
            problem = error.localizedDescription
            return
        }
        pairingCode = Self.makeCode()
        pairingUntil = Date().addingTimeInterval(Self.pairingMinutes * 60)
        apply()
    }

    func cancelPairing() {
        pairingCode = nil
        pairingUntil = nil
        apply()
    }

    func disconnect() {
        Keychain.set("", account: TelegramChannel.chatAccount)
        Keychain.set("", account: TelegramChannel.userAccount)
        chat = nil
        user = nil
        pairingCode = nil
        pairingUntil = nil
        TelegramInbox.forget()
        apply()
    }

    /// The group became a supergroup. Only the connected one moves.
    func chatMoved(from old: Int64, to new: Int64) {
        guard chat == old else { return }
        Keychain.set(String(new), account: TelegramChannel.chatAccount)
        chat = new
        TelegramInbox.forget()
    }

    /// Eight characters from an alphabet without look-alikes.
    private static func makeCode() -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var generator = SystemRandomNumberGenerator()
        return String((0..<8).map { _ in alphabet[Int(generator.next(upperBound: UInt(alphabet.count)))] })
    }

    // MARK: Reading the chat

    /// The last update taken, per bot: update numbers belong to one bot.
    private func offsetKey(_ token: String) -> String { "telegramOffset-" + TelegramAPI.botId(token) }

    private func poll(token: String) async {
        var failures = 0
        while !Task.isCancelled {
            do {
                // Needed to tell commands for this bot from those for another Mac's in a group.
                if botName == nil { botName = try await TelegramAPI.botName(token: token) }
                let offset = UserDefaults.standard.object(forKey: offsetKey(token)) as? Int
                let updates = try await TelegramAPI.updates(after: offset, token: token)
                if Task.isCancelled { return }
                failures = 0
                problem = nil
                for update in updates {
                    // Taken before it is handled: one that fails is not handled again and again.
                    UserDefaults.standard.set(update.updateId, forKey: offsetKey(token))
                    await handle(update, token: token)
                }
                if pairingCode != nil, pairing == nil {
                    cancelPairing()
                    return
                }
            } catch {
                if Task.isCancelled { return }
                if let refusal = error as? TelegramAPI.Refusal, refusal.conflict {
                    problem = "Another program, or TaskDeck on another Mac, is reading this bot. Each Mac needs a bot of its own."
                } else if let refusal = error as? TelegramAPI.Refusal, refusal.badToken {
                    problem = "Telegram does not know this bot token."
                } else {
                    problem = error.localizedDescription
                }
                failures += 1
                // A wake from sleep or a dropped network: soon, then less often.
                try? await Task.sleep(for: .seconds([5, 15, 30, 60][min(failures - 1, 3)]))
            }
        }
    }

    private func handle(_ update: TelegramAPI.Update, token: String) async {
        let context = TelegramInbox.Context(chat: chat, user: user, pairing: pairing,
                                            botId: Int64(TelegramAPI.botId(token)) ?? 0, botName: botName)
        switch TelegramInbox.command(for: update, in: context) {
        case .ignore:
            return
        case .moved(let id):
            if let chat { chatMoved(from: chat, to: id) }
        case .pair(let id, let person):
            Keychain.set(String(id), account: TelegramChannel.chatAccount)
            Keychain.set(String(person), account: TelegramChannel.userAccount)
            chat = id
            user = person
            pairingCode = nil
            pairingUntil = nil
            await say("Connected to TaskDeck on \(macName).\n\n" + help, token: token)
            apply()
        case .help:
            await say(help, token: token)
        case .waiting:
            await sendWaiting(token: token)
        case .reply(let text, let message, let sent):
            guard let worktree = TelegramInbox.sent(message)?.reply else {
                await say("That message has no session to answer. Reply to a notification about a session that is waiting for you, or send /waiting.", token: token)
                return
            }
            guard Date().timeIntervalSince(sent) < TelegramInbox.maxReplyAge else {
                await say("Not sent: that reply is more than 15 minutes old, so the session may have moved on. Send it again if it still stands.", token: token)
                return
            }
            guard let store else { return }
            store.reply(text, toSession: worktree) { [weak self] error in
                Task { await self?.say(error.map { "Not sent: \($0.localizedDescription)" } ?? "Sent to the session.", token: token) }
            }
        case .button(let callback, let message, let index):
            guard let sent = TelegramInbox.sent(message), sent.used != true, sent.actions.indices.contains(index) else {
                try? await TelegramAPI.answer(callback, "This button can no longer be used.", token: token)
                return
            }
            let action = sent.actions[index]
            TelegramInbox.markUsed(message)
            let known = action.perform()
            try? await TelegramAPI.answer(callback, known ? "\(action.title): passed to TaskDeck on \(macName)." : "This version of TaskDeck cannot do that.", token: token)
            if let chat { try? await TelegramAPI.clearButtons(message, chat: chat, token: token) }
        case .unknownButton(let callback):
            try? await TelegramAPI.answer(callback, "This button can no longer be used.", token: token)
        }
    }

    /// What the bell lists, in one message, then each session whose turn it is in a message of
    /// its own, so a reply to it answers that session.
    private func sendWaiting(token: String) async {
        guard let store else { return }
        let items = store.uncleared
        guard !items.isEmpty else {
            await say("Nothing is waiting for you on \(macName).", token: token)
            return
        }
        let lines = items.prefix(30).map { item in
            "• " + [item.task.map(store.label) ?? item.title, item.detail].compactMap { $0 }.joined(separator: " — ")
        }
        var text = "Waiting for you on \(macName):\n" + lines.joined(separator: "\n")
        if items.count > 30 { text += "\n…and \(items.count - 30) more." }
        await say(text, token: token)

        let turns = items.filter { item in
            guard item.kind == .yourTurn, let session = item.session, session.worktreeId != nil,
                  let status = store.status(of: session) else { return false }
            return store.canReply(to: session, status: status)
        }
        for item in turns.prefix(5) {
            guard let task = item.task, let session = item.session, let worktree = session.worktreeId, let chat else { continue }
            let notice = Notice(kind: .sessions, title: item.detail, subtitle: store.label(task), body: item.note ?? "", reply: worktree)
            do {
                let message = try await TelegramAPI.send(TelegramInbox.text(of: notice), to: chat, token: token)
                TelegramInbox.remember(.init(message: message, date: Date(), actions: [], reply: worktree))
            } catch {
                problem = error.localizedDescription
                return
            }
        }
    }

    private func say(_ text: String, token: String) async {
        guard let chat else { return }
        do {
            _ = try await TelegramAPI.send(text, to: chat, token: token)
        } catch {
            problem = error.localizedDescription
        }
    }

    private var macName: String { store?.machineName ?? "this Mac" }

    private var help: String {
        let waiting = isGroup ? "/waiting@\(botName ?? "this bot")" : "/waiting"
        let who = isGroup ? "\n\nIn this group it takes them only from the person who connected it." : ""
        return """
        This bot takes only these:
        • Reply to a notification about a session to send it your answer.
        • Press a notification's button to do what the same button does on the Mac.
        • \(waiting) lists what is waiting for you.
        Nothing else you write here is run or sent anywhere.\(who)
        """
    }
}
