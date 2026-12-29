import XCTest
@testable import TaskDeck

final class OperatorRevivalTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func stopped(_ kind: SessionStatus.Kind = .yourTurn, takesReply: Bool = true, ask: String? = nil) -> SessionStatus {
        var status = SessionStatus(kind: kind)
        status.takesReply = takesReply
        status.ask = ask
        return status
    }

    private func step(_ status: SessionStatus?, waits: Int = 0, stoppedFor: TimeInterval? = 120, takesMessage: Bool = true,
                      startsAlone: Bool = true, nudges: [TimeInterval] = [], restarts: [TimeInterval] = []) -> OperatorRevival.Step {
        OperatorRevival.step(status: status, waits: waits, stoppedFor: stoppedFor, takesMessage: takesMessage,
                             startsAlone: startsAlone, nudges: nudges.map { now.addingTimeInterval(-$0) },
                             restarts: restarts.map { now.addingTimeInterval(-$0) }, now: now)
    }

    func testAnOperatorAtWorkOrWaitingIsLeftAlone() {
        XCTAssertEqual(step(SessionStatus(kind: .working)), .leave)
        XCTAssertEqual(step(SessionStatus(kind: .monitoring)), .leave)
        XCTAssertEqual(step(stopped(), waits: 1), .leave)
        // Its runner does not answer: nothing is known.
        XCTAssertEqual(step(nil), .leave)
    }

    func testItIsGivenTimeBetweenTwoWaits() {
        XCTAssertEqual(step(stopped(), stoppedFor: 30), .leave)
        XCTAssertEqual(step(stopped(), stoppedFor: nil), .leave)
        XCTAssertEqual(step(stopped(), stoppedFor: OperatorRevival.grace), .nudge)
    }

    func testAStoppedOneIsAskedFirstThenReplaced() {
        XCTAssertEqual(step(stopped()), .nudge)
        XCTAssertEqual(step(stopped(), nudges: [600]), .nudge)
        XCTAssertEqual(step(stopped(), nudges: [600, 300]), .restart)
        // Asks from more than an hour ago no longer count.
        XCTAssertEqual(step(stopped(), nudges: [4000, 300]), .nudge)
    }

    func testOneThatCannotBeAskedIsReplaced() {
        XCTAssertEqual(step(.gone), .restart)
        XCTAssertEqual(step(stopped(), takesMessage: false), .restart)
        XCTAssertEqual(step(stopped(.idle, takesReply: false)), .restart)
    }

    func testAPermissionOrAChoiceIsTheUsers() {
        XCTAssertEqual(step(stopped(ask: "Allow Bash(rm)?")), .leave)
        XCTAssertEqual(step(stopped(takesReply: false)), .leave)
    }

    func testARunnerThatNeedsTheUserStartsNothing() {
        XCTAssertEqual(step(.gone, startsAlone: false), .leave)
        XCTAssertEqual(step(stopped(), takesMessage: false, startsAlone: false), .leave)
    }

    func testItStopsStartingOneThatKeepsStopping() {
        XCTAssertEqual(step(.gone, restarts: [3000, 2000]), .restart)
        XCTAssertEqual(step(.gone, restarts: [3000, 2000, 1000]), .giveUp)
        XCTAssertEqual(step(.gone, restarts: [20000, 2000, 1000]), .restart)
    }

    func testTheUsersStopIsSavedAndOldFilesLoad() throws {
        var state = OperatorState()
        state.stoppedByUser = true
        let data = try BoardCoding.encoder.encode(state)
        XCTAssertEqual(try BoardCoding.decoder.decode(OperatorState.self, from: data).stoppedByUser, true)
        XCTAssertNil(try BoardCoding.decoder.decode(OperatorState.self, from: Data("{}".utf8)).stoppedByUser)
    }
}
