# Plan: share missing keys between paired Macs

## What it does

A Mac that lacks a key another paired Mac has gets it on the next sync, so setting up a second
Mac no longer means pasting every tracker key and the Claude API key again. Version 1 only
**fills gaps**: it never replaces a key already set, and does not pass on a changed or removed
key.

Off by default, one toggle per Mac: **Share keys with my other Macs**.

## Which keys

| Keychain account | Shared | Why |
| --- | --- | --- |
| `apikey-<space id>` (Redmine, Jira, GitHub tracker key) | Yes | Belongs to the space, which already syncs. Space ids are the same on every Mac, so the account name is too |
| `claude-api-key` | Yes | One key for the whole app |
| `pushover-user`, `pushover-token` | Yes | Same phone, same Pushover account |
| `sync-secret` | **Never** | It is the pairing itself |
| `claude-<space id>` (legacy) | No | Moved to `claude-api-key` at launch; nothing new is written there |
| GitHub accounts (`gh`), Claude Code logins | No, and not ours | They live in `gh` and in each Claude home, not in our Keychain service |

The list is a fixed allowlist in code (`KeyShare.shareable`), checked on **both** sides: the
giver only gives allowlisted accounts, and the receiver only writes allowlisted ones. A space key
counts only when the space exists on that Mac.

## Security model

- **Same channel as sync.** Keys travel inside the existing signed `/sync` round trip: Tailscale
  only, HMAC with the pairing secret, time window, nonce, replay check. No new route, so nothing
  in `PeerServer` changes.
- **Sealed on top of Tailscale.** Keys are encrypted at the app level with a key derived from
  the pairing secret:
  `HKDF<SHA256>(ikm: secret, salt: "taskdeck-keys-v1", info: "<sender machine id>><recipient machine id>")`
  → `ChaChaPoly.seal(json)`. Because the derived key names the recipient, a sealed payload
  captured on its way to one Mac cannot be opened as if meant for another. The signature already
  covers the body, so tampering is caught before decryption.
- **Never stored.** Keys are not in `SyncDocument`, never pass through `mergeIn`, and are not
  written to `data.json` or the log. `PeerMessage` is not persisted anywhere. Received values go
  straight to `Keychain.set`.
- **Only what was asked for.** A Mac lists the accounts it lacks (`wantsKeys`, names only; space
  ids are not secret). The other Mac answers only those.
- **What the pairing secret now unlocks.** With the toggle on, anyone holding the pairing secret
  who can reach the Mac over the tailnet can ask for its keys. The settings text says so. Sealing
  each key to one approved Mac's own public key (Curve25519) would close that gap; that is
  deliberately left for later (see "Later").

## Protocol

New optional fields on `PeerMessage` (Codable ignores unknown keys, so older builds read past
them and never send `wantsKeys`):

```swift
/// Shareable Keychain accounts this Mac lacks and has not kept empty on purpose. Names only.
var wantsKeys: [String]?
/// The keys the other Mac asked for, sealed for it (`KeyShare.seal`).
var keys: Data?
```

`PeerFeature.keys` is added to `PeerFeature.mine`. It is not needed for correctness, since a Mac
only gives when asked, but it lets the settings say "<Mac>'s TaskDeck is too old to share keys".

One sync round trip, Mac A asking Mac B:

1. **A's request** carries `wantsKeys` (what A lacks), and `keys` sealed for B, holding what B
   asked for in its previous answer (`PeerStatus.wantsKeys`) that A has. Only if A's toggle is on.
2. **B answers**: it writes the keys from A that pass the receiver check, seals for A the keys
   A asked for that B has, and lists its own `wantsKeys`. Only if B's toggle is on.
3. **A, on the reply**, writes what passes the check and remembers B's `wantsKeys`. If A has any
   of them, it syncs B once more right away instead of waiting two minutes. That happens once;
   it does not loop, because the next answer no longer asks for them.

This covers a Mac that can only be reached and never reaches out: it states its wants in its
answers and gets the keys on the next request.

Receiver check, per account: allowlisted here, still missing here at the moment of writing, not
kept empty here, and toggle on. It never replaces a key that is already set.

## "Kept empty on purpose"

A Mac on which the user cleared a key (for example, no Claude key on a work Mac) must not get it
back on the next sync. `Keychain.set` clearing a shareable account that had a value adds it to a
`keysKeptEmpty` list in `UserDefaults`; setting a value removes it. Saving a space that never had
a key does not mark it: nothing was cleared. A Mac never asks for a key on
that list. The settings list those keys with **Fill In from Other Macs**, which clears the list.

This is also how a changed key is passed on in version 1: paste it on one Mac, clear it on the
others, then click Fill In from Other Macs.

## Per-Mac state

All in `UserDefaults`, not in `data.json`, like the updater settings. **No `SyncSchema` raise**:
no saved field is added and none changes meaning.

- `shareKeys: Bool`: the toggle.
- `keysKeptEmpty: [String]`.

In memory: `PeerStatus.wantsKeys: [String]`, and `AppStore.keysArrived` (from which Mac, which
accounts, when) for the settings.

## Also fixed: keys left behind by a space deleted on another Mac

`delete(project:)` removes the space's Keychain items, but a deletion that arrives through
`mergeIn` → `adopt` only swaps `projects`, so the key stays in this Mac's Keychain. This matters
more once keys travel. In `mergeIn`, the spaces present before `adopt` and gone after it have
`keychainAccount` and `Claude.legacyKeyAccount` deleted, the same as a local delete.

## Changes, file by file

1. **`Sources/TaskDeck/KeyShare.swift`** (new)
   - `shareable(projects:) -> Set<String>`: the allowlist.
   - `missing(projects:) -> [String]`: shareable, not in the Keychain, not kept empty.
   - `seal(_ keys: [String: String], secret:, from:, to:) -> Data` and
     `open(_:secret:from:to:) -> [String: String]?`.
   - `accept(_ keys: [String: String], projects:) -> Int`: the receiver check, then
     `Keychain.set`. Returns how many it wrote.
   - `keptEmpty` read/write and `enabled` (UserDefaults).
2. **`PeerProtocol.swift`**: the two `PeerMessage` fields and `PeerFeature.keys`.
3. **`PeerSync.swift`**
   - `syncNow`: add `wantsKeys` and sealed `keys` to the request; on the reply, accept the keys,
     store `wantsKeys` and `keysReceived` in `PeerStatus`, and do the one immediate re-sync.
   - `answer`: after `check`, accept the incoming keys, seal the asked-for ones for
     `message.machine`, and add this Mac's `wantsKeys`. Nothing key-related when `check` fails or
     sync is off.
   - `mergeIn`: delete the Keychain items of spaces removed by the merge.
4. **`Redmine.swift`** (`Keychain.set`): update `keysKeptEmpty` for shareable accounts. A comment
   explains why the hook is here (every settings field writes through it).
5. **`SyncSettingsView.swift`**
   - New section **Keys**: the toggle; per peer "Got 2 keys from <Mac> at 10:42" or "too old to
     share keys"; the kept-empty list with **Fill In from Other Macs**.
   - Replace "Keys and tokens never leave the Keychain." with what is actually true.
   - Caption, in the app's plain style: *"When this is on, this Mac asks your other Macs for the
     keys it lacks and gives them the ones they lack: each space's tracker key, the Claude API key
     and the Pushover keys. They go only to Macs with the same pairing secret, encrypted with it,
     and are written straight to the Keychain. A key already set is never replaced, and a key you
     cleared here is not filled in again. The pairing secret, GitHub accounts and Claude Code
     logins stay on each Mac. Anyone with the pairing secret on your tailnet could ask for these
     keys, so keep it private."*
6. **`PeerCommand.swift`**: no change. The file peer sends `features: nil`, never asks and never
   gives, which is right: it has no Keychain of its own.
7. **`Tests/TaskDeckTests/KeyShareTests.swift`** (new)
   - seal then open round trip;
   - open fails with another secret, another recipient, or another sender;
   - `sync-secret`, legacy accounts and keys of unknown spaces are never shareable, on either side;
   - `accept` does not replace an existing key and skips kept-empty accounts (Keychain calls behind
     a small protocol so the tests use an in-memory store, not the real Keychain).
8. **`CLAUDE.md`**: add under the sync bullets that keys cross only through `KeyShare`, sealed,
   only on request, never in records or `data.json`, and that the allowlist is the place to add a
   new shareable key.

## Verifying

- `swift build` and `swift test`.
- `./build.sh --install --open` on both Macs (both must have this build).
- What I cannot check myself, the user confirms on two real Macs:
  1. Toggle on on both. Remove the Claude key on Mac B by deleting its Keychain item in Keychain
     Access (not by clearing the field, which would mark it kept empty). Within one sync, B
     has it again and the settings row says "Got 1 key from A".
  2. Clear the field on B: it stays empty across several syncs.
  3. Toggle off on A: B gets nothing.
  4. Delete a space on A: after sync, its `apikey-<id>` item is gone from B's Keychain.
- The settings UI changes are not verified visually until the user sends a screenshot.

## Later (not in this version)

- **Passing on changed keys.** A synced record of `account → date set`, holding no values and no
  hashes (a hash of a short key can be guessed). A newer date elsewhere means "ask for it".
- **Sealing to one Mac's key pair.** Each Mac makes a Curve25519 key pair (private half in the
  Keychain). Public keys are swapped and approved once in Sync settings, and keys are sealed to
  the recipient's public key. A leaked pairing secret alone would then no longer be enough.
