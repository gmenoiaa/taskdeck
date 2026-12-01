import XCTest
@testable import TaskDeck

final class KeyShareTests: XCTestCase {
    private let secret = "test-secret-not-a-real-one"

    private final class MemoryKeys: KeyStore {
        var keys: [String: String]
        init(_ keys: [String: String] = [:]) { self.keys = keys }
        func key(_ account: String) -> String? { keys[account] }
        func setKey(_ value: String, account: String) { keys[account] = value }
    }

    private func space(_ kind: TrackerKind) -> Project {
        var project = Project(name: "Space")
        project.kind = kind
        return project
    }

    func testSealedKeysOpenOnlyForTheirRecipient() throws {
        let keys = ["claude-api-key": "sk-test"]
        let sealed = try KeyShare.seal(keys, secret: secret, from: "A", to: "B")
        XCTAssertEqual(KeyShare.open(sealed, secret: secret, from: "A", to: "B"), keys)
        XCTAssertNil(KeyShare.open(sealed, secret: "other", from: "A", to: "B"))
        XCTAssertNil(KeyShare.open(sealed, secret: secret, from: "A", to: "C"))
        XCTAssertNil(KeyShare.open(sealed, secret: secret, from: "C", to: "B"))
        XCTAssertNil(KeyShare.open(Data("garbage".utf8), secret: secret, from: "A", to: "B"))
    }

    func testPairingSecretAndLegacyKeysAreNeverShareable() {
        let redmine = space(.redmine)
        let shareable = KeyShare.shareable(spaces: [redmine, space(.other)])
        XCTAssertEqual(shareable, [Claude.keyAccount, PushoverChannel.userAccount, PushoverChannel.tokenAccount, redmine.keychainAccount])
        XCTAssertFalse(KeyShare.isShareableKind(PeerAuth.secretAccount))
        XCTAssertFalse(KeyShare.isShareableKind(Claude.legacyKeyAccount(redmine)))
    }

    func testGiverGivesOnlyShareableKeysItHas() {
        let redmine = space(.redmine)
        let store = MemoryKeys([PeerAuth.secretAccount: "pairing", Claude.keyAccount: "sk-test",
                                Claude.legacyKeyAccount(redmine): "old", redmine.keychainAccount: ""])
        let given = KeyShare.giving(asked: [PeerAuth.secretAccount, Claude.keyAccount, Claude.legacyKeyAccount(redmine),
                                            redmine.keychainAccount, "apikey-unknown"],
                                    shareable: KeyShare.shareable(spaces: [redmine]), store: store)
        XCTAssertEqual(given, [Claude.keyAccount: "sk-test"])
    }

    func testReceiverFillsGapsOnly() {
        let a = space(.redmine), b = space(.jira)
        let store = MemoryKeys([Claude.keyAccount: "mine"])
        let written = KeyShare.accept([Claude.keyAccount: "theirs", a.keychainAccount: "key-a", b.keychainAccount: "key-b",
                                       PeerAuth.secretAccount: "stolen", "apikey-unknown": "x"],
                                      shareable: KeyShare.shareable(spaces: [a, b]), keptEmpty: [b.keychainAccount], store: store)
        XCTAssertEqual(written, [a.keychainAccount])
        XCTAssertEqual(store.keys, [Claude.keyAccount: "mine", a.keychainAccount: "key-a"])
    }

    func testMissingLeavesOutKeptEmptyAndSetKeys() {
        let a = space(.github), b = space(.redmine)
        let store = MemoryKeys([Claude.keyAccount: "sk-test", a.keychainAccount: ""])
        let missing = KeyShare.missing(shareable: KeyShare.shareable(spaces: [a, b]), keptEmpty: [PushoverChannel.userAccount], store: store)
        XCTAssertEqual(Set(missing), [PushoverChannel.tokenAccount, a.keychainAccount, b.keychainAccount])
    }
}
