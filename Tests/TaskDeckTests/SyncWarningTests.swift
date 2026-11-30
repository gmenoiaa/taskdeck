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
}
