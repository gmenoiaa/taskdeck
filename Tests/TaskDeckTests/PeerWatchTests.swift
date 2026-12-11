import XCTest
@testable import TaskDeck

final class PeerWatchTests: XCTestCase {
    private let secret = "test-secret-not-a-real-one"

    // MARK: Digest

    func testDigestIgnoresOrderAndSeesChanges() {
        let a = ["task:1": Data("one".utf8), "task:2": Data("two".utf8)]
        var b: [String: Data] = [:]
        b["task:2"] = Data("two".utf8)
        b["task:1"] = Data("one".utf8)
        XCTAssertEqual(SyncDigest.of(a), SyncDigest.of(b))

        var changed = a
        changed["task:2"] = Data("two!".utf8)
        XCTAssertNotEqual(SyncDigest.of(a), SyncDigest.of(changed))
        var removed = a
        removed["task:2"] = nil
        XCTAssertNotEqual(SyncDigest.of(a), SyncDigest.of(removed))
    }

    func testDigestKeepsKeyAndValueApart() {
        XCTAssertNotEqual(SyncDigest.of(["ab": Data("c".utf8)]), SyncDigest.of(["a": Data("bc".utf8)]))
        XCTAssertNotEqual(SyncDigest.of([:]), SyncDigest.of(["": Data()]))
    }

    // MARK: Watch decisions

    func testNewsIsADifferentDigest() {
        XCTAssertTrue(PeerWatch.isNews("b", known: "a"))
        XCTAssertTrue(PeerWatch.isNews("a", known: nil))
        XCTAssertFalse(PeerWatch.isNews("a", known: "a"))
        // An answer that names no digest cannot say anything changed.
        XCTAssertFalse(PeerWatch.isNews(nil, known: "a"))
    }

    func testOnlyAListedMacThatSyncedAndCanBeWatchedIsWatched() {
        var status = PeerStatus()
        status.lastSynced = Date()
        status.features = [PeerFeature.attach, PeerFeature.watch]
        XCTAssertTrue(PeerWatch.canWatch("mac-b", peers: ["mac-b"], status: status))
        XCTAssertFalse(PeerWatch.canWatch("mac-b", peers: ["mac-c"], status: status), "no longer listed")
        XCTAssertFalse(PeerWatch.canWatch("mac-b", peers: ["mac-b"], status: nil), "never answered")

        var older = status
        older.features = [PeerFeature.attach, PeerFeature.keys]
        XCTAssertFalse(PeerWatch.canWatch("mac-b", peers: ["mac-b"], status: older), "a build without watch")

        var away = status
        away.error = "Could not reach mac-b"
        XCTAssertFalse(PeerWatch.canWatch("mac-b", peers: ["mac-b"], status: away), "left to the sync loop")

        var never = status
        never.lastSynced = nil
        XCTAssertFalse(PeerWatch.canWatch("mac-b", peers: ["mac-b"], status: never))
    }

    func testSyncsAWatchStartsAreSpacedOut() {
        let now = Date()
        XCTAssertEqual(PeerWatch.gap(since: nil, now: now), 0)
        XCTAssertEqual(PeerWatch.gap(since: now.addingTimeInterval(-0.25), now: now), PeerWatch.minimumGap - 0.25, accuracy: 0.001)
        XCTAssertEqual(PeerWatch.gap(since: now.addingTimeInterval(-5), now: now), 0)
    }

    func testThisBuildCanBeWatched() {
        XCTAssertTrue(PeerFeature.mine.contains(PeerFeature.watch))
    }

    func testFailedWatchesBackOff() {
        XCTAssertEqual(PeerWatch.wait(afterFailures: 1), .seconds(2))
        XCTAssertEqual(PeerWatch.wait(afterFailures: 4), .seconds(30))
        XCTAssertEqual(PeerWatch.wait(afterFailures: 9), PeerWatch.retryEvery)
    }

    func testHoldFitsInsideTheWaitAndTheTimeWindow() {
        XCTAssertLessThan(PeerWatch.hold + 5, PeerWatch.answerWait)
        XCTAssertLessThan(PeerWatch.answerWait, PeerAuth.window)
    }

    // MARK: Scheduled sync

    @MainActor func testScheduledSyncWaitIsCappedFromTheFirstChange() {
        let first = Date()
        XCTAssertEqual(AppStore.syncWait(firstChange: first, now: first), AppStore.syncDelay)
        XCTAssertEqual(AppStore.syncWait(firstChange: nil, now: first), AppStore.syncDelay)
        // Saves keep coming: the wait shrinks so the sync still goes by the cap.
        XCTAssertEqual(AppStore.syncWait(firstChange: first, now: first.addingTimeInterval(1.2)),
                       AppStore.syncMaxDelay - 1.2, accuracy: 0.001)
        XCTAssertEqual(AppStore.syncWait(firstChange: first, now: first.addingTimeInterval(5)), 0)
    }

    // MARK: Protocol

    func testSyncAndWatchSignaturesAreNotInterchangeable() {
        let time = String(Int(Date().timeIntervalSince1970))
        let body = Data("{}".utf8)
        let sync = PeerAuth.signature(secret: secret, method: "POST", path: PeerRoute.sync.path, time: time, body: body, nonce: "n")
        XCTAssertFalse(PeerAuth.verify(secret: secret, method: "POST", path: PeerRoute.watch.path, time: time,
                                       body: body, signature: sync, nonce: "n"))
        let answer = PeerAuth.signature(secret: secret, method: "200", path: PeerRoute.watch.path, time: time,
                                        body: body, answering: sync)
        XCTAssertFalse(PeerAuth.verify(secret: secret, method: "200", path: PeerRoute.sync.path, time: time,
                                       body: body, signature: answer, answering: sync))
    }

    func testMessagesFromOlderBuildsStillDecode() throws {
        let old = Data(#"{"schema":2,"machine":"m","name":"Mac","features":["attach","keys"]}"#.utf8)
        let message = try AppStore.Snapshot.recordDecoder.decode(PeerMessage.self, from: old)
        XCTAssertNil(message.digest)
        XCTAssertNil(message.watching)
        XCTAssertFalse(message.features?.contains(PeerFeature.watch) ?? true)
    }

    func testDigestAndWatchingRoundTrip() throws {
        var message = PeerMessage(schema: SyncSchema.current, machine: "m", name: "Mac")
        message.digest = "abc"
        message.watching = "def"
        let data = try AppStore.Snapshot.recordEncoder.encode(message)
        let back = try AppStore.Snapshot.recordDecoder.decode(PeerMessage.self, from: data)
        XCTAssertEqual(back.digest, "abc")
        XCTAssertEqual(back.watching, "def")
    }
}
