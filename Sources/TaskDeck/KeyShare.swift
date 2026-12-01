import Foundation
import CryptoKit

/// Where keys are read and written: the Keychain in the app, a dictionary in the tests.
protocol KeyStore {
    func key(_ account: String) -> String?
    func setKey(_ value: String, account: String)
}

struct SystemKeyStore: KeyStore {
    func key(_ account: String) -> String? { Keychain.get(account: account) }
    func setKey(_ value: String, account: String) { Keychain.set(value, account: account) }
}

/// Filling in the keys a Mac lacks from the user's other Macs, during sync. Only fills gaps: a
/// key already set is never replaced. Keys never enter the synced records or `data.json`: each
/// Mac names the accounts it lacks (`PeerMessage.wantsKeys`), and the other answers with those
/// values sealed for it (`PeerMessage.keys`), which go straight to the Keychain.
enum KeyShare {
    /// Per Mac, in `UserDefaults`: whether this Mac asks for keys and gives them.
    static let enabledDefault = "shareKeys"
    /// Per Mac: shareable accounts the user cleared here, which this Mac must not ask for again.
    static let keptEmptyDefault = "keysKeptEmpty"

    /// The keys that belong to the whole app. Everything else shareable is a space's tracker key.
    /// The pairing secret is deliberately not here: it is the pairing itself.
    static let appAccounts = [Claude.keyAccount, PushoverChannel.userAccount, PushoverChannel.tokenAccount]
    private static let spacePrefix = "apikey-"

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledDefault) }
        set { UserDefaults.standard.set(newValue, forKey: enabledDefault) }
    }

    static var keptEmpty: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: keptEmptyDefault) ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: keptEmptyDefault) }
    }

    /// The accounts that may cross, given the spaces this Mac knows. Checked by the Mac that gives
    /// and again by the Mac that receives, so neither trusts the other's list.
    static func shareable(spaces: [Project]) -> Set<String> {
        Set(appAccounts).union(spaces.filter { $0.kind != .other }.map(\.keychainAccount))
    }

    /// Whether an account is of a shareable kind at all, without knowing the spaces: for marking
    /// a cleared key in `Keychain.set`.
    static func isShareableKind(_ account: String) -> Bool {
        appAccounts.contains(account) || account.hasPrefix(spacePrefix)
    }

    /// Called by `Keychain.set`. Clearing a key that was set marks it kept empty, so a Mac where
    /// the user removed a key does not get it back on the next sync. A space saved without ever
    /// having a key is not marked: nothing was cleared. Setting a value unmarks it.
    static func noteSet(_ value: String, account: String, previous: String?) {
        guard isShareableKind(account) else { return }
        var kept = keptEmpty
        if value.isEmpty {
            guard !(previous ?? "").isEmpty else { return }
            kept.insert(account)
        } else {
            guard kept.contains(account) else { return }
            kept.remove(account)
        }
        keptEmpty = kept
    }

    /// The shareable accounts this Mac has no key for and the user did not clear on purpose.
    static func missing(shareable: Set<String>, keptEmpty: Set<String>, store: KeyStore) -> [String] {
        shareable.subtracting(keptEmpty).filter { (store.key($0) ?? "").isEmpty }.sorted()
    }

    /// What this Mac gives for what another asked: only shareable accounts it has a key for.
    static func giving(asked: [String], shareable: Set<String>, store: KeyStore) -> [String: String] {
        var out: [String: String] = [:]
        for account in Set(asked) where shareable.contains(account) {
            if let value = store.key(account), !value.isEmpty { out[account] = value }
        }
        return out
    }

    /// Writes the keys that came in and pass the check here: shareable on this Mac, still missing
    /// at this moment, and not cleared here on purpose. Returns the accounts written.
    @discardableResult
    static func accept(_ keys: [String: String], shareable: Set<String>, keptEmpty: Set<String>, store: KeyStore) -> [String] {
        var written: [String] = []
        for (account, value) in keys.sorted(by: { $0.key < $1.key }) {
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, shareable.contains(account), !keptEmpty.contains(account),
                  (store.key(account) ?? "").isEmpty else { continue }
            store.setKey(value, account: account)
            written.append(account)
        }
        return written
    }

    // MARK: Sealing

    /// A key for one direction, from one Mac to another. Sync is already signed and Tailscale
    /// encrypts it; this keeps the keys unreadable even so, and a payload sealed for one Mac
    /// cannot be opened as if it were meant for another.
    private static func sealingKey(secret: String, from sender: String, to recipient: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(secret.utf8)),
                               salt: Data("taskdeck-keys-v1".utf8),
                               info: Data("\(sender)>\(recipient)".utf8),
                               outputByteCount: 32)
    }

    static func seal(_ keys: [String: String], secret: String, from sender: String, to recipient: String) throws -> Data {
        let plain = try JSONEncoder().encode(keys)
        let box = try ChaChaPoly.seal(plain, using: sealingKey(secret: secret, from: sender, to: recipient))
        return box.combined
    }

    /// Nil when the payload was not sealed with this secret, from that sender, for that recipient.
    static func open(_ sealed: Data, secret: String, from sender: String, to recipient: String) -> [String: String]? {
        guard let box = try? ChaChaPoly.SealedBox(combined: sealed),
              let plain = try? ChaChaPoly.open(box, using: sealingKey(secret: secret, from: sender, to: recipient)) else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: plain)
    }

    // MARK: Words

    /// What an account is, for the settings.
    static func label(_ account: String, spaces: [Project]) -> String {
        switch account {
        case Claude.keyAccount: return "Claude API key"
        case PushoverChannel.userAccount: return "Pushover user key"
        case PushoverChannel.tokenAccount: return "Pushover application token"
        default:
            if let space = spaces.first(where: { $0.keychainAccount == account }) { return "\(space.name) key" }
            return "Key of a deleted space"
        }
    }
}

/// The last keys filled in from another Mac, for the settings.
struct KeysArrival: Equatable {
    var from: String
    var accounts: [String]
    var at: Date
}
