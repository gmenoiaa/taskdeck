import XCTest
@testable import TaskDeck

final class NoticeHistoryTests: XCTestCase {
    private func sent(_ title: String, at seconds: TimeInterval) -> SentNotice {
        SentNotice(at: Date(timeIntervalSince1970: seconds), kind: "sessions", title: title, body: "Done")
    }

    func testOnlyTheNewestAreKept() {
        var list: [SentNotice] = []
        for i in 0..<(NoticeHistory.kept + 5) { list = NoticeHistory.appending(sent("\(i)", at: Double(i)), to: list) }
        XCTAssertEqual(list.count, NoticeHistory.kept)
        XCTAssertEqual(list.first?.title, "5")
        XCTAssertEqual(list.last?.title, "\(NoticeHistory.kept + 4)")
    }

    func testTheFileRoundTripsAndAMissingOneIsEmpty() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(NoticeHistory.load(from: url).isEmpty)
        var notice = sent("Your turn", at: 1000)
        notice.task = UUID()
        notice.session = "claude-code:abc"
        notice.link = URL(string: "https://github.com/a/b/pull/1")
        // From a newer version: it still loads.
        notice.kind = "somethingNew"
        NoticeHistory.save([notice], to: url)
        XCTAssertEqual(NoticeHistory.load(from: url), [notice])
    }

    func testEarlierMixesBothNewestFirstAndLeavesOutWhatStillWaits() {
        var answered = OperatorNoticeRecord(kind: "escalate", title: "Answered", body: "Split it?")
        answered.at = Date(timeIntervalSince1970: 20)
        answered.answer = "Yes"
        var waiting = OperatorNoticeRecord(kind: "escalate", title: "Waiting", body: "Merge it?")
        waiting.at = Date(timeIntervalSince1970: 40)
        let earlier = EarlierNotice.merged([answered, waiting], [sent("Old", at: 10), sent("New", at: 30)])
        let titles = earlier.map { notice -> String in
            switch notice {
            case .fromOperator(let record): return record.title
            case .sent(let sent): return sent.title
            }
        }
        XCTAssertEqual(titles, ["New", "Answered", "Old"])
    }
}
