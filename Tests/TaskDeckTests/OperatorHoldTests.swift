import XCTest
@testable import TaskDeck

final class OperatorHoldTests: XCTestCase {
    private let task = UUID()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func notice(_ kind: String = "escalate", secondsAgo: TimeInterval = 5, covers: [String]? = nil) -> OperatorNoticeRecord {
        var n = OperatorNoticeRecord(kind: kind, title: "", body: "", task: task)
        n.at = now.addingTimeInterval(-secondsAgo)
        n.covers = covers
        return n
    }

    func testEachNoticeStandsForItsOwnNews() {
        XCTAssertTrue(["turn-a", "pr-o/r#1", "comment-b"].allSatisfy { OperatorHold.covers(.escalate, row: $0) })
        XCTAssertTrue(OperatorHold.covers(.mergeable, row: "pr-o/r#1"))
        XCTAssertFalse(OperatorHold.covers(.mergeable, row: "turn-a"))
        XCTAssertTrue(OperatorHold.covers(.answered, row: "turn-a"))
        XCTAssertFalse(OperatorHold.covers(.answered, row: "comment-b"))
        XCTAssertFalse(OperatorHold.covers(.failed, row: "pr-o/r#1"))
    }

    func testANoticeSentJustBeforeTheBannerCounts() {
        let recent = notice()
        XCTAssertEqual(OperatorHold.earlier([recent], task: task, row: "turn-a", now: now), recent.id)
        XCTAssertNil(OperatorHold.earlier([recent], task: UUID(), row: "turn-a", now: now))
        XCTAssertNil(OperatorHold.earlier([notice(secondsAgo: 60)], task: task, row: "turn-a", now: now))
        XCTAssertNil(OperatorHold.earlier([notice("mergeable")], task: task, row: "turn-a", now: now))
    }

    func testTheBellLeavesOutARowOnlyWhileTheNoticeWaits() {
        var n = notice(covers: ["turn-a"])
        XCTAssertEqual(OperatorHold.coveredRows([n]), ["turn-a"])
        n.answer = "Yes"
        XCTAssertEqual(OperatorHold.coveredRows([n]), [])
        // Ready to merge, with nothing asked, is not in the bell itself.
        XCTAssertEqual(OperatorHold.coveredRows([notice("mergeable", covers: ["pr-o/r#1"])]), [])
    }

    func testAPermissionOrAChoiceIsNotEscalated() {
        XCTAssertNotNil(OperatorHold.escalationRefused(told: .choice, lastNews: .sessionAsks, sessionNotices: true))
        XCTAssertNil(OperatorHold.escalationRefused(told: nil, lastNews: .sessionAsks, sessionNotices: true))
        // Something else happened since, or nobody told the user.
        XCTAssertNil(OperatorHold.escalationRefused(told: .choice, lastNews: .checksFailed, sessionNotices: true))
        XCTAssertNil(OperatorHold.escalationRefused(told: .choice, lastNews: .sessionAsks, sessionNotices: false))
    }

    func testAStopTheBannerToldIsNotEscalatedAgain() {
        XCTAssertNotNil(OperatorHold.escalationRefused(told: .words, lastNews: .sessionStopped, sessionNotices: true))
        // No banner with the session's words went out, or it is still held for the operator.
        XCTAssertNil(OperatorHold.escalationRefused(told: nil, lastNews: .sessionStopped, sessionNotices: true))
        // Something else happened since (the user answered the operator, a check failed).
        XCTAssertNil(OperatorHold.escalationRefused(told: .words, lastNews: .userSays, sessionNotices: true))
        XCTAssertNil(OperatorHold.escalationRefused(told: .words, lastNews: .checksFailed, sessionNotices: true))
        XCTAssertNil(OperatorHold.escalationRefused(told: .words, lastNews: .sessionStopped, sessionNotices: false))
    }

    func testNoticesSavedBeforeStillLoad() throws {
        let saved = try BoardCoding.encoder.encode(notice())
        XCTAssertNil(try BoardCoding.decoder.decode(OperatorNoticeRecord.self, from: saved).covers)
    }
}
