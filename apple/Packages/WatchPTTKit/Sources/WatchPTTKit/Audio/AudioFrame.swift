import Foundation

/// `kind` byte of an audio frame (PROTOCOL 9.4).
public enum FrameKind: UInt8, Sendable, Hashable, Codable {
    case group = 1
    case privateCall = 2
}

/// Identifies one received audio stream (PROTOCOL 9.4 client rules:
/// one decoder and jitter buffer per `kind`, `channel`, `sender`).
public struct StreamKey: Hashable, Sendable, CustomStringConvertible {
    public var kind: FrameKind
    public var channel: UInt16
    public var sender: UInt16

    public init(kind: FrameKind, channel: UInt16, sender: UInt16) {
        self.kind = kind
        self.channel = channel
        self.sender = sender
    }

    public var description: String { "\(kind == .group ? "g" : "p")\(channel)/\(sender)" }
}

/// The 12-byte header of an audio frame (PROTOCOL 9.4).
///
/// ```
/// 0  version (1)      1  kind (1|2)      2  channel (uint16 BE)
/// 4  sender (uint16 BE)                  6  keyId   7  flags
/// 8  seq (uint32 BE)
/// ```
public struct AudioFrameHeader: Equatable, Sendable {
    public static let length = 12
    public static let currentVersion: UInt8 = 1

    public var version: UInt8
    public var kind: FrameKind
    /// Client -> server: group or *target* call number.
    /// Server -> client: group or *sender* call number.
    public var channel: UInt16
    /// Client -> server: 0. Server -> client: sender call number.
    public var sender: UInt16
    public var keyId: UInt8
    public var flags: UInt8
    public var seq: UInt32

    public init(version: UInt8 = AudioFrameHeader.currentVersion, kind: FrameKind, channel: UInt16, sender: UInt16 = 0, keyId: UInt8, flags: UInt8 = 0, seq: UInt32) {
        self.version = version
        self.kind = kind
        self.channel = channel
        self.sender = sender
        self.keyId = keyId
        self.flags = flags
        self.seq = seq
    }

    /// The serialized header.
    public var bytes: [UInt8] {
        [
            version,
            kind.rawValue,
            UInt8(channel >> 8), UInt8(channel & 0xff),
            UInt8(sender >> 8), UInt8(sender & 0xff),
            keyId,
            flags,
            UInt8(seq >> 24), UInt8((seq >> 16) & 0xff), UInt8((seq >> 8) & 0xff), UInt8(seq & 0xff),
        ]
    }

    /// Additional authenticated data (7 bytes): `version ‖ kind ‖ keyId ‖ seq(4, BE)`.
    /// The server never modifies these bytes.
    public var aad: [UInt8] {
        [
            version,
            kind.rawValue,
            keyId,
            UInt8(seq >> 24), UInt8((seq >> 16) & 0xff), UInt8((seq >> 8) & 0xff), UInt8(seq & 0xff),
        ]
    }

    public var streamKey: StreamKey {
        StreamKey(kind: kind, channel: channel, sender: sender)
    }
}

/// Errors when parsing a received audio frame.
public enum AudioFrameError: Error, Equatable, Sendable {
    case tooShort(Int)
    case tooLong(Int)
    case unsupportedVersion(UInt8)
    case unknownKind(UInt8)
}

/// One binary audio message: header + `nonce(12) ‖ ciphertext ‖ tag(16)`.
public struct AudioFrame: Equatable, Sendable {
    /// 12 header + 12 nonce + at least 1 byte Opus + 16 tag (PROTOCOL 9.4).
    public static let minLength = AudioFrameHeader.length + AudioCrypto.nonceLength + 1 + AudioCrypto.tagLength
    public static let maxLength = 1500

    public var header: AudioFrameHeader
    /// `nonce ‖ ciphertext ‖ tag`.
    public var payload: [UInt8]

    public init(header: AudioFrameHeader, payload: [UInt8]) {
        self.header = header
        self.payload = payload
    }

    /// The serialized frame.
    public var bytes: [UInt8] { header.bytes + payload }

    /// The serialized frame as `Data` (for the network APIs).
    public var data: Data { Data(bytes) }

    /// Parses and validates a frame (length bounds, version, kind).
    public static func parse<Bytes: Collection>(_ raw: Bytes) throws -> AudioFrame where Bytes.Element == UInt8 {
        let b = Array(raw)
        guard b.count >= minLength else { throw AudioFrameError.tooShort(b.count) }
        guard b.count <= maxLength else { throw AudioFrameError.tooLong(b.count) }
        guard b[0] == AudioFrameHeader.currentVersion else { throw AudioFrameError.unsupportedVersion(b[0]) }
        guard let kind = FrameKind(rawValue: b[1]) else { throw AudioFrameError.unknownKind(b[1]) }
        let header = AudioFrameHeader(
            version: b[0],
            kind: kind,
            channel: UInt16(b[2]) << 8 | UInt16(b[3]),
            sender: UInt16(b[4]) << 8 | UInt16(b[5]),
            keyId: b[6],
            flags: b[7],
            seq: UInt32(b[8]) << 24 | UInt32(b[9]) << 16 | UInt32(b[10]) << 8 | UInt32(b[11])
        )
        return AudioFrame(header: header, payload: Array(b[AudioFrameHeader.length...]))
    }
}
