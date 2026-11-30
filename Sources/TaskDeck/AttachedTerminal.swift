import Foundation
import AppKit

/// A terminal window already showing a Claude Code session, found from the running processes, so
/// opening the session again brings that window forward instead of attaching a second one.
enum AttachedTerminal {
    struct Process: Equatable {
        var pid: pid_t
        var parent: pid_t
        /// "ttys003"; "??" for none.
        var tty: String
        var command: String
    }

    /// `ps -axo pid=,ppid=,tty=,args=`, one process per line.
    static func parse(_ text: String) -> [Process] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4, let pid = pid_t(parts[0]), let parent = pid_t(parts[1]) else { return nil }
            return Process(pid: pid, parent: parent, tty: String(parts[2]),
                           command: parts[3].trimmingCharacters(in: .whitespaces))
        }
    }

    /// The process showing session `short` in a terminal: the script TaskDeck opened for it, or a
    /// `claude attach <short>` typed by hand.
    static func attachment(of short: String, in processes: [Process]) -> Process? {
        attachment(script: "taskdeck-attach-\(short).command", claude: short, in: processes)
    }

    /// The process running `script` in a terminal, or `claude attach <claude>` when given.
    static func attachment(script: String, claude short: String?, in processes: [Process]) -> Process? {
        processes.first { process in
            guard process.tty != "??" else { return false }
            if process.command.contains(script) { return true }
            guard let short else { return false }
            let words = process.command.split(separator: " ")
            guard let at = words.firstIndex(of: "attach"), at > 0, at + 1 < words.count else { return false }
            return words[at - 1].hasSuffix("claude") && words[at + 1] == Substring(short)
        }
    }

    /// Brings forward the terminal window attached to session `short`. False when there is none,
    /// so the caller opens one.
    static func focus(short: String) async -> Bool {
        await focus(script: "taskdeck-attach-\(short).command", claude: short)
    }

    /// Brings forward the terminal running `script` (or `claude attach <claude>`). False when none does.
    static func focus(script: String, claude short: String?) async -> Bool {
        guard let reply = try? await Shell.run("/bin/ps", ["-axo", "pid=,ppid=,tty=,args="], timeout: 10),
              reply.status == 0, let text = String(data: reply.out, encoding: .utf8) else { return false }
        let processes = parse(text)
        guard let found = attachment(script: script, claude: short, in: processes),
              let app = await MainActor.run(body: { owningApp(of: found, in: processes) }) else { return false }
        let tty = "/dev/" + found.tty
        // Terminal and iTerm can pick the tab by its tty; any other terminal is only brought forward.
        let script: String?
        switch app.bundleIdentifier {
        case "com.apple.Terminal":
            script = """
            on run argv
                tell application "Terminal"
                    repeat with w in windows
                        repeat with t in tabs of w
                            if tty of t is item 1 of argv then
                                set selected of t to true
                                set index of w to 1
                                activate
                                return "found"
                            end if
                        end repeat
                    end repeat
                end tell
            end run
            """
        case "com.googlecode.iterm2":
            script = """
            on run argv
                tell application "iTerm2"
                    repeat with w in windows
                        repeat with t in tabs of w
                            repeat with s in sessions of t
                                if tty of s is item 1 of argv then
                                    select w
                                    select t
                                    select s
                                    activate
                                    return "found"
                                end if
                            end repeat
                        end repeat
                    end repeat
                end tell
            end run
            """
        default:
            script = nil
        }
        if let script, let reply = try? await Shell.run("/usr/bin/osascript", ["-e", script, tty], timeout: 10),
           String(data: reply.out, encoding: .utf8)?.contains("found") == true {
            return true
        }
        // Not allowed to script the terminal, or another terminal: its app at least comes forward.
        return await MainActor.run { app.activate() }
    }

    /// The app the process runs in: the first of its ancestors that is an app with windows.
    @MainActor
    private static func owningApp(of process: Process, in processes: [Process]) -> NSRunningApplication? {
        let parents = Dictionary(processes.map { ($0.pid, $0.parent) }, uniquingKeysWith: { first, _ in first })
        var pid = process.parent
        for _ in 0..<20 where pid > 1 {
            if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular { return app }
            guard let next = parents[pid] else { return nil }
            pid = next
        }
        return nil
    }
}
