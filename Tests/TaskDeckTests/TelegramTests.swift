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

    func testTextSaysHowToAnswerOnlyWhenThereIsASession() {
        var notice = Notice(kind: .sessions, title: "Claude stopped", subtitle: "#12 Fix login", body: "Asks: run the tests?",
                            link: URL(string: "https://github.com/o/r/pull/3"))
        XCTAssertEqual(TelegramInbox.text(of: notice), "Claude stopped\n#12 Fix login\nAsks: run the tests?\nhttps://github.com/o/r/pull/3")
        notice.reply = "orca:wt1"
        XCTAssertTrue(TelegramInbox.text(of: notice).hasSuffix("\nReply to this message to answer the session."))
        notice.body = String(repeating: "x", count: 10_000)
        XCTAssertLessThanOrEqual(TelegramInbox.text(of: notice).count, 4096)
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
