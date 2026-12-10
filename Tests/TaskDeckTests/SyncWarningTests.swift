import XCTest
@testable import TaskDeck

final class SyncWarningTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
    private func peer(_ synced: Double?, error: String? = nil) -> SyncWarning.Peer {
        .init(name: "Geiser’s MacBook Pro 16", lastSynced: synced.map(at), error: error)
    }

    func testNothingWhileSyncWorks() {
        XCTAssertNil(SyncWarning.make(peers: [peer(55)], lastHeard: nil, serverProblem: nil, since: start, now: at(60)))
    }

    func testABlipSaysNothing() {
        XCTAssertNil(SyncWarning.make(peers: [peer(nil, error: "Connection refused")], lastHeard: nil,
                                      serverProblem: nil, since: start, now: at(9)))
    }

    func testAPeerQuietForTenMinutesIsNamedWithItsError() {
        let warning = SyncWarning.make(peers: [peer(30, error: "Connection refused")], lastHeard: nil,
                                       serverProblem: nil, since: start, now: at(41))
        XCTAssertEqual(warning?.reason, "Connection refused")
        XCTAssertTrue(warning?.title.hasPrefix("Not syncing with MacBook Pro 16 since ") == true)
    }

    func testThisMacsOwnProblemComesFirst() {
        let warning = SyncWarning.make(peers: [peer(nil, error: "Timed out")], lastHeard: nil,
                                       serverProblem: "Tailscale is not connected on this Mac.", since: start, now: at(11))
        XCTAssertEqual(warning?.title, "Not syncing with MacBook Pro 16 since TaskDeck opened")
        XCTAssertEqual(warning?.reason, "Tailscale is not connected on this Mac.")
    }

    func testAMacThatListsNoneGoesByWhenItLastHeardFromAny() {
        XCTAssertNil(SyncWarning.make(peers: [], lastHeard: at(50), serverProblem: nil, since: start, now: at(55)))
        XCTAssertNotNil(SyncWarning.make(peers: [], lastHeard: at(30), serverProblem: nil, since: start, now: at(55)))
        XCTAssertEqual(SyncWarning.make(peers: [], lastHeard: nil, serverProblem: nil, since: start, now: at(12))?.title,
                       "No other Mac has synced since TaskDeck opened")
    }

    func testAMacThatSyncedBeforeAndIsAsleepSaysNothing() {
        let asleep = SyncWarning.Peer(name: "Geiser’s MacBook Pro 16", lastSynced: at(30), error: "Did not answer in time.", away: true)
        XCTAssertNil(SyncWarning.make(peers: [asleep], lastHeard: nil, serverProblem: nil, since: start, now: at(300)))
        // With a problem on this Mac, the other one not answering is no longer just its sleep.
        XCTAssertNotNil(SyncWarning.make(peers: [asleep], lastHeard: nil, serverProblem: "Tailscale is not connected on this Mac.",
                                         since: start, now: at(300)))
    }

    func testAMacNeverReachedStillCounts() {
        let never = SyncWarning.Peer(name: "mistyped-name", lastSynced: nil, error: "Could not reach it.", away: true)
        XCTAssertNotNil(SyncWarning.make(peers: [never], lastHeard: nil, serverProblem: nil, since: start, now: at(11)))
    }

    func testTheWaitStartsAgainWhenThisMacWakes() {
        // Synced at 0:30, slept, woke at 5:00: at 5:05 that is five minutes without sync, not 275.
        XCTAssertNil(SyncWarning.make(peers: [peer(30, error: "Connection refused")], lastHeard: nil, serverProblem: nil,
                                      since: start, awakeSince: at(300), now: at(305)))
        XCTAssertNotNil(SyncWarning.make(peers: [peer(30, error: "Connection refused")], lastHeard: nil, serverProblem: nil,
                                         since: start, awakeSince: at(300), now: at(311)))
        XCTAssertNil(SyncWarning.make(peers: [], lastHeard: at(30), serverProblem: nil, since: start, awakeSince: at(300), now: at(305)))
    }

    func testAnotherDataVersionIsSaidAtOnceAndSaysWhichMacToUpdate() {
        func other(_ schema: Int) -> SyncWarning.Peer {
            .init(name: "Geiser’s MacBook Pro 16", lastSynced: at(59), error: "Another version.", schema: schema)
        }
        XCTAssertEqual(SyncWarning.make(peers: [other(6)], lastHeard: nil, serverProblem: nil, since: start, schema: 5, now: at(60))?.title,
                       "Update TaskDeck on this Mac to sync with MacBook Pro 16")
        XCTAssertEqual(SyncWarning.make(peers: [other(5)], lastHeard: nil, serverProblem: nil, since: start, schema: 6, now: at(60))?.title,
                       "Update TaskDeck on MacBook Pro 16 to sync with it")
        XCTAssertNil(SyncWarning.make(peers: [other(6)], lastHeard: nil, serverProblem: nil, since: start, schema: 6, now: at(60)))
    }

    @MainActor func testRetriesComeSoonerAfterAFailureThenSettle() {
        XCTAssertEqual(AppStore.syncWait(afterFailures: 0), AppStore.syncEvery)
        XCTAssertEqual(AppStore.syncWait(afterFailures: 1), .seconds(5))
        XCTAssertEqual(AppStore.syncWait(afterFailures: 3), .seconds(30))
        XCTAssertEqual(AppStore.syncWait(afterFailures: 4), AppStore.syncEvery)
    }
}
