import XCTest
@testable import TaskDeck

final class TerminalAppTests: XCTestCase {
    func testOffersOnlyTerminalsAmongTheAppsThatOpenAScript() {
        let offered = TerminalApp.offered(openers: [
            "com.apple.TextEdit", "com.mitchellh.ghostty", "com.apple.Terminal", "com.google.Chrome",
        ])
        XCTAssertEqual(offered.map(\.id), ["com.apple.Terminal", "com.mitchellh.ghostty"])
    }

    func testLeavesOutATerminalThatDoesNotOpenScripts() {
        XCTAssertEqual(TerminalApp.offered(openers: ["com.apple.Terminal"]).map(\.name), ["Terminal"])
        XCTAssertTrue(TerminalApp.offered(openers: []).isEmpty)
    }

    func testKnownTerminalsHaveDistinctIds() {
        XCTAssertEqual(Set(TerminalApp.known.map(\.id)).count, TerminalApp.known.count)
    }
}
