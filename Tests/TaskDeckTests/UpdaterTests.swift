import XCTest
@testable import TaskDeck

final class UpdaterTests: XCTestCase {
    func testVersionsCompareByNumberNotText() {
        XCTAssertTrue(AppVersion.isNewer("1.10.0", build: 1, than: "1.9.0", build: 9))
        XCTAssertTrue(AppVersion.isNewer("2", build: 1, than: "1.99.99", build: 50))
        XCTAssertFalse(AppVersion.isNewer("1.9.0", build: 30, than: "1.10.0", build: 1))
    }

    func testTheSameVersionIsNewerOnlyWithALaterBuild() {
        XCTAssertTrue(AppVersion.isNewer("1.2", build: 5, than: "1.2.0", build: 4))
        XCTAssertFalse(AppVersion.isNewer("1.2.0", build: 4, than: "1.2", build: 4))
        XCTAssertFalse(AppVersion.isNewer("1.2.0", build: 3, than: "1.2.0", build: 4))
    }

    func testAnOlderReleaseIsNeverOffered() {
        XCTAssertFalse(AppVersion.isNewer("1.1.9", build: 100, than: "1.2.0", build: 1))
    }

    private func info(dmg: String = "TaskDeck.dmg", sha: String = String(repeating: "a", count: 64)) -> Data {
        Data(#"{"version":"1.2.0","build":7,"schema":3,"minimumSystem":"14.0","dmg":"\#(dmg)","sha256":"\#(sha)"}"#.utf8)
    }

    func testAReleaseFileIsRead() throws {
        let release = try UpdateFeed.decode(info())
        XCTAssertEqual(release.version, "1.2.0")
        XCTAssertEqual(release.build, 7)
        XCTAssertEqual(release.schema, 3)
    }

    func testADmgNameThatLeavesItsFolderIsRefused() {
        XCTAssertThrowsError(try UpdateFeed.decode(info(dmg: "../../evil.dmg")))
        XCTAssertThrowsError(try UpdateFeed.decode(info(dmg: ".hidden.dmg")))
        XCTAssertThrowsError(try UpdateFeed.decode(info(dmg: "TaskDeck.zip")))
    }

    func testAHashThatIsNotSHA256IsRefused() {
        XCTAssertThrowsError(try UpdateFeed.decode(info(sha: "abc")))
        XCTAssertThrowsError(try UpdateFeed.decode(info(sha: String(repeating: "z", count: 64))))
    }

    func testTheHashOfAFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("abc".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try UpdateCheck.sha256(of: file), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
