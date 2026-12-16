import XCTest
@testable import TaskDeck

final class InboxTests: XCTestCase {
    func testEarlierNotificationsAreCutIntoDaysInTheirOrder() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func sent(_ title: String, _ hours: Double) -> EarlierNotice {
            .sent(SentNotice(at: Date(timeIntervalSince1970: hours * 3600), kind: "sessions", title: title, body: ""))
        }
        let days = EarlierNotice.byDay([sent("C", 49), sent("B", 47), sent("A", 25)], calendar: calendar)
        XCTAssertEqual(days.map(\.day), [Date(timeIntervalSince1970: 48 * 3600), Date(timeIntervalSince1970: 24 * 3600)])
        XCTAssertEqual(days.map(\.notices.count), [1, 2])
        XCTAssertTrue(EarlierNotice.byDay([], calendar: calendar).isEmpty)
    }

    func testAnIgnoredTicketPutOnTheBoardIsOnTheBoard() {
        let ticket = RemoteTicket(projectId: UUID(), ref: "ABC-1", title: "T", url: "", status: "Open", context: "", updated: "")
        XCTAssertEqual(AssignedState.of(ticket, onBoard: [], ignored: []), .new)
        XCTAssertEqual(AssignedState.of(ticket, onBoard: [], ignored: [ticket.id]), .ignored)
        XCTAssertEqual(AssignedState.of(ticket, onBoard: [ticket.id], ignored: [ticket.id]), .onBoard)
    }

    func testEveryWordHasToBeSomewhere() {
        XCTAssertTrue(WordSearch.matches(" ", in: [nil]))
        XCTAssertTrue(WordSearch.matches("cart abc", in: ["ABC-1", nil, "Fix the cart"]))
        XCTAssertFalse(WordSearch.matches("cart invoices", in: ["ABC-1", "Fix the cart"]))
    }
}
