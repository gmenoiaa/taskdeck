import XCTest
@testable import TaskDeck

final class RemoteSessionTests: XCTestCase {
    private func status(machine: String?, features: [String] = [PeerFeature.attach]) -> PeerStatus {
        var status = PeerStatus()
        status.machine = machine
        status.features = features
        return status
    }

    func testOnlyPlainHostNamesReachSSH() {
        XCTAssertEqual(RemoteSession.sshHost("deskserver"), "deskserver")
        XCTAssertEqual(RemoteSession.sshHost(" desk.tail1.ts.net:47621 "), "desk.tail1.ts.net")
        XCTAssertEqual(RemoteSession.sshHost("100.75.39.126"), "100.75.39.126")
        XCTAssertNil(RemoteSession.sshHost("desk; rm -rf ~"))
        XCTAssertNil(RemoteSession.sshHost("-oProxyCommand=x"))
        XCTAssertNil(RemoteSession.sshHost("me@desk"))
        XCTAssertNil(RemoteSession.sshHost(""))
    }

    func testAClaudeCodeSessionOpensOverSSHToItsMac() {
        let route = RemoteSession.route(host: "B", runner: ClaudeCodeRunner.id, name: "Desk",
                                        peers: [("laptop", status(machine: "C")), ("desk.ts.net:47621", status(machine: "B"))])
        XCTAssertEqual(route, .ssh(host: "desk.ts.net"))
    }

    func testWhyItCannotOpen() {
        func problem(_ route: RemoteSession.Route) -> String? {
            if case .problem(let text) = route { return text }
            return nil
        }
        let orca = RemoteSession.route(host: "B", runner: OrcaRunner.id, name: "Desk", peers: [("desk", status(machine: "B"))])
        XCTAssertTrue(problem(orca)?.contains("Orca") == true)
        let unknown = RemoteSession.route(host: "B", runner: ClaudeCodeRunner.id, name: "Desk", peers: [("other", status(machine: "C"))])
        XCTAssertTrue(problem(unknown)?.contains("Settings → Sync") == true)
        // An older build would start the whole app on that Mac: never asked.
        let old = RemoteSession.route(host: "B", runner: ClaudeCodeRunner.id, name: "Desk", peers: [("desk", status(machine: "B", features: []))])
        XCTAssertTrue(problem(old)?.contains("too old") == true)
        let odd = RemoteSession.route(host: "B", runner: ClaudeCodeRunner.id, name: "Desk", peers: [("desk;x", status(machine: "B"))])
        XCTAssertTrue(problem(odd)?.contains("plain host name") == true)
    }

    func testTheScriptSendsOnlyTheSessionId() {
        let id = UUID()
        let script = RemoteSession.script(host: "desk", session: id)
        XCTAssertTrue(script.contains("ssh -t "))
        XCTAssertTrue(script.contains("'desk' /Applications/TaskDeck.app/Contents/MacOS/TaskDeck attach \(id.uuidString)"))
        XCTAssertEqual(RemoteSession.scriptName(id), "taskdeck-ssh-\(id.uuidString).command")
    }

    func testAttachFindsOnlyThisMacsClaudeCodeSessions() {
        let claude = AgentSession(worktreeId: "claude-code:abc123@/Users/me/.claude-work", name: "fix", repoName: "repo",
                                  agent: "claude", runner: ClaudeCodeRunner.id)
        let orca = AgentSession(worktreeId: "orca-1", name: "orca", repoName: "repo", agent: "claude", runner: OrcaRunner.id)
        let other = AgentSession(worktreeId: "claude-code:def456", name: "there", repoName: "repo", agent: "claude",
                                 runner: ClaudeCodeRunner.id, host: "another-mac")
        var task = TaskItem(title: "Task")
        task.sessions = [claude, orca, other]
        let snapshot = AppStore.Snapshot(projects: [], tasks: [task])

        guard case .success(let target) = AttachCommand.target(of: claude.id, in: snapshot) else { return XCTFail() }
        XCTAssertEqual(target.short, "abc123")
        XCTAssertEqual(target.home, "/Users/me/.claude-work")
        XCTAssertEqual(errorOf(AttachCommand.target(of: orca.id, in: snapshot)), .notClaudeCode)
        XCTAssertEqual(errorOf(AttachCommand.target(of: other.id, in: snapshot)), .notHere)
        XCTAssertEqual(errorOf(AttachCommand.target(of: UUID(), in: snapshot)), .notHere)
    }

    private func errorOf(_ result: Result<(short: String, home: String), AttachCommand.Problem>) -> AttachCommand.Problem? {
        if case .failure(let problem) = result { return problem }
        return nil
    }

    func testSSHFailuresAreExplained() {
        XCTAssertTrue(RemoteSession.explain(status: 255, error: "ssh: connect to host desk port 22: Connection refused").contains("Remote Login"))
        XCTAssertTrue(RemoteSession.explain(status: 255, error: "me@desk: Permission denied (publickey).").contains("SSH key"))
        XCTAssertTrue(RemoteSession.explain(status: 255, error: "Host key verification failed.").contains("accept its key"))
    }

    func testAMissingKeyOffersToAddIt() {
        XCTAssertTrue(RemoteSession.needsKey("me@desk: Permission denied (publickey,password,keyboard-interactive)."))
        XCTAssertTrue(RemoteSession.needsKey("Received disconnect from 100.1.2.3: Too many authentication failures"))
        XCTAssertFalse(RemoteSession.needsKey("ssh: connect to host desk port 22: Connection refused"))
    }

    func testTheKeyIsAddedWithAPasswordTypedInTheTerminal() {
        let script = RemoteSession.copyKeyScript(host: "desk")
        XCTAssertTrue(script.contains("/usr/bin/ssh-copy-id -i '\(RemoteSession.keyPath).pub' -o PubkeyAuthentication=no 'desk'"))
        XCTAssertTrue(RemoteSession.keyPath.hasSuffix("/.ssh/taskdeck_ed25519"))
    }
}
