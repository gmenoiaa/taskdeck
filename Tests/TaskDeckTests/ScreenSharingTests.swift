import XCTest
@testable import TaskDeck

final class ScreenSharingTests: XCTestCase {
    func testTheLinkHasTheHostWithoutTheSyncPort() {
        XCTAssertEqual(ScreenSharing.url("desk.tail1.ts.net:47621")?.absoluteString, "vnc://desk.tail1.ts.net")
        XCTAssertEqual(ScreenSharing.url(" deskserver ")?.absoluteString, "vnc://deskserver")
        XCTAssertNil(ScreenSharing.url("me@desk/path"))
        XCTAssertNil(ScreenSharing.url(""))
    }

    func testFindsTheAddressOfTheMac() {
        var desk = PeerStatus()
        desk.machine = "B"
        // One that has not answered yet has no machine id, and is never taken for another.
        let peers = [(address: "laptop", status: PeerStatus()), (address: "desk", status: desk)]
        XCTAssertEqual(ScreenSharing.peer(of: "B", peers: peers), "desk")
        XCTAssertNil(ScreenSharing.peer(of: "C", peers: peers))
    }

    func testARefusedPortNamesTheSetting() {
        let refused = ScreenSharing.explain("nc: connectx to desk port 5900 (tcp) failed: Connection refused", name: "Desk")
        XCTAssertTrue(refused.hasPrefix("Screen Sharing is off on Desk."))
        let silent = ScreenSharing.explain("nc: connectx to desk port 5900 (tcp) failed: Operation timed out", name: "Desk")
        XCTAssertTrue(silent.hasPrefix("Desk did not answer."))
    }
}
