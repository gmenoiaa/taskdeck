import SwiftUI
import AppKit

/// Sync has stopped going through: shown on the board and in the menu bar. In the board's status bar a click
/// shows a balloon with each Mac's own error; in the menu bar it opens the Sync settings.
struct SyncWarningView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    /// The menu bar has room for the reason; the status bar shows only the title, and the rest in a balloon.
    var compact = false
    @State private var showDetails = false

    var body: some View {
        if let warning = store.syncWarning(now: store.now) {
            Button {
                if compact { showDetails.toggle() } else { openSyncSettings() }
            } label: {
                if compact {
                    // In the board's status bar: the icon and the title, in system red as for errors.
                    Label(warning.title, systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                        .foregroundStyle(Color.red)
                        .contentShape(Rectangle())
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(warning.title, systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                            .foregroundStyle(.red)
                        Text(warning.reason).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .help(compact ? warning.title : "\(warning.title). \(warning.reason) Click for the Sync settings.")
            .accessibilityLabel(warning.title)
            .popover(isPresented: $showDetails, arrowEdge: .top) {
                details(warning)
            }
        }
    }

    private func details(_ warning: SyncWarning) -> some View {
        let syncing = store.peerStatus.values.contains { $0.syncing }
        return VStack(alignment: .leading, spacing: 10) {
            Label(warning.title, systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                .font(.headline).foregroundStyle(.red)
            if warning.stuck.count > 1 {
                ForEach(warning.stuck, id: \.name) { mac in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(mac.name), \(mac.since)").font(.callout.weight(.medium))
                        Text(mac.error ?? "No answer yet.").font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Text(warning.reason).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Changes made on this Mac are sent once sync goes through again.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if syncing { ProgressView().controlSize(.small) }
                Spacer()
                Button("Sync Settings…") { showDetails = false; openSyncSettings() }
                Button("Sync Now") { Task { await store.syncNow() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(syncing || store.syncPeers.isEmpty)
            }
        }
        .textSelection(.enabled)
        .padding(14)
        .frame(width: 340)
    }

    private func openSyncSettings() {
        UserDefaults.standard.set("sync", forKey: "settingsTab")
        NSApp.activate(ignoringOtherApps: true)
        openSettings()
    }
}

/// The other Macs heard from recently, as the status bar words them.
enum ConnectedMacs {
    static func title(_ names: [String]) -> String? {
        switch names.count {
        case 0: nil
        case 1: "Connected to \(names[0])"
        default: "Connected to \(names.count) Macs"
        }
    }
}

/// Sync is going through: which other Macs this one heard from lately, at the right end of the
/// board's status bar. It counts a sync in either direction, so a Mac that is only ever reached by
/// the others shows them too.
struct ConnectedMacsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @State private var showDetails = false

    private struct Mac: Identifiable {
        var id: String
        var name: String
        var seen: Date?
    }

    var body: some View {
        // `hostSeen` is not observed; reading the clock redraws this as Macs come and go.
        let _ = store.now
        let macs = store.syncEnabled ? store.liveHosts
            .map { Mac(id: $0.key, name: AppStore.shortHostName($0.value.name), seen: store.hostSeen[$0.key]) }
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) } : []
        if let title = ConnectedMacs.title(macs.map(\.name)) {
            Button { showDetails.toggle() } label: {
                Label(title, systemImage: "arrow.triangle.2.circlepath")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Syncing with \(macs.map(\.name).formatted(.list(type: .and)))")
            .accessibilityLabel(title)
            .popover(isPresented: $showDetails, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 10) {
                    Label(title, systemImage: "arrow.triangle.2.circlepath").font(.headline)
                    ForEach(macs) { mac in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mac.name).font(.callout.weight(.medium))
                                if let seen = mac.seen {
                                    Text("synced \(seen.formatted(date: .omitted, time: .shortened))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            ShareScreenButton(peer: store.screenPeer(of: mac.id), name: mac.name)
                        }
                    }
                    let syncing = store.peerStatus.values.contains { $0.syncing }
                    HStack {
                        if syncing { ProgressView().controlSize(.small) }
                        Spacer()
                        Button("Sync Settings…") {
                            showDetails = false
                            UserDefaults.standard.set("sync", forKey: "settingsTab")
                            NSApp.activate(ignoringOtherApps: true)
                            openSettings()
                        }
                        // A Mac that lists no other can only wait to be synced by them.
                        Button("Sync Now") { Task { await store.syncNow() } }
                            .keyboardShortcut(.defaultAction)
                            .disabled(syncing || store.syncPeers.isEmpty)
                            .help(store.syncPeers.isEmpty
                                ? "This Mac lists no other Mac, so it syncs when one of them does."
                                : "Sync with the other Macs now")
                    }
                }
                .padding(14)
                .frame(width: 280)
            }
        }
    }
}

/// Syncing with the user's other Macs over Tailscale: on or off, the pairing secret, the other Macs.
struct SyncSettings: View {
    @Environment(AppStore.self) private var store
    @State private var secret = ""
    @State private var newPeer = ""
    @State private var tailnetName: String?
    @State private var address: String?

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle("Sync with my other Macs", isOn: $store.syncEnabled)
                LabeledContent("This Mac") {
                    if let address {
                        Text(tailnetName ?? address).textSelection(.enabled)
                    } else {
                        Text("Tailscale is not connected").foregroundStyle(.secondary)
                    }
                }
                if store.syncEnabled {
                    if let problem = store.syncServerProblem {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    } else if let listening = store.syncListening {
                        Text("Other Macs reach this one at \(listening), and only through Tailscale.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Tasks, spaces, goals, standup notes, columns and the settings that follow you are kept the same on every Mac. Each Mac keeps its own repositories, Claude homes, GitHub accounts, agent sessions and window layout. Keys and tokens leave this Mac only if Share Keys is on below. Both Macs must be awake with TaskDeck open; changes made while apart sync when they meet again.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if store.syncEnabled, store.knownHosts.count > 1 {
                Section("Notifications") {
                    Picker("When I am at no Mac, notify from", selection: Binding(
                        get: { store.backgroundHost ?? "" }, set: { store.backgroundHost = $0.isEmpty ? nil : $0; store.save() })) {
                        Text("Any Mac that is on").tag("")
                        ForEach(store.knownHosts, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    Text("Right now \(store.hostName(store.leadMac)) sends reminders, assigned tickets, the standup, unlogged time and pull request news, and asks GitHub and the trackers. That is the Mac you are at, or the one above while you are at none. A Mac not heard from for ten minutes is passed over. Agent sessions are told by the Mac that runs them, and a timer running long by the Mac it runs on.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Pairing secret") {
                SecureField("Secret", text: $secret, prompt: Text("The same on every Mac"))
                    .onChange(of: secret) { _, value in
                        Keychain.set(value.trimmingCharacters(in: .whitespacesAndNewlines), account: PeerAuth.secretAccount)
                        store.applySyncSettings()
                    }
                HStack {
                    Button("Make a New Secret") { secret = PeerAuth.newSecret() }
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(secret, forType: .string)
                    }
                    .disabled(secret.isEmpty)
                }
                Text("Make it on one Mac, copy it, and paste it here on the others. Every request between them is signed with it, so a machine on the tailnet without it gets nothing. It is kept in the Keychain, not in the data file.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Other Macs") {
                ForEach(store.syncPeers, id: \.self) { peer in
                    PeerRow(peer: peer, status: store.peerStatus[peer]) {
                        store.syncPeers.removeAll { $0 == peer }
                        store.peerStatus[peer] = nil
                        store.save()
                    }
                }
                HStack {
                    TextField("Tailnet name", text: $newPeer, prompt: Text("deskserver or deskserver.your-tailnet.ts.net"))
                        .onSubmit(addPeer)
                    Button("Add", action: addPeer)
                        .disabled(newPeer.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                HStack {
                    Button("Sync Now") { Task { await store.syncNow() } }
                        .disabled(!store.syncEnabled || store.syncPeers.isEmpty)
                    Spacer()
                }
                Text("The name the other Mac has in Tailscale. This Mac syncs with them every two minutes and a few seconds after each change. A Mac that can only be reached, not reach out (one shared into another tailnet), still gets everything when this one syncs. Share Screen opens that Mac in Screen Sharing, which must be on there under System Settings → General → Sharing.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            KeysSection()
            if store.syncEnabled {
                Section("Opening sessions from another Mac") {
                    RemoteLoginRow()
                    ForEach(store.syncPeers, id: \.self) { peer in
                        SSHTestRow(peer: peer, name: store.peerStatus[peer]?.name)
                    }
                    Text("A Claude Code session running on one Mac opens on another in a terminal, over SSH. On the Mac that runs the sessions, turn on Remote Login (for your user only) and add the other Mac's SSH key to ~/.ssh/authorized_keys. SSH logs in with the same user name; set another one in ~/.ssh/config. Only the session's id goes over; sync itself never runs anything on another Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 560)
        .onAppear { secret = Keychain.get(account: PeerAuth.secretAccount) ?? "" }
        .task {
            address = TailscaleAddress.current
            tailnetName = await TailscaleAddress.dnsName()
        }
        .onChange(of: store.syncEnabled) {
            store.save()
            store.applySyncSettings()
        }
    }

    private func addPeer() {
        let peer = newPeer.trimmingCharacters(in: .whitespaces)
        guard !peer.isEmpty, !store.syncPeers.contains(peer) else { return }
        store.syncPeers.append(peer)
        newPeer = ""
        store.save()
        Task { await store.syncNow() }
    }
}

/// Sharing keys with the other Macs (`KeyShare`): on or off, what came in, and the keys cleared
/// here that are not filled in again.
private struct KeysSection: View {
    @Environment(AppStore.self) private var store
    @AppStorage(KeyShare.enabledDefault) private var enabled = false
    @State private var keptEmpty: [String] = []

    var body: some View {
        Section("Keys") {
            Toggle("Share keys with my other Macs", isOn: $enabled)
                .onChange(of: enabled) { _, on in
                    if on { Task { await store.syncNow() } }
                }
            if enabled {
                if let arrival = store.keysArrived {
                    Label("Filled in from \(AppStore.shortHostName(arrival.from)) at \(arrival.at.formatted(date: .omitted, time: .shortened)): "
                          + arrival.accounts.map { KeyShare.label($0, spaces: store.projects) }.joined(separator: ", "),
                          systemImage: "key")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(tooOld, id: \.self) { name in
                    Label("\(AppStore.shortHostName(name))’s TaskDeck is too old to share keys. Update it first.",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                if !keptEmpty.isEmpty {
                    HStack(alignment: .top) {
                        Text("Cleared here, so not filled in: " + keptEmpty.map { KeyShare.label($0, spaces: store.projects) }.joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Fill In from Other Macs") {
                            KeyShare.keptEmpty = []
                            keptEmpty = []
                            Task { await store.syncNow() }
                        }
                        .tint(nil)
                    }
                }
            }
            Text("When this is on, this Mac asks your other Macs for the keys it lacks and gives them the ones they lack: each space’s tracker key, the Claude API key and the Pushover keys. They go only to Macs with the same pairing secret, encrypted with it, and are written straight to the Keychain. A key already set is never replaced, and a key you clear here is not filled in again. The pairing secret, GitHub accounts and Claude Code logins stay on each Mac. Anyone with the pairing secret on your tailnet could ask for these keys, so keep it private. Turn it on on each Mac that should take part.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear(perform: loadKeptEmpty)
        .onChange(of: store.keysArrived) { loadKeptEmpty() }
    }

    /// The other Macs that answered but cannot share keys.
    private var tooOld: [String] {
        store.syncPeers.compactMap { peer in
            guard let status = store.peerStatus[peer], status.lastSynced != nil, let name = status.name,
                  !status.features.contains(PeerFeature.keys) else { return nil }
            return name
        }
    }

    /// Only the ones that still mean something here: a deleted space's mark is left out.
    private func loadKeptEmpty() {
        let shareable = KeyShare.shareable(spaces: store.projects)
        keptEmpty = KeyShare.keptEmpty.filter(shareable.contains).sorted()
    }
}

private struct PeerRow: View {
    let peer: String
    let status: PeerStatus?
    let remove: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(status?.name.map { "\($0) — \(peer)" } ?? peer)
                if status?.syncing == true {
                    Text("Syncing…").font(.caption).foregroundStyle(.secondary)
                } else if status?.away == true, status?.lastSynced != nil {
                    // Not an error: it syncs by itself when the Mac is back.
                    Text("Asleep or offline. TaskDeck keeps trying.").font(.caption).foregroundStyle(.secondary)
                } else if let error = status?.error {
                    Text(error).font(.caption).foregroundStyle(.red).lineLimit(3)
                }
                if let last = status?.lastSynced {
                    Text("Last synced \(last.formatted(date: .omitted, time: .shortened))\(status?.schema.map { " · data version \($0)" } ?? "")")
                        .font(.caption).foregroundStyle(.secondary)
                } else if status?.error == nil, status?.syncing != true {
                    Text("Not synced yet").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            ShareScreenButton(peer: peer, name: status?.name.map(AppStore.shortHostName) ?? peer)
            Button(role: .destructive, action: remove) { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help("Stop syncing with this Mac")
        }
    }
}

/// "Test SSH" for one Mac: whether its sessions would open from here, and if not, why. When that
/// Mac does not know this one's key, the button that adds it.
private struct SSHTestRow: View {
    @Environment(AppStore.self) private var store
    let peer: String
    let name: String?
    @State private var testing = false
    @State private var result: SSHCheck?

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(name.map(AppStore.shortHostName) ?? peer)
                if let result {
                    Label(result.text, systemImage: result.ok ? "checkmark.circle" : "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(result.ok ? Color.green : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    if result.needsKey {
                        Button("Add This Mac’s Key…") {
                            Task {
                                if let problem = await store.addKey(to: peer) {
                                    self.result = SSHCheck(ok: false, text: problem)
                                }
                            }
                        }
                        .tint(nil)
                        .help("Opens Terminal to add TaskDeck’s SSH key from this Mac to \(name.map(AppStore.shortHostName) ?? peer). You type that Mac’s password there, once.")
                    }
                }
            }
            Spacer()
            if testing {
                ProgressView().controlSize(.small)
            } else {
                Button("Test SSH") {
                    testing = true
                    Task {
                        result = await store.testSSH(peer)
                        testing = false
                    }
                }
                .tint(nil)
            }
        }
        // Back from Terminal after adding the key: test again without being asked.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard result?.needsKey == true, !testing else { return }
            testing = true
            Task {
                result = await store.testSSH(peer)
                testing = false
            }
        }
    }
}
/// Whether this Mac's sessions can be opened from the others: Remote Login, and a way to it.
private struct RemoteLoginRow: View {
    @State private var on: Bool?

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("This Mac")
                Group {
                    switch on {
                    case true?: Label("Remote Login is on: the other Macs can open its sessions.", systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                    case false?: Label("Remote Login is off: its sessions open only here. It is under Advanced in Sharing.",
                                       systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    case nil: Text("Checking Remote Login…").foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Open Sharing Settings…") {
                // Sharing itself: System Settings has no link straight to its Remote Login switch.
                if let url = URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
            .tint(nil)
        }
        // Checked again whenever the app comes back, as after turning it on in System Settings.
        .task { on = await Self.remoteLoginOn() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { on = await Self.remoteLoginOn() }
        }
    }

    /// Whether SSH answers on this Mac. Asking System Settings needs an administrator; the port does not.
    static func remoteLoginOn() async -> Bool {
        let reply = try? await Shell.run("/usr/bin/nc", ["-z", "-G", "2", "127.0.0.1", "22"], timeout: 5)
        return reply?.status == 0
    }
}
