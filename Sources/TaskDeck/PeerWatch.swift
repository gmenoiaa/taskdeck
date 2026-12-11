import Foundation

/// Hearing of another Mac's changes as they happen. Each Mac keeps one watch open on each other
/// Mac that offers `PeerFeature.watch`: a signed request the other holds until its records change
/// (or `hold` passes), then answers with its `SyncDigest`. News starts an ordinary sync at once.
///
/// Long polling rather than a connection kept open: every watch is one more signed round trip
/// like a sync, with its own time, nonce and replay check, so there is no second protocol to
/// secure, and it works when only one of the two Macs can reach the other: the watcher's own
/// request carries the news back. The loop's round every two minutes stays as the safety net.
enum PeerWatch {
    /// How long a Mac holds a watch before answering "nothing new". Well inside both the
    /// request's own time window and what the watcher waits (`answerWait`).
    static let hold: TimeInterval = 20
    /// What the watcher waits for an answer: the hold, plus the trip and a slow wake.
    static let answerWait: TimeInterval = hold + 15
    /// How often a held watch looks whether the records changed. A counter compare, nothing more.
    static let check: Duration = .milliseconds(250)
    /// After news, a short wait lets a burst of saves on the other Mac land in one sync.
    static let settle: Duration = .milliseconds(300)
    /// The fewest seconds between two syncs a watch starts with the same Mac. Two Macs that kept
    /// changing each other on every merge would otherwise sync as fast as the network goes.
    static let minimumGap: TimeInterval = 1

    /// How long to wait before the next sync a watch starts, the last one having been at `last`.
    static func gap(since last: Date?, now: Date) -> TimeInterval {
        guard let last else { return 0 }
        return max(0, minimumGap - now.timeIntervalSince(last))
    }
    /// After a watch failed: soon at first (a Mac that just woke), then rarely, since a Mac that
    /// stays away is also caught by the sync loop, which starts the watch again once it answers.
    static let retries: [Duration] = [.seconds(2), .seconds(5), .seconds(15), .seconds(30)]
    static let retryEvery: Duration = .seconds(60)

    static func wait(afterFailures failures: Int) -> Duration {
        failures > 0 && failures <= retries.count ? retries[failures - 1] : retryEvery
    }

    /// Whether a watch's answer is news: the other Mac's records are not what this Mac last
    /// had from it. An answer without a digest (it cannot say) is never news.
    static func isNews(_ answered: String?, known: String?) -> Bool {
        guard let answered else { return false }
        return answered != known
    }

    /// Whether this Mac watches `peer`: still listed, its last sync went through (a Mac that is
    /// away gets the sync loop's retries, not a watch of its own), and it said it can be watched.
    static func canWatch(_ peer: String, peers: [String], status: PeerStatus?) -> Bool {
        guard peers.contains(peer), let status, status.lastSynced != nil, status.error == nil else { return false }
        return status.features.contains(PeerFeature.watch)
    }
}

extension AppStore {
    /// `SyncDigest` of the records as last saved, worked out once per change.
    var recordsDigest: String {
        if let cachedDigest { return cachedDigest }
        let digest = SyncDigest.of(savedRecords)
        cachedDigest = digest
        return digest
    }

    /// Answers a watch once this Mac's records differ from what the other Mac knows of them, or
    /// after `PeerWatch.hold`. A newer watch from the same Mac ends this one: only one is held
    /// per Mac, however many it sends.
    func answerWatch(_ message: PeerMessage) async -> PeerMessage {
        var reply = PeerMessage(schema: SyncSchema.current, machine: Machine.id, name: machineName)
        guard syncEnabled else { reply.error = "Sync is turned off on \(machineName)."; return reply }
        guard saveBlocked == nil else { reply.error = "\(machineName) is not saving its data."; return reply }
        if message.schema != SyncSchema.current || message.machine == Machine.id {
            reply.error = "Not watched: another data version, or this same Mac."
            return reply
        }
        if recordsDigest == message.watching {
            let turn = UUID()
            watchTurns[message.machine] = turn
            let generation = recordsGeneration
            let deadline = Date().addingTimeInterval(PeerWatch.hold)
            while recordsGeneration == generation, Date() < deadline, watchTurns[message.machine] == turn,
                  syncEnabled, !Task.isCancelled {
                try? await Task.sleep(for: PeerWatch.check)
            }
            if watchTurns[message.machine] == turn { watchTurns[message.machine] = nil }
        }
        reply.digest = recordsDigest
        return reply
    }

    /// Starts a watch on each Mac that can be watched and has none, and ends the ones on Macs no
    /// longer listed. Called after each sync, which is what tells whether a Mac can be watched.
    func updateWatches() {
        for peer in watchLoops.keys where !syncPeers.contains(peer) {
            watchLoops.removeValue(forKey: peer)?.task.cancel()
        }
        guard syncEnabled else { return stopWatches() }
        for peer in syncPeers where watchLoops[peer] == nil
            && PeerWatch.canWatch(peer, peers: syncPeers, status: peerStatus[peer]) {
            watch(peer)
        }
    }

    func stopWatches() {
        for loop in watchLoops.values { loop.task.cancel() }
        watchLoops = [:]
    }

    private func watch(_ peer: String) {
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            var failures = 0
            var lastSync: Date?
            while !Task.isCancelled, let self, PeerWatch.canWatch(peer, peers: self.syncPeers, status: self.peerStatus[peer]),
                  let secret = self.syncSecret {
                var message = PeerMessage(schema: SyncSchema.current, machine: Machine.id, name: self.machineName)
                message.watching = self.peerStatus[peer]?.digest
                do {
                    let reply = try await PeerClient.send(message, to: peer, secret: secret, route: .watch,
                                                          timeout: PeerWatch.answerWait)
                    failures = 0
                    guard !Task.isCancelled, PeerWatch.isNews(reply.digest, known: self.peerStatus[peer]?.digest) else { continue }
                    try? await Task.sleep(for: PeerWatch.settle)
                    // A sync in flight (this Mac's own, which is what changed the other Mac,
                    // say) may bring exactly this: let it end before deciding.
                    while self.peerStatus[peer]?.syncing == true, !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    let gap = PeerWatch.gap(since: lastSync, now: Date())
                    if gap > 0 { try? await Task.sleep(for: .seconds(gap)) }
                    guard !Task.isCancelled, PeerWatch.isNews(reply.digest, known: self.peerStatus[peer]?.digest) else { continue }
                    lastSync = Date()
                    await self.syncPeer(peer, secret: secret)
                    // Still not caught up (the sync failed, or the Mac changed again meanwhile):
                    // not straight back, so a Mac that keeps refusing is not asked in a loop.
                    if self.peerStatus[peer]?.digest != reply.digest { try? await Task.sleep(for: .seconds(1)) }
                } catch {
                    failures += 1
                    try? await Task.sleep(for: PeerWatch.wait(afterFailures: failures))
                }
            }
            if self?.watchLoops[peer]?.id == id { self?.watchLoops[peer] = nil }
        }
        watchLoops[peer] = (id, task)
    }
}
