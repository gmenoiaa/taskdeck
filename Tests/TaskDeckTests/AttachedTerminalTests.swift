import XCTest
@testable import TaskDeck

final class AttachedTerminalTests: XCTestCase {
    private let ps = """
      501     1 ??       /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal
      610   501 ttys003  login -pf me
      611   610 ttys003  /bin/zsh -l /var/folders/x/T/taskdeck-attach-a1b2c3d4.command
      612   611 ttys003  /opt/homebrew/bin/claude attach a1b2c3d4
      700   610 ttys004  /opt/homebrew/bin/claude attach ffff0000
      800     1 ??       /opt/homebrew/bin/claude --bg-pty-host /tmp/x.sock -- claude attach 99999999
      900   610 ttys005  vim attach 12345678
    """

    func testReadsTheProcessList() {
        let processes = AttachedTerminal.parse(ps)
        XCTAssertEqual(processes.count, 7)
        XCTAssertEqual(processes[2], .init(pid: 611, parent: 610, tty: "ttys003",
                                           command: "/bin/zsh -l /var/folders/x/T/taskdeck-attach-a1b2c3d4.command"))
    }

    func testFindsTheScriptTaskDeckOpened() {
        XCTAssertEqual(AttachedTerminal.attachment(of: "a1b2c3d4", in: AttachedTerminal.parse(ps))?.pid, 611)
    }

    func testFindsAnAttachTypedByHand() {
        XCTAssertEqual(AttachedTerminal.attachment(of: "ffff0000", in: AttachedTerminal.parse(ps))?.pid, 700)
    }

    func testIgnoresProcessesWithoutATerminalAndOtherCommands() {
        let processes = AttachedTerminal.parse(ps)
        XCTAssertNil(AttachedTerminal.attachment(of: "99999999", in: processes))
        XCTAssertNil(AttachedTerminal.attachment(of: "12345678", in: processes))
        XCTAssertNil(AttachedTerminal.attachment(of: "a1b2", in: processes))
    }
}
