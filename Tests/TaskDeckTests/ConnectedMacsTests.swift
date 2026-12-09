import XCTest
@testable import TaskDeck

final class ConnectedMacsTests: XCTestCase {
    func testNothingWithNoMac() {
        XCTAssertNil(ConnectedMacs.title([]))
    }

    func testNamesTheOnlyMac() {
        XCTAssertEqual(ConnectedMacs.title(["Mac mini"]), "Connected to Mac mini")
    }

    func testCountsSeveral() {
        XCTAssertEqual(ConnectedMacs.title(["Mac mini", "MacBook Pro"]), "Connected to 2 Macs")
    }
}
