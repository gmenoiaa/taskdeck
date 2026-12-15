import SwiftUI
import AppKit

/// "Share Screen": another Mac's screen in macOS's own Screen Sharing, at the address this Mac
/// syncs with it. TaskDeck only opens the `vnc://` link: the login is that Mac's own, typed in
/// Screen Sharing, and nothing about it goes over the sync channel.
enum ScreenSharing {
    static let port = 5900

    /// The address under Settings → Sync of the Mac with this `Machine.id`. Nil when this Mac does
    /// not list it: one that is only ever synced by the others is heard from without an address.
    static func peer(of machine: String, peers: [(address: String, status: PeerStatus)]) -> String? {
        peers.first { $0.status.machine == machine }?.address
    }

    static func url(_ peer: String) -> URL? {
        RemoteSession.sshHost(peer).flatMap { URL(string: "vnc://\($0)") }
    }

    /// What a failed `nc` to the port means, in words for the alert.
    static func explain(_ error: String, name: String) -> String {
        if error.lowercased().contains("refused") {
            return "Screen Sharing is off on \(name). Turn it on there, under System Settings → General → Sharing."
        }
        return "\(name) did not answer. Check that it is awake and on Tailscale, and that Screen Sharing is on there, under System Settings → General → Sharing."
    }
}

extension AppStore {
    /// The address to reach the Mac `machine` at, if this Mac lists it.
    func screenPeer(of machine: String) -> String? {
        ScreenSharing.peer(of: machine, peers: syncPeers.map { ($0, peerStatus[$0] ?? PeerStatus()) })
    }

    /// Opens the screen of the Mac at `peer`, or says why it cannot. The port is tried first:
    /// Screen Sharing's own error does not say which setting is missing on the other Mac.
    func shareScreen(_ peer: String, name: String) async {
        var problem: String?
        if let host = RemoteSession.sshHost(peer), let url = ScreenSharing.url(peer) {
            do {
                let reply = try await Shell.run("/usr/bin/nc", ["-v", "-z", "-G", "5", host, String(ScreenSharing.port)], timeout: 15)
                if reply.status == 0 {
                    if NSWorkspace.shared.open(url) { return }
                    problem = "No app on this Mac opens \(url.absoluteString)."
                } else {
                    problem = ScreenSharing.explain(String(data: reply.err, encoding: .utf8) ?? "", name: name)
                }
            } catch {
                problem = ScreenSharing.explain("", name: name)
            }
        }
        let alert = NSAlert()
        alert.messageText = "Cannot open the screen of \(name)"
        alert.informativeText = problem ?? "“\(peer)” under Settings → Sync is not a plain host name."
        alert.runModal()
    }
}

/// The button for one Mac; off, saying why, for a Mac this one has no address for.
struct ShareScreenButton: View {
    @Environment(AppStore.self) private var store
    let peer: String?
    let name: String
    @State private var connecting = false

    var body: some View {
        Button("Share Screen") {
            guard let peer else { return }
            connecting = true
            Task {
                await store.shareScreen(peer, name: name)
                connecting = false
            }
        }
        .controlSize(.small)
        .tint(nil)
        .disabled(peer == nil || connecting)
        .help(peer == nil
            ? "This Mac does not know where to reach \(name). Add it under Settings → Sync."
            : "Open the screen of \(name) in Screen Sharing. You sign in with your user on that Mac.")
    }
}
