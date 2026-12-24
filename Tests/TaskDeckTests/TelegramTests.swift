import XCTest
@testable import TaskDeck

final class TelegramTests: XCTestCase {
    private let me: Int64 = 1001
    private let stranger: Int64 = 2002
    private let bot: Int64 = 9000
    private let otherBot: Int64 = 9001
    private let group: Int64 = -500

    private func decode(_ json: String) throws -> TelegramAPI.Update {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(TelegramAPI.Update.self, from: Data(json.utf8))
    }

    /// A message from `from` (the user unless said) in `chat` (their private chat unless said).
    private func message(_ text: String, from: Int64? = nil, chat: Int64? = nil, replyTo: Int? = nil,
                         repliedFrom: Int64? = nil, date: Int = 1_700_000_000, isBot: Bool = false) throws -> TelegramAPI.Update {
        let from = from ?? me
        let chat = chat ?? from
        let type = chat < 0 ? "supergroup" : "private"
        let reply = replyTo.map {
            #","reply_to_message":{"message_id":\#($0),"date":1,"chat":{"id":\#(chat),"type":"\#(type)"},"from":{"id":\#(repliedFrom ?? bot),"is_bot":true}}"#
        } ?? ""
        let text = String(data: try JSONEncoder().encode(text), encoding: .utf8)!
        return try decode(#"""
        {"update_id":7,"message":{"message_id":50,"date":\#(date),"chat":{"id":\#(chat),"type":"\#(type)"},
         "from":{"id":\#(from),"is_bot":\#(isBot)},"text":\#(text)\#(reply)}}
        """#)
    }

    private func press(_ data: String, from: Int64? = nil, chat: Int64? = nil) throws -> TelegramAPI.Update {
        let from = from ?? me
        let chat = chat ?? from
        return try decode(#"""
        {"update_id":8,"callback_query":{"id":"cb1","from":{"id":\#(from)},"data":"\#(data)",
         "message":{"message_id":42,"date":1,"chat":{"id":\#(chat),"type":"\#(chat < 0 ? "group" : "private")"}}}}
        """#)
    }

    private func connected(to chat: Int64? = nil) -> TelegramInbox.Context {
        .init(chat: chat ?? me, user: me, pairing: nil, botId: bot, botName: "MacBookDeckBot")
    }

    private var pairing: TelegramInbox.Context {
        .init(chat: nil, user: nil, pairing: "ABCD2345", botId: bot, botName: "MacBookDeckBot")
    }

    private func command(_ update: TelegramAPI.Update, _ context: TelegramInbox.Context) -> TelegramInbox.Command {
        TelegramInbox.command(for: update, in: context)
    }

    func testOnlyTheCodeConnectsAChat() throws {
        XCTAssertEqual(command(try message("/start ABCD2345"), pairing), .pair(chat: me, user: me))
        XCTAssertEqual(command(try message("/start WRONG"), pairing), .ignore)
        XCTAssertEqual(command(try message("/start"), pairing), .ignore)
        // No code is taken while not connecting.
        var idle = pairing
        idle.pairing = nil
        XCTAssertEqual(command(try message("/start ABCD2345"), idle), .ignore)
        // Once connected, a code from someone else connects nothing.
        var both = connected()
        both.pairing = "ABCD2345"
        XCTAssertEqual(command(try message("/start ABCD2345", from: stranger), both), .ignore)
    }

    func testAGroupIsConnectedWithTheUserWhoSentTheCode() throws {
        // What "Add to a Group" makes Telegram send, naming this bot.
        XCTAssertEqual(command(try message("/start@MacBookDeckBot ABCD2345", chat: group), pairing), .pair(chat: group, user: me))
        XCTAssertEqual(command(try message("/start ABCD2345", chat: group), pairing), .pair(chat: group, user: me))
        // The other Mac's code is not this bot's to take.
        XCTAssertEqual(command(try message("/start@StudioDeckBot ABCD2345", chat: group), pairing), .ignore)
    }

    func testStrangersAndBotsAreNeverAnswered() throws {
        XCTAssertEqual(command(try message("/waiting", from: stranger), connected()), .ignore)
        XCTAssertEqual(command(try message("yes", from: stranger, replyTo: 42), connected()), .ignore)
        XCTAssertEqual(command(try message("yes", chat: group, replyTo: 42), connected()), .ignore)
        XCTAssertEqual(command(try message("yes", isBot: true), connected()), .ignore)
        XCTAssertEqual(command(try press("a0", from: stranger), connected()), .ignore)
        // A press in another chat, even by the user, names none of our messages.
        XCTAssertEqual(command(try press("a0", chat: group), connected()), .unknownButton(callback: "cb1"))
    }

    func testInAGroupOnlyTheUserCounts() throws {
        let inGroup = connected(to: group)
        XCTAssertEqual(command(try message("go ahead", chat: group, replyTo: 42), inGroup),
                       .reply("go ahead", to: 42, sent: Date(timeIntervalSince1970: 1_700_000_000)))
        XCTAssertEqual(command(try message("go ahead", from: stranger, chat: group, replyTo: 42), inGroup), .ignore)
        XCTAssertEqual(command(try press("a0", chat: group), inGroup), .button(callback: "cb1", message: 42, index: 0))
        XCTAssertEqual(command(try press("a0", from: stranger, chat: group), inGroup), .ignore)
        XCTAssertEqual(command(try message("/waiting", from: stranger, chat: group), inGroup), .ignore)
    }

    func testInAGroupTheOtherMacsMessagesAreLeftAlone() throws {
        let inGroup = connected(to: group)
        XCTAssertEqual(command(try message("/waiting@MacBookDeckBot", chat: group), inGroup), .waiting)
        XCTAssertEqual(command(try message("/waiting@StudioDeckBot", chat: group), inGroup), .ignore)
        XCTAssertEqual(command(try message("/waiting", chat: group), inGroup), .waiting)
        // A reply to the other bot's message, or plain talk, gets no help from this one.
        XCTAssertEqual(command(try message("yes", chat: group, replyTo: 43, repliedFrom: otherBot), inGroup), .ignore)
        XCTAssertEqual(command(try message("lunch?", chat: group), inGroup), .ignore)
    }

    func testAGroupThatMovesIsFollowed() throws {
        let moved = try decode(#"{"update_id":9,"message":{"message_id":51,"date":1,"chat":{"id":-500,"type":"group"},"from":{"id":1001},"migrate_to_chat_id":-100500}}"#)
        XCTAssertEqual(command(moved, connected(to: group)), .moved(to: -100500))
        XCTAssertEqual(command(moved, connected(to: -77)), .ignore)
    }

    func testTheConnectedChatGetsTheFixedCommandsOnly() throws {
        XCTAssertEqual(command(try message("/waiting"), connected()), .waiting)
        XCTAssertEqual(command(try message("/Waiting@MacBookDeckBot"), connected()), .waiting)
        XCTAssertEqual(command(try message("/run rm -rf ~"), connected()), .help)
        XCTAssertEqual(command(try message("hello"), connected()), .help)
        // A reply to one's own message is not a reply to the bot.
        XCTAssertEqual(command(try message("hm", replyTo: 41, repliedFrom: me), connected()), .help)
        XCTAssertEqual(command(try message("  go ahead  ", replyTo: 42), connected()),
                       .reply("go ahead", to: 42, sent: Date(timeIntervalSince1970: 1_700_000_000)))
        XCTAssertEqual(command(try press("a1"), connected()), .button(callback: "cb1", message: 42, index: 1))
        XCTAssertEqual(command(try press("x9"), connected()), .unknownButton(callback: "cb1"))
    }

    /// Remote control's commands are read here whatever the level: whether this Mac takes them
    /// is decided where they are handled.
    func testRemoteControlsCommandsAndButtons() throws {
        XCTAssertEqual(command(try message("/tasks"), connected()), .tasks(""))
        XCTAssertEqual(command(try message("/tasks  slate review "), connected()), .tasks("slate review"))
        XCTAssertEqual(command(try message("/task #123"), connected()), .task("#123"))
        XCTAssertEqual(command(try message("/Sessions@MacBookDeckBot"), connected()), .sessions)
        XCTAssertEqual(command(try message("/status"), connected()), .status)
        XCTAssertEqual(command(try press("o3"), connected()), .offer(callback: "cb1", message: 42, index: 3))
        // A press names a place among what the message offered, and nothing else.
        XCTAssertEqual(command(try press("o-1"), connected()), .unknownButton(callback: "cb1"))
        XCTAssertEqual(command(try press("oqueue"), connected()), .unknownButton(callback: "cb1"))
        XCTAssertEqual(command(try press("o"), connected()), .unknownButton(callback: "cb1"))
        // Nobody else gets them, and no other bot's.
        XCTAssertEqual(command(try message("/tasks", from: stranger), connected()), .ignore)
        XCTAssertEqual(command(try press("o3", from: stranger, chat: me), connected()), .ignore)
        XCTAssertEqual(command(try message("/tasks@MacMiniDeckBot", chat: group), connected(to: group)), .ignore)
        XCTAssertEqual(command(try message("/tasks", chat: group), connected(to: group)), .tasks(""))
        XCTAssertEqual(command(try message("/tasks"), pairing), .ignore)
    }

    func testTextSaysHowToAnswerOnlyWhenThereIsASession() {
        var notice = Notice(kind: .sessions, title: "Claude stopped", subtitle: "#12 Fix login", body: "Asks: run the tests?",
                            link: URL(string: "https://github.com/o/r/pull/3"))
        XCTAssertEqual(TelegramInbox.text(of: notice), "🤖 Claude stopped\n#12 Fix login\nAsks: run the tests?\n🔗 https://github.com/o/r/pull/3")
        notice.reply = "orca:wt1"
        XCTAssertTrue(TelegramInbox.text(of: notice).hasSuffix("\n\n↩️ Reply to this message to answer the session."))
        // However long the notice, the way to answer it is not what gets cut.
        notice.body = String(repeating: "x", count: 10_000)
        XCTAssertLessThanOrEqual(TelegramInbox.text(of: notice).count, 4096)
        XCTAssertTrue(TelegramInbox.text(of: notice).hasSuffix("↩️ Reply to this message to answer the session."))
    }

    func testActionsRoundTripAndAskNamesTheBannerButton() throws {
        let task = UUID(), reminder = UUID()
        let actions: [Notice.Action] = [.startTimer(task: task, since: Date(timeIntervalSince1970: 1000)),
                                        .snoozeHour(task: task, reminder: reminder), .snoozeTomorrow(task: task, reminder: reminder),
                                        .ask("checks", task: task, pullRequest: "o/r#3"), .stopTimer(task), .moveToDone(task)]
        let back = try JSONDecoder().decode([Notice.Action].self, from: JSONEncoder().encode(actions))
        XCTAssertEqual(back, actions)
        XCTAssertEqual(Notice.Action.ask("checks", task: task, pullRequest: "o/r#3").title, PullRequestAsk.checks.button)
    }

    func testTheBotTokenStaysOnItsMac() {
        XCTAssertFalse(KeyShare.isShareableKind(TelegramChannel.tokenAccount))
        XCTAssertFalse(KeyShare.isShareableKind(TelegramChannel.chatAccount))
        XCTAssertFalse(KeyShare.shareable(spaces: []).contains(TelegramChannel.tokenAccount))
    }

    func testTokenShape() {
        XCTAssertTrue(TelegramAPI.isToken("123456:ABC-def_ghi"))
        XCTAssertFalse(TelegramAPI.isToken("123456:abc/../getMe"))
        XCTAssertFalse(TelegramAPI.isToken("not a token"))
        XCTAssertEqual(TelegramAPI.botId("123456:ABC"), "123456")
    }
}

/// Remote control: the commands and buttons a connected chat gets beyond a notification's own.
final class TelegramRemoteTests: XCTestCase {
    private func task(_ ref: String, _ title: String, column: String = "In progress", role: ColumnRole = .inProgress, space: String = "Slate",
                      sessions: [BoardSession] = [], queueNote: String? = nil) -> BoardTask {
        BoardTask(id: UUID(), ref: ref, title: title, url: nil, space: space, spaceId: nil, column: column.lowercased(),
                  columnName: column, role: role.rawValue, queueNote: queueNote, sessions: sessions, pullRequests: [])
    }

    private func session(_ name: String, _ state: SessionStatus.Kind) -> BoardSession {
        BoardSession(id: UUID(), runner: "claude", mac: "This Mac", name: name, repository: "app",
                     startedAt: Date(timeIntervalSince1970: 0), queued: false, state: state.rawValue)
    }

    func testOffIsTheLevelUnlessOneIsChosen() {
        let saved = UserDefaults.standard.string(forKey: TelegramRemote.key)
        defer { UserDefaults.standard.set(saved, forKey: TelegramRemote.key) }
        UserDefaults.standard.removeObject(forKey: TelegramRemote.key)
        XCTAssertEqual(TelegramRemote.level, .off)
        // A level from a newer version is not one this build may act on.
        UserDefaults.standard.set("everything", forKey: TelegramRemote.key)
        XCTAssertEqual(TelegramRemote.level, .off)
        UserDefaults.standard.set("read", forKey: TelegramRemote.key)
        XCTAssertTrue(TelegramRemote.level.reads)
        XCTAssertFalse(TelegramRemote.level.works)
    }

    func testOnlyWaitingIsListedWhileOff() {
        XCTAssertEqual(TelegramRemote.commands(.off).map(\.name), ["waiting"])
        XCTAssertEqual(TelegramRemote.commands(.read).map(\.name), ["waiting", "tasks", "task", "sessions", "status"])
        XCTAssertEqual(TelegramRemote.commands(.work).map(\.name), TelegramRemote.commands(.read).map(\.name))
    }

    /// The list of kinds is the limit of what a button may ask for: a new one is decided here.
    func testOffersThatChangeNeedTheWorkLevelAndAreUsedUp() {
        let id = UUID()
        XCTAssertEqual(Set(TelegramOffer.Kind.allCases.map(\.rawValue)),
                       ["showTask", "fullAnswer", "queue", "stop", "repositories", "columns", "repository", "move", "cancel"])
        for kind in TelegramOffer.Kind.allCases {
            let offer = TelegramOffer(kind, "x", task: id)
            let reads = kind == .showTask || kind == .fullAnswer || kind == .cancel
            XCTAssertEqual(offer.needsWork, !reads, kind.rawValue)
            // Nothing that only reads uses its message up, and nothing changes on a first press
            // of Queue or Stop: those ask first.
            XCTAssertEqual(offer.changes, kind == .repository || kind == .move || kind == .cancel, kind.rawValue)
        }
        XCTAssertTrue(TelegramOffer(.queue, "Queue It", task: id, confirmed: true).changes)
        XCTAssertTrue(TelegramOffer(.stop, "Stop It", session: "w", confirmed: true).changes)
    }

    func testAnOfferFromANewerVersionLoadsAndIsRefused() throws {
        let saved = #"[{"kind":"merge","title":"Merge","task":"\#(UUID().uuidString)"}]"#
        let offers = try JSONDecoder().decode([TelegramOffer].self, from: Data(saved.utf8))
        XCTAssertNil(offers[0].known)
        XCTAssertFalse(offers[0].changes)
        XCTAssertTrue(offers[0].needsWork)
        let back = try JSONDecoder().decode(TelegramOffer.self, from: JSONEncoder().encode(TelegramOffer(.move, "Done", task: UUID(), column: "done")))
        XCTAssertEqual(back.known, .move)
        XCTAssertEqual(back.column, "done")
    }

    func testAMessageSavedBeforeOffersStillLoads() throws {
        let old = #"{"message":7,"date":0,"actions":[],"reply":"orca:wt1"}"#
        let sent = try JSONDecoder().decode(TelegramInbox.Sent.self, from: Data(old.utf8))
        XCTAssertNil(sent.offers)
        XCTAssertNil(sent.remote)
        XCTAssertEqual(sent.reply, "orca:wt1")
    }

    func testAButtonSendsBackOnlyItsPlace() {
        let offers = (1...5).map { TelegramOffer(.showTask, "\($0). #\($0)", task: UUID()) }
        let rows = TelegramRemote.rows(offers, perRow: 3)
        XCTAssertEqual(rows.map(\.count), [3, 2])
        XCTAssertEqual(rows.flatMap { $0 }.map(\.data), ["o0", "o1", "o2", "o3", "o4"])
        let long = TelegramRemote.rows([TelegramOffer(.repository, String(repeating: "r", count: 90), repo: "x")], perRow: 1)
        XCTAssertEqual(long[0][0].title.count, 40)
        XCTAssertTrue(TelegramRemote.rows([], perRow: 3).isEmpty)
    }

    func testWordsNarrowByReferenceTitleSpaceAndColumn() {
        let one = task("#12", "Fix login", column: "Review", space: "Slate")
        XCTAssertTrue(TelegramRemote.matches(one, words: ""))
        XCTAssertTrue(TelegramRemote.matches(one, words: "LOGIN slate"))
        XCTAssertTrue(TelegramRemote.matches(one, words: "review #12"))
        XCTAssertFalse(TelegramRemote.matches(one, words: "login apideck"))
    }

    func testTheListIsNumberedLikeItsButtons() {
        let tasks = [task("#12", "Fix login", sessions: [session("fix-login", .working), session("fix-login-2", .yourTurn)]),
                     task("#13", "Add export"),
                     task("#14", String(repeating: "long ", count: 30), sessions: [session("s", .idle)]),
                     task("", "Tidy up", column: "For agents", role: .agents, queueNote: TaskItem.needsRepository)]
        let text = TelegramRemote.listing(tasks, total: 30, words: "", mac: "MacBook")
        XCTAssertEqual(text, """
            📋 Tasks on MacBook (30)

            🔨 In progress
            🔔 1. #12 Fix login
            ▫️ 2. #13 Add export
            💤 3. #14 long long long long long long long long long long long long…

            🤖 For agents
            📁 4. Tidy up
                  Waiting for a repository to be chosen

            ➕ 26 more. Send /tasks with words to narrow it.

            🔔 your turn · 💤 idle · ▫️ no session
            """)
        XCTAssertEqual(TelegramRemote.listing([], total: 0, words: " login ", mac: "MacBook"), "🔍 No task matches “login”.")
        XCTAssertEqual(TelegramRemote.listing([], total: 0, words: "", mac: "MacBook"), "📋 No open task on MacBook's board.")
    }

    /// A state reads the same in every message, and no two states share a mark.
    func testEveryStateHasAMarkOfItsOwn() {
        let kinds: [SessionStatus.Kind?] = [.working, .monitoring, .yourTurn, .prOpen, .prMerged, .prClosed, .idle, .gone, nil]
        XCTAssertEqual(Set(kinds.map { TelegramMark.state($0) }).count, kinds.count)
        XCTAssertEqual(TelegramMark.state(raw: "yourTurn"), TelegramMark.state(.yourTurn))
        XCTAssertEqual(TelegramMark.state(raw: "unknown"), TelegramMark.state(nil))
        XCTAssertEqual(Set(ColumnRole.allCases.map { TelegramMark.column(role: $0.rawValue) }).count, ColumnRole.allCases.count)
        XCTAssertEqual(TelegramRemote.clip("short", to: 10), "short")
        XCTAssertEqual(TelegramRemote.clip("a long title here", to: 8), "a long…")
    }

    /// A card is written from `BoardTask`, which has no notes, paths or tracked time to give.
    func testACardSaysWhereTheTaskStands() {
        var one = task("#12", "Fix login", sessions: [session("fix-login", .yourTurn), session("old", .gone)])
        one.url = "https://tracker.example/12"
        one.trackerStatus = "In Review"
        XCTAssertEqual(TelegramRemote.card(one), """
            📌 #12 Fix login
            📂 Slate · 🔨 In progress
            🎫 Ticket: In Review
            🔗 https://tracker.example/12

            🤖 Sessions
            🔔 fix-login (This Mac) — Your turn
            """)
        XCTAssertTrue(TelegramRemote.card(task("", "")).hasPrefix("📌 (untitled)\n"))
        XCTAssertTrue(TelegramRemote.card(task("#1", "x")).hasSuffix("\n🤖 No session."))
    }

    func testASessionsMessageSaysWhetherAReplyReachesIt() {
        XCTAssertEqual(TelegramRemote.sessionText(mark: "🔔", name: "fix-login", state: "Your turn", note: "Tests pass.", takesReply: true, why: "unused"),
                       "🔔 fix-login — Your turn\nTests pass.\n\n↩️ Reply to this message to write to the session.")
        let working = SessionStatus(kind: .working)
        XCTAssertEqual(TelegramRemote.sessionText(mark: "⚙️", name: "fix-login", state: "Working", note: nil, takesReply: false,
                                                  why: TelegramRemote.whyNoReply(messages: true, status: working)),
                       "⚙️ fix-login — Working\n\nℹ️ It is working: it takes a message once its turn is over.")
        var asking = SessionStatus(kind: .yourTurn)
        asking.ask = "Asks: which one?"
        XCTAssertTrue(TelegramRemote.whyNoReply(messages: true, status: asking).contains("answered on the Mac"))
        XCTAssertTrue(TelegramRemote.whyNoReply(messages: false, status: working).contains("takes no messages"))
    }

    func testALongAnswerIsCutIntoMessagesThatFit() {
        XCTAssertEqual(TelegramRemote.pieces("short"), ["short"])
        XCTAssertTrue(TelegramRemote.pieces("").isEmpty)
        let lines = (1...400).map { "line \($0) " + String(repeating: "x", count: 30) }.joined(separator: "\n")
        let pieces = TelegramRemote.pieces(lines)
        XCTAssertEqual(pieces.count, 3)
        XCTAssertTrue(pieces.allSatisfy { $0.count <= 4000 })
        // Cut at a line's end, and nothing lost in between.
        XCTAssertTrue(pieces[0].hasSuffix("x"))
        XCTAssertTrue(pieces[1].hasPrefix("line "))
        // More than three messages' worth says so rather than flooding the chat.
        let huge = TelegramRemote.pieces(String(repeating: "y", count: 20_000))
        XCTAssertEqual(huge.count, 3)
        XCTAssertTrue(huge[2].hasSuffix("The rest is in the session on the Mac."))
    }
}
