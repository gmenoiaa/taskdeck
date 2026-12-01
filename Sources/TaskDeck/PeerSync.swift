import Foundation

/// How syncing with one of the other Macs went, for the settings.
struct PeerStatus: Equatable {
    /// The other Mac's own name, once it answered.
    var name: String?
    var lastSynced: Date?
    var schema: Int?
    var error: String?
    var syncing = false
    /// The other Mac's `Machine.id` and what it can do (`PeerFeature`), once it answered.
    var machine: String?
    var features: [String] = []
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
    }

    /// A Mac not synced with for `LeadMac.stale` (the time after which it stops counting for the
    /// lead too), so a sleep or a network change in between says nothing. A Mac that lists no
    /// other Mac only ever gets synced by them, so it goes by when it last heard from any.
    /// `since` stands in for a sync not seen yet: when this run of the app started.
    static func make(peers: [Peer], lastHeard: Date?, serverProblem: String?, since: Date, now: Date) -> SyncWarning? {
        func when(_ date: Date?) -> String {
            guard let date else { return "since TaskDeck opened" }
            let sameDay = Calendar.current.isDate(date, inSameDayAs: now)
            return "since " + date.formatted(date: sameDay ? .omitted : .abbreviated, time: .shortened)
        }
        func quiet(_ date: Date?) -> Bool { now.timeIntervalSince(date ?? since) >= LeadMac.stale }

        if peers.isEmpty {
            guard quiet(lastHeard) else { return nil }
            return SyncWarning(title: "No other Mac has synced \(when(lastHeard))",
                               reason: serverProblem ?? "Check that TaskDeck is open and Tailscale is connected on the other Mac.")
        }
        let stuck = peers.filter { quiet($0.lastSynced) }
        guard let first = stuck.first else { return nil }
        let title = stuck.count == 1
            ? "Not syncing with \(AppStore.shortHostName(first.name)) \(when(first.lastSynced))"
            : "Not syncing with \(stuck.count) Macs"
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
    /// After a change, a short wait gathers the next few changes into one sync.
    static let syncDelay: Duration = .seconds(3)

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
                                handler: { [weak self] message in
                                    await self?.answer(message) ?? PeerMessage(schema: SyncSchema.current, machine: "", name: "", error: "Not ready.")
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
        syncLoop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                // Tailscale reconnected with another address, or went away: listen again.
                if TailscaleAddress.current != address { self?.applySyncSettings(); return }
                await self?.syncNow()
                try? await Task.sleep(for: Self.syncEvery)
            }
        }
    }

    /// Why the other Macs are not getting this one's changes, once it has lasted; nil while sync
    /// works or is off.
    func syncWarning(now: Date) -> SyncWarning? {
        guard syncEnabled, saveBlocked == nil else { return nil }
        let peers = syncPeers.map { peer in
            let status = peerStatus[peer] ?? PeerStatus()
            // The Mac's own name once it answered; before that, the first part of its tailnet name.
            let name = status.name ?? String(peer.split(separator: ".").first ?? Substring(peer))
            return SyncWarning.Peer(name: name, lastSynced: status.lastSynced, error: status.error)
        }
        return SyncWarning.make(peers: peers, lastHeard: hostSeen.values.max(), serverProblem: syncServerProblem,
                                since: launchedAt, now: now)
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

    /// A sync shortly after a change; another change before it starts moves it back.
    func scheduleSync() {
        syncTask?.cancel()
        syncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.syncDelay)
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    /// Syncs with every peer in turn. A peer that cannot be reached keeps its last success and
    /// shows why; the next round tries again.
    func syncNow() async {
        guard syncEnabled, saveBlocked == nil, let secret = syncSecret else { return }
        for peer in syncPeers {
            var status = peerStatus[peer] ?? PeerStatus()
            guard !status.syncing else { continue }
            status.syncing = true
            peerStatus[peer] = status
            do {
                let message = PeerMessage(schema: SyncSchema.current, machine: Machine.id, name: machineName,
                                          document: currentDocument())
                let reply = try await PeerClient.send(message, to: peer, secret: secret)
                try check(reply)
                hostSeen[reply.machine] = Date()
                if let theirs = reply.document { try mergeIn(theirs) }
                status.name = reply.name
                status.schema = reply.schema
                status.machine = reply.machine
                status.features = reply.features ?? []
                status.lastSynced = Date()
                status.error = nil
            } catch {
                status.error = error.localizedDescription
            }
            status.syncing = false
            peerStatus[peer] = status
        }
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
        do {
            try check(message)
            hostSeen[message.machine] = Date()
            if let theirs = message.document {
                reply.document = try mergeIn(theirs)
                syncedRecords = savedRecords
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
        adopt(result)
        // What this Mac changed while putting the merge in place (sent marks it kept, its own
        // host record) is its own edit: stamped now, so it goes back to the other Mac.
        savedRecords = merged.records
        save()
        return makeSnapshot().document()
    }
}
