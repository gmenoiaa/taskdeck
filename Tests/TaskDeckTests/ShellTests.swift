import XCTest
@testable import TaskDeck

final class ShellTests: XCTestCase {
    func testReturnsOutputAndStatus() async throws {
        let result = try await Shell.run("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"])
        XCTAssertEqual(result.status, 3)
        XCTAssertEqual(String(data: result.out, encoding: .utf8), "out\n")
        XCTAssertEqual(String(data: result.err, encoding: .utf8), "err\n")
        XCTAssertFalse(result.timedOut)
    }

    func testReadsOutputLargerThanAPipe() async throws {
        let result = try await Shell.run("/bin/sh", ["-c", "head -c 300000 /dev/zero"])
        XCTAssertEqual(result.out.count, 300_000)
    }

    /// A command that leaves a process holding its output must still be answered once it exits.
    func testDoesNotWaitForAProcessLeftBehind() async throws {
        let started = Date()
        let result = try await Shell.run("/bin/sh", ["-c", "sleep 20 & echo done"])
        XCTAssertEqual(String(data: result.out, encoding: .utf8), "done\n")
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testEndsACommandPastItsLimit() async throws {
        let started = Date()
        let result = try await Shell.run("/bin/sh", ["-c", "exec sleep 20"], timeout: 1)
        XCTAssertTrue(result.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }
}
