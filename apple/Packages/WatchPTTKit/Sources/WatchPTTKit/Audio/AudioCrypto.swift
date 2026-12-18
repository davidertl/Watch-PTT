import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// AES-256-GCM of audio frames (PROTOCOL 9.4):
/// random 12-byte nonce, 16-byte tag, plaintext = one Opus packet,
/// AAD = `version ‖ kind ‖ keyId ‖ seq(4, BE)`.
public enum AudioCrypto {
    public static let keyLength = 32
    public static let nonceLength = 12
    public static let tagLength = 16

    public enum CryptoError: Error, Equatable, Sendable {
        case invalidKeyLength(Int)
        case invalidNonceLength(Int)
        case payloadTooShort(Int)
        case emptyPlaintext
        case authenticationFailed
    }

    /// Creates a key object from the 32 raw key bytes.
    public static func makeKey(_ raw: Data) throws -> SymmetricKey {
        guard raw.count == keyLength else { throw CryptoError.invalidKeyLength(raw.count) }
        return SymmetricKey(data: raw)
    }

    /// 12 random nonce bytes.
    public static func randomNonce() -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<nonceLength).map { _ in UInt8.random(in: 0...255, using: &generator) }
    }

    /// Encrypts an Opus packet. Returns the frame payload `nonce ‖ ciphertext ‖ tag`.
    /// - Parameter nonce: 12 bytes; random when `nil` (tests pass fixed nonces).
    public static func seal(opus: [UInt8], key: SymmetricKey, header: AudioFrameHeader, nonce: [UInt8]? = nil) throws -> [UInt8] {
        guard !opus.isEmpty else { throw CryptoError.emptyPlaintext }
        let nonceBytes = nonce ?? randomNonce()
        guard nonceBytes.count == nonceLength else { throw CryptoError.invalidNonceLength(nonceBytes.count) }
        let gcmNonce = try AES.GCM.Nonce(data: nonceBytes)
        let box = try AES.GCM.seal(opus, using: key, nonce: gcmNonce, authenticating: header.aad)
        return nonceBytes + Array(box.ciphertext) + Array(box.tag)
    }

    /// Decrypts a frame payload `nonce ‖ ciphertext ‖ tag` and returns the Opus packet.
    public static func open(payload: [UInt8], key: SymmetricKey, header: AudioFrameHeader) throws -> [UInt8] {
        guard payload.count >= nonceLength + 1 + tagLength else { throw CryptoError.payloadTooShort(payload.count) }
        let nonce = try AES.GCM.Nonce(data: payload[0..<nonceLength])
        let ciphertext = payload[nonceLength..<(payload.count - tagLength)]
        let tag = payload[(payload.count - tagLength)...]
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
        do {
            return Array(try AES.GCM.open(box, using: key, authenticating: header.aad))
        } catch {
            throw CryptoError.authenticationFailed
        }
    }

    /// Builds a complete encrypted frame for an Opus packet.
    public static func makeFrame(opus: [UInt8], key: SymmetricKey, header: AudioFrameHeader, nonce: [UInt8]? = nil) throws -> AudioFrame {
        AudioFrame(header: header, payload: try seal(opus: opus, key: key, header: header, nonce: nonce))
    }

    /// Decrypts a received frame and returns the Opus packet.
    public static func openFrame(_ frame: AudioFrame, key: SymmetricKey) throws -> [UInt8] {
        try open(payload: frame.payload, key: key, header: frame.header)
    }
}
