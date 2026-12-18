import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Transmit side: turns encoded Opus packets into encrypted audio frames for
/// the active transmit target. Thread-safe; `begin`/`end` are called by the
/// radio controller, `seal` by the audio capture queue.
public final class TxFrameSealer: @unchecked Sendable {
    private struct State {
        var target: TxTarget?
        var seq: UInt32 = 0
    }

    private let keyRing: KeyRing
    private let nonceSource: @Sendable () -> [UInt8]
    private let state = Locked(State())

    public init(keyRing: KeyRing, nonceSource: @escaping @Sendable () -> [UInt8] = { AudioCrypto.randomNonce() }) {
        self.keyRing = keyRing
        self.nonceSource = nonceSource
    }

    /// Starts a transmission; the sequence number restarts at 0 (PROTOCOL 9.4).
    public func begin(_ target: TxTarget) {
        state.withLock { $0 = State(target: target, seq: 0) }
    }

    /// Ends the transmission; further packets are dropped.
    public func end() {
        state.withLock { $0.target = nil }
    }

    public var activeTarget: TxTarget? {
        state.withLock { $0.target }
    }

    /// Encrypts one Opus packet for the active target with its current key.
    /// Returns `nil` when not transmitting or no key is known (frame dropped).
    public func seal(opus: [UInt8]) -> Data? {
        guard !opus.isEmpty else { return nil }
        let next: (TxTarget, UInt32)? = state.withLock { s in
            guard let target = s.target else { return nil }
            let seq = s.seq
            s.seq &+= 1
            return (target, seq)
        }
        guard let (target, seq) = next, let (keyId, key) = keyRing.currentKey(for: target) else { return nil }
        let header = AudioFrameHeader(
            kind: target.frameKind,
            channel: UInt16(clamping: target.number),
            sender: 0,
            keyId: keyId,
            flags: 0,
            seq: seq
        )
        guard let frame = try? AudioCrypto.makeFrame(opus: opus, key: key, header: header, nonce: nonceSource()) else {
            return nil
        }
        return frame.data
    }
}

/// A decrypted received audio packet.
public struct ReceivedAudio: Equatable, Sendable {
    public var stream: StreamKey
    public var seq: UInt32
    public var opus: [UInt8]

    public init(stream: StreamKey, seq: UInt32, opus: [UInt8]) {
        self.stream = stream
        self.seq = seq
        self.opus = opus
    }
}

/// Receive side: validates and decrypts frames from the server.
/// Frames with an unknown `keyId` or failing authentication are dropped
/// (PROTOCOL 9.4 client rules).
public struct RxFrameOpener: Sendable {
    private let keyRing: KeyRing

    public init(keyRing: KeyRing) {
        self.keyRing = keyRing
    }

    public func open<Bytes: Collection>(_ raw: Bytes) -> ReceivedAudio? where Bytes.Element == UInt8 {
        guard let frame = try? AudioFrame.parse(raw) else { return nil }
        let header = frame.header
        let key: SymmetricKey?
        switch header.kind {
        case .group:
            key = keyRing.groupKey(Int(header.channel), keyId: header.keyId)
        case .privateCall:
            // The server sets channel = sender number for private frames.
            key = keyRing.privateKey(Int(header.channel), keyId: header.keyId)
        }
        guard let key, let opus = try? AudioCrypto.openFrame(frame, key: key) else { return nil }
        return ReceivedAudio(stream: header.streamKey, seq: header.seq, opus: opus)
    }
}
