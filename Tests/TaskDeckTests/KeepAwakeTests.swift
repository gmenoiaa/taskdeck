import XCTest
@testable import TaskDeck

final class KeepAwakeTests: XCTestCase {
    private func prefs(_ mode: KeepAwake.Mode, sessions: Bool = true, queue: Bool = true, enabled: Bool = true) -> KeepAwake.Prefs {
        KeepAwake.Prefs(enabled: enabled, mode: mode, sessions: sessions, queue: queue)
    }

    func testOffNeverKeepsAwake() {
        XCTAssertNil(KeepAwake.reason(prefs(.always, enabled: false), busySessions: 3, waitingInQueue: 3))
        XCTAssertNil(KeepAwake.reason(prefs(.rules, enabled: false), busySessions: 3, waitingInQueue: 3))
    }

    func testAlwaysKeepsAwakeWithNothingGoingOn() {
        XCTAssertNotNil(KeepAwake.reason(prefs(.always), busySessions: 0, waitingInQueue: 0))
    }

    func testRulesKeepAwakeOnlyWhileOneHolds() {
        XCTAssertNil(KeepAwake.reason(prefs(.rules), busySessions: 0, waitingInQueue: 0))
        XCTAssertEqual(KeepAwake.reason(prefs(.rules), busySessions: 1, waitingInQueue: 0), "a session is working")
        XCTAssertEqual(KeepAwake.reason(prefs(.rules), busySessions: 0, waitingInQueue: 2), "2 tasks wait for an agent")
    }

    func testAnUntickedRuleDoesNotCount() {
        XCTAssertNil(KeepAwake.reason(prefs(.rules, sessions: false), busySessions: 2, waitingInQueue: 0))
        XCTAssertNil(KeepAwake.reason(prefs(.rules, queue: false), busySessions: 0, waitingInQueue: 2))
        XCTAssertNil(KeepAwake.reason(prefs(.rules, sessions: false, queue: false), busySessions: 2, waitingInQueue: 2))
    }

    func testSessionsAreReadInTheBackgroundOnlyForTheSessionRule() {
        XCTAssertTrue(prefs(.rules).watchesSessions)
        XCTAssertFalse(prefs(.rules, sessions: false).watchesSessions)
        XCTAssertFalse(prefs(.always).watchesSessions)
        XCTAssertFalse(prefs(.rules, enabled: false).watchesSessions)
    }
}
