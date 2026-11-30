import Foundation
import AppKit

/// Opening a session that runs on another Mac: in a terminal here, over SSH to that Mac, where
/// `TaskDeck attach` shows it. SSH is the only way in, with its own login: the sync channel carries
/// data and never commands, so the pairing secret can never run anything on another Mac.
enum RemoteSession {
    /// Where the installed app's command sits on the other Mac.
    static let command = "/Applications/TaskDeck.app/Contents/MacOS/TaskDeck"

    enum Route: Equatable {
        case ssh(host: String)
        case problem(String)
    }

    /// The Mac's tailnet name as typed under Settings → Sync, without the sync port: what SSH
    /// connects to. Nil for anything but a plain host name, since it goes into a shell line.
    static func sshHost(_ peer: String) -> String? {
        var host = peer.trimmingCharacters(in: .whitespaces)
        if let colon = host.lastIndex(of: ":"), host[host.index(after: colon)...].allSatisfy(\.isNumber) {
            host = String(host[..<colon])
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        guard !host.isEmpty, host.count <= 253, !host.hasPrefix("-"),
              host.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return host
    }

    /// How a session on Mac `host` (named `name` for people) opens from here, given the Macs this
    /// one syncs with and what each said about itself.
    static func route(host: String?, runner: String, name: String, peers: [(address: String, status: PeerStatus)]) -> Route {
        guard runner == ClaudeCodeRunner.id else {
            return .problem("This session runs in \(runner == OrcaRunner.id ? "Orca" : runner) on \(name), so it can only be opened there.")
        }
        guard let peer = peers.first(where: { $0.status.machine == host && host != nil }) else {
            return .problem("This Mac does not sync with \(name) itself, so it does not know where to reach it. Add \(name) under Settings → Sync.")
        }
        guard peer.status.features.contains(PeerFeature.attach) else {
            return .problem("TaskDeck on \(name) is too old to open its sessions from another Mac. Update it there first.")
        }
        guard let address = sshHost(peer.address) else {
            return .problem("“\(peer.address)” under Settings → Sync is not a plain host name, so SSH cannot be pointed at it.")
        }
        return .ssh(host: address)
    }

    /// The script a terminal runs to show the session: SSH with a terminal of its own, and the
    /// session id as the only thing sent.
    static func script(host: String, session: UUID) -> String {
        ["#!/bin/zsh -l",
         (["ssh", "-t"] + keyOptions.map(Sessions.shellQuoted) + [Sessions.shellQuoted(host), command, "attach", session.uuidString])
            .joined(separator: " "),
         // A refusal stays readable instead of the window closing on it.
         "code=$?; [ $code -ne 0 ] && { echo; echo \"SSH ended with status $code. Settings → Sync → Test SSH says why.\"; read -k1 -s; }",
         ""].joined(separator: "\n")
    }

    static func scriptName(_ session: UUID) -> String { "taskdeck-ssh-\(session.uuidString).command" }

    /// TaskDeck's own SSH key, without a passphrase: SSH runs here with nobody at the keyboard.
    /// Kept apart from the user's keys, so adding it to another Mac grants nothing else.
    static var keyPath: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/taskdeck_ed25519").path
    }

    /// Options for every SSH call: only TaskDeck's key once it exists. Offering every key in the
    /// agent first can use up the server's tries before this one comes up.
    static var keyOptions: [String] {
        FileManager.default.fileExists(atPath: keyPath) ? ["-i", keyPath, "-o", "IdentitiesOnly=yes"] : []
    }

    /// Makes TaskDeck's key unless it exists.
    static func makeKey(comment: String) async throws {
        guard !FileManager.default.fileExists(atPath: keyPath) else { return }
        let folder = (keyPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let reply = try await Shell.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", comment, "-f", keyPath],
                                        timeout: 30)
        guard reply.status == 0 else { throw ToolFailure.failed(Shell.message(reply, tool: "ssh-keygen")) }
    }

    /// Adds TaskDeck's key to the other Mac's authorized_keys, in a terminal: that Mac's password is
    /// typed there, once, and never passes through TaskDeck. Key logins are off for this one
    /// connection, so the keys in the agent cannot use up the tries before the password is asked.
    static func copyKeyScript(host: String) -> String {
        ["#!/bin/zsh -l",
         "echo 'Adding TaskDeck’s SSH key to \(host). Type your password on that Mac when asked.'",
         "echo",
         "/usr/bin/ssh-copy-id -i \(Sessions.shellQuoted(keyPath + ".pub")) -o PubkeyAuthentication=no \(Sessions.shellQuoted(host))",
         "code=$?",
         "echo",
         "if [ $code -eq 0 ]; then echo 'Done. Back in TaskDeck, click Test SSH.'; else echo \"ssh-copy-id ended with status $code.\"; fi",
         "read -k1 -s",
         ""].joined(separator: "\n")
    }
}

extension AppStore {
    func remoteRoute(of session: AgentSession) -> RemoteSession.Route {
        RemoteSession.route(host: session.host, runner: session.runnerId, name: hostName(session.host),
                            peers: syncPeers.map { ($0, peerStatus[$0] ?? PeerStatus()) })
    }

    /// Opens the other Mac's session in a terminal here, or brings forward the one already showing it.
    func openRemote(_ session: AgentSession) async {
        switch remoteRoute(of: session) {
        case .problem(let text):
            let alert = NSAlert()
            alert.messageText = "Cannot open “\(session.name)” from here"
            alert.informativeText = text
            alert.runModal()
        case .ssh(let host):
            let name = RemoteSession.scriptName(session.id)
            if await AttachedTerminal.focus(script: name, claude: nil) { return }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            do {
                try RemoteSession.script(host: host, session: session.id).write(to: file, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            } catch {
                return
            }
            NSWorkspace.shared.open(file)
        }
    }

    /// Whether SSH to the Mac `peer` works without a password and reaches a TaskDeck that can
    /// attach, in words for the settings.
    func testSSH(_ peer: String) async -> SSHCheck {
        guard let host = RemoteSession.sshHost(peer) else { return SSHCheck(ok: false, text: "Not a plain host name.") }
        // Only a build that said it has `attach` is asked for it: an older one would start the
        // whole app on that Mac. Before that, SSH itself is all there is to test.
        let canAttach = peerStatus[peer]?.features.contains(PeerFeature.attach) == true
        let remote = canAttach ? [RemoteSession.command, "attach", "--check"] : ["true"]
        let reply: Shell.Result
        do {
            reply = try await Shell.run("/usr/bin/ssh", ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8"]
                                        + RemoteSession.keyOptions + [host] + remote, timeout: 20)
        } catch {
            return SSHCheck(ok: false, text: error.localizedDescription)
        }
        let out = String(data: reply.out, encoding: .utf8) ?? ""
        if reply.status == 0, !canAttach {
            return SSHCheck(ok: false, text: peerStatus[peer]?.machine == nil
                ? "SSH works. Sync with this Mac once, then test again."
                : "SSH works, but TaskDeck on that Mac is too old to open its sessions: update it there.")
        }
        if reply.status == 0, out.contains(AttachCommand.checkReply) { return SSHCheck(ok: true, text: "Ready: its sessions open from here.") }
        let err = (String(data: reply.err, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return SSHCheck(ok: false, text: RemoteSession.explain(status: reply.status, error: err),
                        needsKey: RemoteSession.needsKey(err))
    }

    /// Makes TaskDeck's key if needed and opens a terminal that adds it to the Mac `peer`.
    func addKey(to peer: String) async -> String? {
        guard let host = RemoteSession.sshHost(peer) else { return "Not a plain host name." }
        do {
            try await RemoteSession.makeKey(comment: "TaskDeck on \(machineName)")
        } catch {
            return "Could not make an SSH key: \(error.localizedDescription)"
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("taskdeck-add-key.command")
        do {
            try RemoteSession.copyKeyScript(host: host).write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        } catch {
            return error.localizedDescription
        }
        NSWorkspace.shared.open(file)
        return nil
    }
}

/// How "Test SSH" went, and whether adding this Mac's key is the fix.
struct SSHCheck: Equatable {
    var ok: Bool
    var text: String
    var needsKey = false
}

extension RemoteSession {
    static func needsKey(_ error: String) -> Bool {
        let lower = error.lowercased()
        return lower.contains("permission denied") || lower.contains("too many authentication failures")
    }

    /// What a failed `ssh` means, in words for the settings.
    static func explain(status: Int32, error: String) -> String {
        let lower = error.lowercased()
        if lower.contains("connection refused") {
            return "Connection refused: turn on System Settings → General → Sharing → Remote Login on that Mac."
        }
        if needsKey(error) {
            return "That Mac does not know this Mac's SSH key yet. Add it with the button; you type that Mac's password once."
        }
        if lower.contains("host key verification failed") {
            return "SSH does not know that Mac yet: run “ssh <its name>” once in Terminal and accept its key."
        }
        if lower.contains("timed out") || lower.contains("could not resolve") {
            return "No answer: check that the Mac is awake and on Tailscale."
        }
        if status == 127 || lower.contains("no such file") {
            return "TaskDeck is not installed in /Applications on that Mac."
        }
        if lower.contains("usage: taskdeck") || status == 2 {
            return "TaskDeck on that Mac is too old: update it there first."
        }
        return error.isEmpty ? "SSH ended with status \(status)." : String(error.prefix(300))
    }
}
