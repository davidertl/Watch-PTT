import Foundation

// JSON control messages of the radio connection (PROTOCOL 9.1-9.3).
// Identical on the WebSocket and in HTTPS fallback records (type 0x01).

/// Transmit target: `{ "kind": "group", "group": 123 }` or
/// `{ "kind": "private", "number": 456 }` (PROTOCOL 9.2).
public enum TxTarget: Hashable, Sendable, Codable, CustomStringConvertible {
    case group(Int)
    case privateCall(Int)

    enum CodingKeys: String, CodingKey {
        case kind
        case group
        case number
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "group": self = .group(try container.decode(Int.self, forKey: .group))
        case "private": self = .privateCall(try container.decode(Int.self, forKey: .number))
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "unknown target kind \(kind)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .group(let group):
            try container.encode("group", forKey: .kind)
            try container.encode(group, forKey: .group)
        case .privateCall(let number):
            try container.encode("private", forKey: .kind)
            try container.encode(number, forKey: .number)
        }
    }

    /// Group number or target call number.
    public var number: Int {
        switch self {
        case .group(let g): return g
        case .privateCall(let n): return n
        }
    }

    public var frameKind: FrameKind {
        switch self {
        case .group: return .group
        case .privateCall: return .privateCall
        }
    }

    public var isPrivate: Bool {
        if case .privateCall = self { return true }
        return false
    }

    public var description: String {
        switch self {
        case .group(let g): return "group \(g)"
        case .privateCall(let n): return "private \(n)"
        }
    }
}

// MARK: - Client -> server

/// Messages sent by the client (PROTOCOL 9.1, 9.2).
public enum ClientMessage: Equatable, Sendable, Encodable {
    case auth(token: String, client: ClientInfo)
    case join(group: Int)
    case leave(group: Int)
    case mute(group: Int)
    case unmute(group: Int)
    case callOpen(number: Int)
    case callClose(number: Int)
    case txStart(TxTarget)
    case txStop(TxTarget)
    case ping

    enum CodingKeys: String, CodingKey {
        case type
        case token
        case client
        case group
        case number
        case target
    }

    /// The `type` field.
    public var type: String {
        switch self {
        case .auth: return "auth"
        case .join: return "join"
        case .leave: return "leave"
        case .mute: return "mute"
        case .unmute: return "unmute"
        case .callOpen: return "call_open"
        case .callClose: return "call_close"
        case .txStart: return "tx_start"
        case .txStop: return "tx_stop"
        case .ping: return "ping"
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        switch self {
        case .auth(let token, let client):
            try container.encode(token, forKey: .token)
            try container.encode(client, forKey: .client)
        case .join(let group), .leave(let group), .mute(let group), .unmute(let group):
            try container.encode(group, forKey: .group)
        case .callOpen(let number), .callClose(let number):
            try container.encode(number, forKey: .number)
        case .txStart(let target), .txStop(let target):
            try container.encode(target, forKey: .target)
        case .ping:
            break
        }
    }

    /// UTF-8 JSON (sorted keys for deterministic output).
    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// The message as a JSON string (WebSocket text frame).
    public func jsonString() throws -> String {
        String(decoding: try jsonData(), as: UTF8.self)
    }
}

// MARK: - Server -> client

/// `joined` / `group_key`: the current AES key of a group.
public struct GroupKeyInfo: Equatable, Sendable {
    public var group: Int
    public var key: Data
    public var keyId: UInt8

    public init(group: Int, key: Data, keyId: UInt8) {
        self.group = group
        self.key = key
        self.keyId = keyId
    }

    init(group: Int, keyBase64: String, keyId: Int) throws {
        self.init(group: group, key: try ServerMessage.decodeKey(keyBase64), keyId: try ServerMessage.decodeKeyId(keyId))
    }
}

/// `call_ready` (PROTOCOL 9.3): sent to the opener and to the peer.
public struct CallReady: Equatable, Sendable {
    public var number: Int
    public var name: String
    public var online: Bool
    public var key: Data
    public var keyId: UInt8

    public init(number: Int, name: String, online: Bool, key: Data, keyId: UInt8) {
        self.number = number
        self.name = name
        self.online = online
        self.key = key
        self.keyId = keyId
    }
}

/// Sender of an `rx_start` / `rx_stop`.
public struct Peer: Codable, Equatable, Sendable {
    public var number: Int
    public var name: String

    public init(number: Int, name: String) {
        self.number = number
        self.name = name
    }
}

/// `rx_start` / `rx_stop` payload.
public struct RxEvent: Equatable, Sendable {
    public var kind: FrameKind
    /// Group number for `kind == .group`, `nil` for private calls.
    public var group: Int?
    public var from: Peer

    public init(kind: FrameKind, group: Int?, from: Peer) {
        self.kind = kind
        self.group = group
        self.from = from
    }

    /// The audio stream this event refers to (PROTOCOL 9.4: per stream
    /// `kind`, `channel`, `sender`). For private calls the server sets
    /// `channel` to the sender's number.
    public var streamKey: StreamKey {
        switch kind {
        case .group:
            return StreamKey(kind: .group, channel: UInt16(clamping: group ?? 0), sender: UInt16(clamping: from.number))
        case .privateCall:
            return StreamKey(kind: .privateCall, channel: UInt16(clamping: from.number), sender: UInt16(clamping: from.number))
        }
    }
}

/// `error` message (PROTOCOL 9.3).
public struct ServerErrorMessage: Equatable, Sendable {
    /// The `type` of the message that caused the error (may be `nil`).
    public var op: String?
    public var reason: String
    public var group: Int?
    public var number: Int?

    public init(op: String?, reason: String, group: Int? = nil, number: Int? = nil) {
        self.op = op
        self.reason = reason
        self.group = group
        self.number = number
    }
}

/// Error reasons of the `error` message (PROTOCOL 9.3).
public enum RadioErrorReason {
    public static let badGroup = "bad_group"
    public static let badNumber = "bad_number"
    public static let unknownNumber = "unknown_number"
    public static let selfCall = "self"
    public static let notJoined = "not_joined"
    public static let noCall = "no_call"
    public static let tooManyGroups = "too_many_groups"
    public static let tooManyCalls = "too_many_calls"
    public static let badMessage = "bad_message"
}

/// `auth_error` reasons (PROTOCOL 9.1).
public enum AuthErrorReason {
    public static let invalidToken = "invalid_token"
    public static let banned = "banned"
    public static let policyRequired = "policy_required"
    public static let protocolUnsupported = "protocol_unsupported"
    public static let tooManySessions = "too_many_sessions"
}

/// `kicked` reasons (PROTOCOL 9.1).
public enum KickReason {
    public static let replaced = "replaced"
    public static let banned = "banned"
    public static let revoked = "revoked"
    public static let deleted = "deleted"
}

/// Messages received from the server (PROTOCOL 9.1, 9.3).
public enum ServerMessage: Equatable, Sendable {
    case authOk(AuthOk)
    case authError(reason: String)
    case joined(GroupKeyInfo, listeners: Int)
    case left(group: Int)
    case muted(group: Int, muted: Bool)
    case listeners(group: Int, count: Int)
    case groupKey(GroupKeyInfo)
    case callReady(CallReady)
    case callClosed(number: Int)
    case txAck(target: TxTarget, listeners: Int)
    case rxStart(RxEvent)
    case rxStop(RxEvent)
    case error(ServerErrorMessage)
    case pong(t: Int64)
    case kicked(reason: String)
    /// A message type this client does not know (forward compatibility).
    case unknown(type: String)

    public enum DecodeError: Error, Equatable {
        case invalidJSON
        case invalidMessage(type: String)
        case invalidKey
    }

    /// Decodes one JSON control message.
    public static func decode(_ data: Data) throws -> ServerMessage {
        let decoder = JSONDecoder()
        let type: String
        do {
            type = try decoder.decode(Wire.TypeOnly.self, from: data).type
        } catch {
            throw DecodeError.invalidJSON
        }
        do {
            return try decode(type: type, data: data, decoder: decoder)
        } catch let error as DecodeError {
            throw error
        } catch {
            throw DecodeError.invalidMessage(type: type)
        }
    }

    private static func decode(type: String, data: Data, decoder: JSONDecoder) throws -> ServerMessage {
        switch type {
        case "auth_ok":
            return .authOk(try decoder.decode(AuthOk.self, from: data))
        case "auth_error":
            return .authError(reason: try decoder.decode(Wire.Reason.self, from: data).reason)
        case "joined":
            let m = try decoder.decode(Wire.Joined.self, from: data)
            return .joined(try GroupKeyInfo(group: m.group, keyBase64: m.key, keyId: m.keyId), listeners: m.listeners)
        case "left":
            return .left(group: try decoder.decode(Wire.GroupOnly.self, from: data).group)
        case "muted":
            let m = try decoder.decode(Wire.Muted.self, from: data)
            return .muted(group: m.group, muted: m.muted)
        case "listeners":
            let m = try decoder.decode(Wire.Listeners.self, from: data)
            return .listeners(group: m.group, count: m.count)
        case "group_key":
            let m = try decoder.decode(Wire.GroupKey.self, from: data)
            return .groupKey(try GroupKeyInfo(group: m.group, keyBase64: m.key, keyId: m.keyId))
        case "call_ready":
            let m = try decoder.decode(Wire.CallReady.self, from: data)
            return .callReady(CallReady(
                number: m.number,
                name: m.name,
                online: m.online,
                key: try decodeKey(m.key),
                keyId: try decodeKeyId(m.keyId)
            ))
        case "call_closed":
            return .callClosed(number: try decoder.decode(Wire.NumberOnly.self, from: data).number)
        case "tx_ack":
            let m = try decoder.decode(Wire.TxAck.self, from: data)
            return .txAck(target: m.target, listeners: m.listeners)
        case "rx_start":
            return .rxStart(try decoder.decode(Wire.Rx.self, from: data).event())
        case "rx_stop":
            return .rxStop(try decoder.decode(Wire.Rx.self, from: data).event())
        case "error":
            let m = try decoder.decode(Wire.ErrorMessage.self, from: data)
            return .error(ServerErrorMessage(op: m.op, reason: m.reason, group: m.group, number: m.number))
        case "pong":
            return .pong(t: (try? decoder.decode(Wire.Pong.self, from: data).t) ?? 0)
        case "kicked":
            return .kicked(reason: try decoder.decode(Wire.Reason.self, from: data).reason)
        default:
            return .unknown(type: type)
        }
    }

    static func decodeKey(_ base64: String) throws -> Data {
        guard let data = Data(base64Encoded: base64), data.count == AudioCrypto.keyLength else {
            throw DecodeError.invalidKey
        }
        return data
    }

    static func decodeKeyId(_ value: Int) throws -> UInt8 {
        guard let id = UInt8(exactly: value) else { throw DecodeError.invalidKey }
        return id
    }

    /// Wire formats of the individual messages.
    private enum Wire {
        struct TypeOnly: Decodable { let type: String }
        struct Reason: Decodable { let reason: String }
        struct GroupOnly: Decodable { let group: Int }
        struct NumberOnly: Decodable { let number: Int }
        struct Joined: Decodable { let group: Int; let key: String; let keyId: Int; let listeners: Int }
        struct GroupKey: Decodable { let group: Int; let key: String; let keyId: Int }
        struct Muted: Decodable { let group: Int; let muted: Bool }
        struct Listeners: Decodable { let group: Int; let count: Int }
        struct CallReady: Decodable { let number: Int; let name: String; let online: Bool; let key: String; let keyId: Int }
        struct TxAck: Decodable { let target: TxTarget; let listeners: Int }
        struct Pong: Decodable { let t: Int64 }
        struct ErrorMessage: Decodable {
            let op: String?
            let reason: String
            let group: Int?
            let number: Int?
        }
        struct Rx: Decodable {
            let kind: String
            let group: Int?
            let from: Peer

            func event() throws -> RxEvent {
                switch kind {
                case "group":
                    guard let group else { throw DecodeError.invalidMessage(type: "rx") }
                    return RxEvent(kind: .group, group: group, from: from)
                case "private":
                    return RxEvent(kind: .privateCall, group: nil, from: from)
                default:
                    throw DecodeError.invalidMessage(type: "rx")
                }
            }
        }
    }
}
