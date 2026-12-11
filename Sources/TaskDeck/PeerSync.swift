import Foundation

/// How syncing with one of the other Macs went, for the settings.
struct PeerStatus: Equatable {
    /// The other Mac's own name, once it answered.
    var name: String?
    var lastSynced: Date?
    var schema: Int?
    var error: String?
    /// The error is only that the Mac did not answer: asleep, off or out of the tailnet.
    var away = false
    var syncing = false
    /// The other Mac's `Machine.id` and what it can do (`PeerFeature`), once it answered.
    var machine: String?
    var features: [String] = []
    /// The keys the other Mac said it lacks in its last answer, given in the next request.
    var wantsKeys: [String] = []
    /// `SyncDigest` of the other Mac's records as last heard, which a watch waits to see change.
    var digest: String?
    /// A sync was asked for while one was in flight: run another once it ends, since the one in
    /// flight left before the change.
    var syncAgain = false
}

/// Sync has not gone through for a while: what the board and the menu bar say about it.
struct SyncWarning: Equatable {
    var title: String
    var reason: String
    /// Each Mac not synced with, for the toolbar's balloon; empty when no other Mac is listed.
    var stuck: [Stuck] = []

    struct Stuck: Equatable {
        var name: String
        /// "since 14:05", or "since TaskDeck opened".
        var since: String
        var error: String?
    }

    struct Peer {
        var name: String
        var lastSynced: Date?
        var error: String?
        /// It did not answer at all (`PeerStatus.away`).
        var away = false
        /// The data version it last said it runs.
        var schema: Int?
    }

    /// A Mac not synced with for `LeadMac.stale` (the time after which it stops counting for the
    /// lead too), so a network change in between says nothing. A Mac that lists no other Mac only
    /// ever gets synced by them, so it goes by when it last heard from any.
    /// `since` stands in for a sync not seen yet: when this run of the app started.
    ///
    /// Sleep is not a problem to report. A Mac that synced before and now does not answer is
    /// asleep or off, and says nothing unless this Mac has a problem of its own; one never reached
    /// still counts, since its name may be wrong. And this Mac's own sleep is not time without
    /// sync: the wait starts again at `awakeSince`. A Mac on another data version cannot sync
    /// however long one waits, so that is said at once.
    static func make(peers: [Peer], lastHeard: Date?, serverProblem: String?, since: Date, awakeSince: Date? = nil,
                     schema: Int = SyncSchema.current, now: Date) -> SyncWarning? {
        func when(_ date: Date?) -> String {
            guard let date else { return "since TaskDeck opened" }
            let sameDay = Calendar.current.isDate(date, inSameDayAs: now)
            return "since " + date.formatted(date: sameDay ? .omitted : .abbreviated, time: .shortened)
        }
        func quiet(_ date: Date?) -> Bool {
            now.timeIntervalSince(max(date ?? since, awakeSince ?? .distantPast)) >= LeadMac.stale
        }
        func otherVersion(_ peer: Peer) -> Bool { peer.schema.map { $0 != schema } ?? false }
        func asleep(_ peer: Peer) -> Bool { peer.away && peer.lastSynced != nil && serverProblem == nil }

        if peers.isEmpty {
            guard quiet(lastHeard) else { return nil }
            return SyncWarning(title: "No other Mac has synced \(when(lastHeard))",
                               reason: serverProblem ?? "Check that TaskDeck is open and Tailscale is connected on the other Mac.")
        }
        let stuck = peers.filter { otherVersion($0) || (quiet($0.lastSynced) && !asleep($0)) }
        guard let first = stuck.first else { return nil }
        let name = AppStore.shortHostName(first.name)
        let title: String
        if stuck.count > 1 {
            title = "Not syncing with \(stuck.count) Macs"
        } else if let theirs = first.schema, theirs != schema {
            title = theirs > schema ? "Update TaskDeck on this Mac to sync with \(name)" : "Update TaskDeck on \(name) to sync with it"
        } else {
            title = "Not syncing with \(name) \(when(first.lastSynced))"
        }
        return SyncWarning(title: title, reason: serverProblem ?? first.error ?? "No answer yet.",
                           stuck: stuck.map { Stuck(name: AppStore.shortHostName($0.name), since: when($0.lastSynced), error: $0.error) })
    }
}

/// Syncing with the user's other Macs over Tailscale. Each sync is one round trip: this Mac sends
/// its records, the other merges them into its own, saves, and sends back the result, which this
/// Mac merges with whatever changed meanwhile. Both end up the same, and a Mac that can only be
/// reached (not reach out) still gets everything when the other one syncs.
extension AppStore {
    static let syncEvery: Duration = .seconds(120)
    /// After a round that failed, the next ones come sooner: a Mac that just woke is usually
    /// ahead of its tailnet by a few seconds, not by two minutes.
    static let syncRetries: [Duration] = [.seconds(5), .seconds(15), .seconds(30)]

    static func syncWait(afterFailures failures: Int) -> Duration {
        failures > 0 && failures <= syncRetries.count ? syncRetries[failures - 1] : syncEvery
    }
    /// After a change, a short wait gathers the next few changes into one sync...
    static let syncDelay: TimeInterval = 0.5
    /// ...but no more than this after the first of them: a Mac that saves every second or two
    /// (sessions reporting in) would otherwise put the sync off until the loop's next round.
    static let syncMaxDelay: TimeInterval = 1.5

    /// How long the scheduled sync still waits, the first change it is waiting to send having
    /// been at `firstChange`.
    static func syncWait(firstChange: Date?, now: Date) -> TimeInterval {
        let waited = now.timeIntervalSince(firstChange ?? now)
        return max(0, min(syncDelay, syncMaxDelay - waited))
    }

    var syncSecret: String? {
        let secret = Keychain.get(account: PeerAuth.secretAccount)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return secret.isEmpty ? nil : secret
    }

    var machineName: String { Host.current().localizedName ?? "Mac" }

    /// Starts or stops listening and the periodic sync to match the settings. Called at launch and
    /// whenever the sync settings change.
    func applySyncSettings() {
        peerServer?.stop()
        peerServer = nil
        syncLoop?.cancel()
        syncLoop = nil
        stopWatches()
        syncListening = nil
        guard syncEnabled else { syncServerProblem = nil; return }
        guard saveBlocked == nil else { syncServerProblem = "This Mac is not saving its data, so it does not sync either."; return }
        guard syncSecret != nil else { syncServerProblem = "Set the pairing secret to sync."; return }
        guard let address = TailscaleAddress.current else {
            syncServerProblem = "Tailscale is not connected on this Mac. TaskDeck keeps looking and starts as soon as it is."
            retrySyncSettings()
            return
        }
        let server = PeerServer(host: address, port: PeerClient.defaultPort,
                                secret: { Keychain.get(account: PeerAuth.secretAccount)?.trimmingCharacters(in: .whitespacesAndNewlines) },
                                handler: { [weak self] message, route in
                                    let answer = route == .watch ? await self?.answerWatch(message) : await self?.answer(message)
                                    return answer ?? PeerMessage(schema: SyncSchema.current, machine: "", name: "", error: "Not ready.")
                                })
        server.onStateChange = { [weak self] problem in
            Task { @MainActor in
                self?.syncServerProblem = problem
                self?.syncListening = problem == nil ? "\(address):\(PeerClient.defaultPort)" : nil
            }
        }
        do {
            try server.start()
            peerServer = server
            syncServerProblem = nil
        } catch {
            syncServerProblem = "Could not listen on \(address): \(error.localizedDescription). Trying again shortly."
            retrySyncSettings()
            return
        }
        startSyncLoop(address: address)
    }

    /// The periodic sync, starting with one now.
    private func startSyncLoop(address: String) {
        syncLoop?.cancel()
        syncLoop = Task { @MainActor [weak self] in
            var failing: Set<String> = []
            var failures = 0
            while !Task.isCancelled {
                // Tailscale reconnected with another address, or went away: listen again.
                if TailscaleAddress.current != address { self?.applySyncSettings(); return }
                await self?.syncNow()
                guard !Task.isCancelled, let self else { return }
                // One still in flight (started before a sleep, say) has not gone through either.
                let now = Set(self.syncPeers.filter { self.peerStatus[$0]?.error != nil || self.peerStatus[$0]?.syncing == true })
                // A Mac that just stopped answering starts the quick retries again, whatever
                // another one, asleep for hours, has used up.
                failures = now.isEmpty ? 0 : now.isSubset(of: failing) ? failures + 1 : 1
                failing = now
                try? await Task.sleep(for: Self.syncWait(afterFailures: failures))
            }
        }
    }

    /// This Mac woke: sync now rather than at the loop's next round, which may be two minutes
    /// away, and count the time without sync from here.
    func syncAfterWake() {
        wokeAt = Date()
        guard syncEnabled else { return }
        // A watch sent before the sleep is waiting on a connection that is gone; the first sync
        // starts them again.
        stopWatches()
        if let server = peerServer { startSyncLoop(address: server.host) } else { applySyncSettings() }
    }

    /// Another Mac runs a newer data version, so nothing syncs until this one is updated: look
    /// for the update now instead of at the next six-hourly check. Asked again every ten minutes,
    /// since a Mac built from source can be ahead of the release for a while.
    func updateForNewerPeer() {
        guard UpdatePrefs.checkAutomatically, !AppVersion.isLocal || UpdateFeed.override != nil else { return }
        if let last = newerPeerChecked, Date().timeIntervalSince(last) < 600 { return }
        newerPeerChecked = Date()
        Task { await checkForUpdate(userAsked: false) }
    }

    /// Why the other Macs are not getting this one's changes, once it has lasted; nil while sync
    /// works or is off.
    func syncWarning(now: Date) -> SyncWarning? {
        guard syncEnabled, saveBlocked == nil else { return nil }
        let peers = syncPeers.map { peer in
            let status = peerStatus[peer] ?? PeerStatus()
            // The Mac's own name once it answered; before that, the first part of its tailnet name.
            let name = status.name ?? String(peer.split(separator: ".").first ?? Substring(peer))
            return SyncWarning.Peer(name: name, lastSynced: status.lastSynced, error: status.error,
                                    away: status.away, schema: status.schema)
        }
        return SyncWarning.make(peers: peers, lastHeard: hostSeen.values.max(), serverProblem: syncServerProblem,
                                since: launchedAt, awakeSince: wokeAt, now: now)
    }

    static let syncRetryEvery: Duration = .seconds(15)

    /// Tries the sync settings again shortly. A Mac that opens TaskDeck at login is often ahead of
    /// Tailscale, and an always-on Mac has nobody to turn sync off and on again.
    private func retrySyncSettings() {
        syncLoop?.cancel()
        syncLoop = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.syncRetryEvery)
            guard !Task.isCancelled else { return }
            self?.applySyncSettings()
        }
    }

    /// Whether the records differ from what the other Macs last got, so a save is worth a sync.
    func changedSinceSync(_ records: [String: Data]) -> Bool {
        syncEnabled && !syncPeers.isEmpty && records != syncedRecords
    }

    /// A sync shortly after a change; another change before it starts moves it back, up to
    /// `syncMaxDelay` after the first.
    func scheduleSync() {
        let now = Date()
        if syncPendingSince == nil { syncPendingSince = now }
        let wait = Self.syncWait(firstChange: syncPendingSince, now: now)
        syncTask?.cancel()
        syncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.syncPendingSince = nil
            // A Mac watching this one may have fetched the change already.
            guard self.changedSinceSync(self.savedRecords) else { return }
            await self.syncNow()
        }
    }

    /// Syncs with every peer in turn. A peer that cannot be reached keeps its last success and
    /// shows why; the next round tries again.
    func syncNow() async {
        guard syncEnabled, saveBlocked == nil, let secret = syncSecret else { return }
        var again: [String] = []
        for peer in syncPeers where await sync(with: peer, secret: secret) {
            again.append(peer)
        }
        // The other Mac lacks keys this one has: give them now rather than in two minutes. Once
        // only: its next answer no longer asks for what it got.
        for peer in again { _ = await sync(with: peer, secret: secret) }
        updateWatches()
    }

    /// Syncs with one Mac, and again at once if it asked for keys this Mac can give.
    func syncPeer(_ peer: String, secret: String) async {
        if await sync(with: peer, secret: secret) { _ = await sync(with: peer, secret: secret) }
    }

    /// One round trip with one Mac. True when its answer asked for keys this Mac can give.
    private func sync(with peer: String, secret: String) async -> Bool {
        var status = peerStatus[peer] ?? PeerStatus()
        guard !status.syncing else {
            peerStatus[peer]?.syncAgain = true
            return false
        }
        status.syncing = true
        status.syncAgain = false
        peerStatus[peer] = status
        var owesKeys = false
        do {
            var message = PeerMessage(schema: SyncSchema.current, machine: Machine.id, name: machineName,
                                      document: currentDocument())
            message.digest = recordsDigest
            if KeyShare.enabled {
                message.wantsKeys = missingKeys()
                // Sealed for the Mac that answered last time; the first sync with a Mac cannot
                // carry any, since its id is not known yet.
                if let machine = status.machine {
                    message.keys = sealedKeys(asked: status.wantsKeys, for: machine, secret: secret)
                }
            }
            let reply = try await PeerClient.send(message, to: peer, secret: secret)
            try check(reply)
            hostSeen[reply.machine] = Date()
            if let theirs = reply.document { try mergeIn(theirs) }
            status.name = reply.name
            status.schema = reply.schema
            status.machine = reply.machine
            status.features = reply.features ?? []
            status.wantsKeys = reply.wantsKeys ?? []
            status.digest = reply.digest
            status.lastSynced = Date()
            status.error = nil
            status.away = false
            if KeyShare.enabled {
                if let sealed = reply.keys {
                    acceptKeys(sealed, from: reply.machine, name: reply.name, secret: secret)
                }
                owesKeys = !KeyShare.giving(asked: status.wantsKeys, shareable: KeyShare.shareable(spaces: projects),
                                            store: SystemKeyStore()).isEmpty
            }
        } catch let refusal as PeerRefusal where refusal.schema != SyncSchema.current {
            // Its own words are from its side ("update the other Mac"), so say it from this one.
            status.schema = refusal.schema
            status.error = SyncMerge.Failure.otherSchema(mine: SyncSchema.current, theirs: refusal.schema).localizedDescription
            status.away = false
            if refusal.schema > SyncSchema.current { updateForNewerPeer() }
        } catch {
            status.error = error.localizedDescription
            status.away = error is PeerUnreachable
        }
        status.syncing = false
        // Asked for meanwhile: kept from what is there now, not from the copy taken at the start.
        status.syncAgain = peerStatus[peer]?.syncAgain ?? false
        peerStatus[peer] = status
        if status.syncAgain, !Task.isCancelled {
            return await sync(with: peer, secret: secret) || owesKeys
        }
        return owesKeys
    }

    // MARK: Keys (`KeyShare`)

    private func missingKeys() -> [String] {
        KeyShare.missing(shareable: KeyShare.shareable(spaces: projects), keptEmpty: KeyShare.keptEmpty, store: SystemKeyStore())
    }

    /// The keys asked for that this Mac has, sealed for `machine`; nil when there are none.
    private func sealedKeys(asked: [String]?, for machine: String, secret: String) -> Data? {
        guard let asked, !asked.isEmpty else { return nil }
        let keys = KeyShare.giving(asked: asked, shareable: KeyShare.shareable(spaces: projects), store: SystemKeyStore())
        guard !keys.isEmpty else { return nil }
        return try? KeyShare.seal(keys, secret: secret, from: Machine.id, to: machine)
    }

    /// Writes the keys another Mac sent that this Mac still lacks. A payload that does not open
    /// (another secret, meant for another Mac) is dropped without a word: it is not a sync error.
    private func acceptKeys(_ sealed: Data, from machine: String, name: String, secret: String) {
        guard let keys = KeyShare.open(sealed, secret: secret, from: machine, to: Machine.id) else { return }
        let written = KeyShare.accept(keys, shareable: KeyShare.shareable(spaces: projects),
                                      keptEmpty: KeyShare.keptEmpty, store: SystemKeyStore())
        if !written.isEmpty { keysArrived = KeysArrival(from: name, accounts: written, at: Date()) }
    }

    /// The records as they stand, after saving anything not saved yet so it carries its stamp.
    private func currentDocument() -> SyncDocument {
        save()
        let document = makeSnapshot().document()
        syncedRecords = document.records
        return document
    }

    /// Refuses a peer that is this same Mac or another data version, in words for the settings.
    private func check(_ message: PeerMessage) throws {
        if message.machine == Machine.id {
            throw ToolFailure.failed("That is this Mac. Add the other Mac's tailnet name.")
        }
        if message.schema != SyncSchema.current {
            throw SyncMerge.Failure.otherSchema(mine: SyncSchema.current, theirs: message.schema)
        }
    }

    /// Another Mac's request, answered with the merged records.
    func answer(_ message: PeerMessage) -> PeerMessage {
        var reply = PeerMessage(schema: SyncSchema.current, machine: Machine.id, name: machineName)
        guard syncEnabled else { reply.error = "Sync is turned off on \(machineName)."; return reply }
        guard saveBlocked == nil else { reply.error = "\(machineName) is not saving its data."; return reply }
        if message.schema > SyncSchema.current, message.machine != Machine.id { updateForNewerPeer() }
        do {
            try check(message)
            hostSeen[message.machine] = Date()
            if let theirs = message.document {
                reply.document = try mergeIn(theirs)
                syncedRecords = savedRecords
            }
            // What both Macs now know of each other, so neither's watch takes this very sync
            // for news. Theirs is as they sent it; they may still change by merging this answer.
            reply.digest = recordsDigest
            if let digest = message.digest,
               let peer = peerStatus.first(where: { $0.value.machine == message.machine })?.key {
                peerStatus[peer]?.digest = digest
            }
            // After the merge, so a space that just arrived counts: its key can be asked for.
            if KeyShare.enabled, let secret = syncSecret {
                if let sealed = message.keys {
                    acceptKeys(sealed, from: message.machine, name: message.name, secret: secret)
                }
                reply.keys = sealedKeys(asked: message.wantsKeys, for: message.machine, secret: secret)
                reply.wantsKeys = missingKeys()
            }
        } catch {
            reply.error = error.localizedDescription
        }
        return reply
    }

    /// Merges another Mac's records into this Mac's and puts the result in place. What came in is
    /// saved with the other Mac's stamps, not as a change made here, so it is not sent back as new.
    @discardableResult
    func mergeIn(_ theirs: SyncDocument) throws -> SyncDocument {
        save()
        let snapshot = makeSnapshot()
        let mine = snapshot.document()
        let merged = try SyncMerge.merge(mine, theirs)
        guard merged != mine else { return merged }
        let result = try snapshot.applying(merged)
        applyingSync = true
        defer { applyingSync = false }
        let before = projects
        adopt(result)
        // A space deleted on another Mac goes the way of one deleted here: with its keys. Only
        // when the merge says it was deleted, so nothing else that empties the list touches them.
        let remaining = Set(projects.map(\.id))
        for gone in before where !remaining.contains(gone.id) && merged.meta.deleted["space:\(gone.id.uuidString)"] != nil {
            Keychain.delete(account: gone.keychainAccount)
            Keychain.delete(account: Claude.legacyKeyAccount(gone))
        }
        // What this Mac changed while putting the merge in place (sent marks it kept, its own
        // host record) is its own edit: stamped now, so it goes back to the other Mac.
        savedRecords = merged.records
        save()
        // A session asked for from another Mac starts now, not at the next round of the loop.
        if tasks.contains(where: Self.shouldStart) { Task { await runStartRequests() } }
        return makeSnapshot().document()
    }
}
