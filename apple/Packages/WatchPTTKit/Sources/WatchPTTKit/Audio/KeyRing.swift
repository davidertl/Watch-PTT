import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Thread-safe store of the AES keys of groups and private calls
/// (PROTOCOL 9.5). Written by the radio session (control messages),
/// read by the transmit path (current key) and the receive path (key by
/// `keyId`).
///
/// For each group / peer the newest key is the current one; the previous
/// key is kept as well so that frames sealed just before a key change
/// (`group_key`, new `call_ready`) can still be decrypted.
public final class KeyRing: @unchecked Sendable {
    struct Entry {
        let keyId: UInt8
        let key: SymmetricKey
    }

    private static let keptKeys = 2

    private struct State {
        var groups: [Int: [Entry]] = [:]
        var peers: [Int: [Entry]] = [:]
    }

    private let state = Locked(State())

    public init() {}

    // MARK: Groups

    /// Stores a group key (from `joined` or `group_key`).
    public func setGroupKey(group: Int, keyId: UInt8, key: Data) {
        guard let symmetric = try? AudioCrypto.makeKey(key) else { return }
        state.withLock { s in
            s.groups[group] = Self.inserting(Entry(keyId: keyId, key: symmetric), into: s.groups[group] ?? [])
        }
    }

    /// Removes all keys of a group (after `left`).
    public func removeGroup(_ group: Int) {
        state.withLock { _ = $0.groups.removeValue(forKey: group) }
    }

    /// The current key of a group for transmitting.
    public func currentGroupKey(_ group: Int) -> (keyId: UInt8, key: SymmetricKey)? {
        state.withLock { s in s.groups[group]?.first.map { ($0.keyId, $0.key) } }
    }

    /// The key of a group with the given `keyId` for receiving.
    public func groupKey(_ group: Int, keyId: UInt8) -> SymmetricKey? {
        state.withLock { s in s.groups[group]?.first { $0.keyId == keyId }?.key }
    }

    public func hasGroupKey(_ group: Int) -> Bool {
        currentGroupKey(group) != nil
    }

    // MARK: Private calls

    /// Stores the pair key of a private call with `number` (from `call_ready`).
    public func setPrivateKey(number: Int, keyId: UInt8, key: Data) {
        guard let symmetric = try? AudioCrypto.makeKey(key) else { return }
        state.withLock { s in
            s.peers[number] = Self.inserting(Entry(keyId: keyId, key: symmetric), into: s.peers[number] ?? [])
        }
    }

    public func removePrivate(_ number: Int) {
        state.withLock { _ = $0.peers.removeValue(forKey: number) }
    }

    /// The current pair key for transmitting to `number`.
    public func currentPrivateKey(_ number: Int) -> (keyId: UInt8, key: SymmetricKey)? {
        state.withLock { s in s.peers[number]?.first.map { ($0.keyId, $0.key) } }
    }

    /// The pair key with `keyId` for frames received from `number`.
    public func privateKey(_ number: Int, keyId: UInt8) -> SymmetricKey? {
        state.withLock { s in s.peers[number]?.first { $0.keyId == keyId }?.key }
    }

    public func hasPrivateKey(_ number: Int) -> Bool {
        currentPrivateKey(number) != nil
    }

    // MARK: Targets

    /// The current key for a transmit target.
    public func currentKey(for target: TxTarget) -> (keyId: UInt8, key: SymmetricKey)? {
        switch target {
        case .group(let g): return currentGroupKey(g)
        case .privateCall(let n): return currentPrivateKey(n)
        }
    }

    /// Forgets every key (new session, radio off).
    public func removeAll() {
        state.withLock { $0 = State() }
    }

    private static func inserting(_ entry: Entry, into list: [Entry]) -> [Entry] {
        var result = [entry]
        result += list.filter { $0.keyId != entry.keyId }
        return Array(result.prefix(keptKeys))
    }
}
