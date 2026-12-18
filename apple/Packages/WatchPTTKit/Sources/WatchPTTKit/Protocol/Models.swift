import Foundation

// REST and radio objects of docs/PROTOCOL.md (protocol version 1).
// Property names are exactly the JSON keys; timestamps are Unix milliseconds.

/// Protocol constants (PROTOCOL 1, 9).
public enum WatchPTTProtocol {
    /// Protocol version sent in `client.protocol`.
    public static let version = 1
    /// Valid group numbers and call numbers (PROTOCOL 1).
    public static let numberRange = 100...999
    /// Default heartbeat if the server does not send one.
    public static let defaultHeartbeatMs = 15_000
    /// HTTPS fallback poll timeout default (PROTOCOL 9.6).
    public static let defaultPollTimeoutMs = 25_000
}

/// `user` < `moderator` < `admin` (PROTOCOL 1).
public enum Role: String, Codable, Sendable, CaseIterable, Comparable {
    case user
    case moderator
    case admin

    public var rank: Int {
        switch self {
        case .user: return 0
        case .moderator: return 1
        case .admin: return 2
        }
    }

    public static func < (lhs: Role, rhs: Role) -> Bool { lhs.rank < rhs.rank }

    /// Whether this role may manage invitation codes (PROTOCOL 7).
    public var canManageInvites: Bool { self >= .moderator }

    /// Roles this role may create invitation codes for (rank rule, PROTOCOL 7):
    /// a moderator only `user`, an admin every role, a user none.
    public var creatableInviteRoles: [Role] {
        switch self {
        case .user: return []
        case .moderator: return [.user]
        case .admin: return [.user, .moderator, .admin]
        }
    }
}

/// Device platform (PROTOCOL 1).
public enum Platform: String, Codable, Sendable, CaseIterable {
    case ios
    case android
    case watchos
    case wearos
}

/// `User` object (PROTOCOL 2.1).
public struct User: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var displayName: String
    public var callNumber: Int
    public var role: Role
    public var createdAt: Int64

    public init(id: String, displayName: String, callNumber: Int, role: Role, createdAt: Int64) {
        self.id = id
        self.displayName = displayName
        self.callNumber = callNumber
        self.role = role
        self.createdAt = createdAt
    }
}

/// `Device` object (PROTOCOL 2.1).
public struct Device: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var platform: Platform
    public var name: String
    public var createdAt: Int64
    public var lastUsedAt: Int64?
    public var current: Bool

    public init(id: String, platform: Platform, name: String, createdAt: Int64, lastUsedAt: Int64?, current: Bool) {
        self.id = id
        self.platform = platform
        self.name = name
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.current = current
    }
}

/// `{ platform, name }` as sent on registration, enrollment and pairing.
public struct DeviceDescriptor: Codable, Equatable, Sendable {
    public var platform: Platform
    public var name: String

    public init(platform: Platform, name: String) {
        self.platform = platform
        self.name = name
    }
}

/// `AudioProfile` object (PROTOCOL 2.1, 9.4).
public struct AudioProfile: Codable, Equatable, Sendable {
    public var codec: String
    public var sampleRate: Int
    public var channels: Int
    public var frameMs: Int
    public var bitrate: Int

    public init(codec: String, sampleRate: Int, channels: Int, frameMs: Int, bitrate: Int) {
        self.codec = codec
        self.sampleRate = sampleRate
        self.channels = channels
        self.frameMs = frameMs
        self.bitrate = bitrate
    }

    /// The protocol default: Opus, 48 kHz, mono, 20 ms, 32 kbit/s.
    public static let standard = AudioProfile(codec: "opus", sampleRate: 48_000, channels: 1, frameMs: 20, bitrate: 32_000)

    /// Whether this client can handle the profile (only the protocol format is supported).
    public var isSupported: Bool {
        codec == "opus" && sampleRate == 48_000 && channels == 1 && frameMs == 20 && bitrate > 0
    }

    /// Bit rates the server accepts for `OPUS_BITRATE` (server config,
    /// install.sh: 6000-510000 bit/s; libopus itself accepts 500-512000).
    public static let bitrateRange = 6_000...510_000

    /// `bitsPerSecond` limited to `bitrateRange`.
    public static func clampedBitrate(_ bitsPerSecond: Int) -> Int {
        min(max(bitsPerSecond, bitrateRange.lowerBound), bitrateRange.upperBound)
    }
}

/// `client` object of `auth` / HTTPS session creation (PROTOCOL 9.1).
public struct ClientInfo: Codable, Equatable, Sendable {
    public var platform: Platform
    public var app: String
    public var protocolVersion: Int

    enum CodingKeys: String, CodingKey {
        case platform
        case app
        case protocolVersion = "protocol"
    }

    public init(platform: Platform, app: String, protocolVersion: Int = WatchPTTProtocol.version) {
        self.platform = platform
        self.app = app
        self.protocolVersion = protocolVersion
    }
}

// MARK: - Public endpoints (PROTOCOL 3)

/// `GET /server-status` data.
public struct ServerStatus: Codable, Equatable, Sendable {
    public var version: String
    public var protocolVersion: Int
    public var dsgvoEnabled: Bool
    public var debugMode: Bool
    public var retentionDays: Int
    public var policyVersion: String
    public var audio: AudioProfile

    enum CodingKeys: String, CodingKey {
        case version
        case protocolVersion = "protocol"
        case dsgvoEnabled
        case debugMode
        case retentionDays
        case policyVersion
        case audio
    }
}

/// `GET /privacy-policy` data (text is Markdown).
public struct PrivacyPolicy: Codable, Equatable, Sendable {
    public var version: String
    public var text: String
}

// MARK: - Registration (PROTOCOL 4)

public struct CheckNumberRequest: Codable, Equatable, Sendable {
    public var code: String
    public var callNumber: Int
}

public struct CheckNumberResult: Codable, Equatable, Sendable {
    public var callNumber: Int
    public var available: Bool
}

public struct RedeemRequest: Codable, Equatable, Sendable {
    public var code: String
    public var displayName: String
    public var callNumber: Int
    public var policyVersion: String
    public var device: DeviceDescriptor

    public init(code: String, displayName: String, callNumber: Int, policyVersion: String, device: DeviceDescriptor) {
        self.code = code
        self.displayName = displayName
        self.callNumber = callNumber
        self.policyVersion = policyVersion
        self.device = device
    }
}

/// `{ deviceToken, device, user }` (redeem, enroll, pairing approved).
public struct AuthResult: Codable, Equatable, Sendable {
    public var deviceToken: String
    public var device: Device
    public var user: User
}

public struct PolicyAcceptRequest: Codable, Equatable, Sendable {
    public var policyVersion: String
}

public struct PolicyAcceptResult: Codable, Equatable, Sendable {
    public var policyVersion: String
    public var accepted: Bool
}

// MARK: - Watch enrollment (PROTOCOL 5)

/// `POST /v1/devices/enroll-code` data.
public struct EnrollCode: Codable, Equatable, Sendable {
    public var enrollCode: String
    public var expiresAt: Int64
}

public struct EnrollRequest: Codable, Equatable, Sendable {
    public var enrollCode: String
    public var device: DeviceDescriptor
}

public struct PairingStartRequest: Codable, Equatable, Sendable {
    public var device: DeviceDescriptor
}

/// `POST /v1/pairing/start` data.
public struct PairingStart: Codable, Equatable, Sendable {
    public var pairingId: String
    public var code: String
    public var expiresAt: Int64
    public var pollIntervalMs: Int
}

public struct PairingConfirmRequest: Codable, Equatable, Sendable {
    public var code: String
}

/// `POST /v1/pairing/confirm` data.
public struct PairingConfirmResult: Codable, Equatable, Sendable {
    public var device: DeviceDescriptor
}

public struct PairingPollRequest: Codable, Equatable, Sendable {
    public var pairingId: String
}

/// `POST /v1/pairing/poll` data.
public enum PairingPollResult: Codable, Equatable, Sendable {
    case pending
    case approved(AuthResult)
    case expired

    enum CodingKeys: String, CodingKey {
        case status
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let status = try container.decode(String.self, forKey: .status)
        switch status {
        case "pending": self = .pending
        case "expired": self = .expired
        case "approved": self = .approved(try AuthResult(from: decoder))
        default:
            throw DecodingError.dataCorruptedError(forKey: .status, in: container, debugDescription: "unknown pairing status \(status)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .pending: try container.encode("pending", forKey: .status)
        case .expired: try container.encode("expired", forKey: .status)
        case .approved(let result):
            try container.encode("approved", forKey: .status)
            try result.encode(to: encoder)
        }
    }
}

/// The payload the phone sends to the watch (PROTOCOL 5.1): WatchConnectivity
/// key `provision` (iOS -> watchOS) with `{ serverUrl, enrollCode }`.
public struct WatchProvision: Codable, Equatable, Sendable {
    /// Key in `transferUserInfo` / `updateApplicationContext` dictionaries.
    public static let dictionaryKey = "provision"

    public var serverUrl: String
    public var enrollCode: String

    public init(serverUrl: String, enrollCode: String) {
        self.serverUrl = serverUrl
        self.enrollCode = enrollCode
    }

    /// Property-list dictionary for WatchConnectivity: `["provision": [...]]`.
    public var watchConnectivityPayload: [String: Any] {
        [Self.dictionaryKey: ["serverUrl": serverUrl, "enrollCode": enrollCode]]
    }

    /// Reads the provision from a WatchConnectivity dictionary, if present.
    public init?(watchConnectivityPayload payload: [String: Any]) {
        guard let inner = payload[Self.dictionaryKey] as? [String: Any],
              let serverUrl = inner["serverUrl"] as? String,
              let enrollCode = inner["enrollCode"] as? String,
              !serverUrl.isEmpty, !enrollCode.isEmpty
        else { return nil }
        self.init(serverUrl: serverUrl, enrollCode: enrollCode)
    }
}

// MARK: - Profile, devices, directory (PROTOCOL 6)

public struct PolicyState: Codable, Equatable, Sendable {
    public var version: String
    public var accepted: Bool
}

/// `GET /v1/me` data.
public struct MeResponse: Codable, Equatable, Sendable {
    public var user: User
    public var policy: PolicyState
    public var audio: AudioProfile
}

/// `PATCH /v1/me` body; `nil` fields are omitted.
public struct UpdateMeRequest: Codable, Equatable, Sendable {
    public var displayName: String?
    public var callNumber: Int?

    public init(displayName: String? = nil, callNumber: Int? = nil) {
        self.displayName = displayName
        self.callNumber = callNumber
    }
}

public struct UserEnvelope: Codable, Equatable, Sendable {
    public var user: User
}

public struct DeletedResult: Codable, Equatable, Sendable {
    public var deleted: Bool
}

/// `DELETE /v1/radio/http/:sessionId` result (PROTOCOL 9.6).
public struct ClosedResult: Codable, Equatable, Sendable {
    public var closed: Bool
}

public struct RevokedResult: Codable, Equatable, Sendable {
    public var revoked: Bool
}

public struct DevicesResponse: Codable, Equatable, Sendable {
    public var devices: [Device]
}

/// `GET /v1/directory/:number` data.
public struct DirectoryEntry: Codable, Equatable, Sendable {
    public var callNumber: Int
    public var displayName: String
    public var online: Bool
}

// MARK: - Invites (PROTOCOL 7)

public struct CreateInviteRequest: Codable, Equatable, Sendable {
    public var role: Role
    public var expiresInHours: Int?
    public var note: String?

    public init(role: Role, expiresInHours: Int? = nil, note: String? = nil) {
        self.role = role
        self.expiresInHours = expiresInHours
        self.note = note
    }

    public static let expiresInHoursRange = 1...168
    public static let defaultExpiresInHours = 72
    public static let maxNoteLength = 64
}

/// The invite as returned once on creation (contains the plain code).
public struct CreatedInvite: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var code: String
    public var role: Role
    public var createdAt: Int64
    public var expiresAt: Int64
    public var note: String?
}

public struct CreatedInviteEnvelope: Codable, Equatable, Sendable {
    public var invite: CreatedInvite
}

/// An entry of `GET /v1/invites` (never contains the code).
public struct InviteListEntry: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var role: Role
    public var note: String?
    public var createdAt: Int64
    public var expiresAt: Int64
    public var usedAt: Int64?
    public var usedByName: String?
    public var revokedAt: Int64?
    public var createdByName: String?

    public enum Status: String, Sendable {
        case active
        case used
        case expired
        case revoked
    }

    /// Same precedence as the server: revoked, used, expired, active.
    public func status(nowMs: Int64) -> Status {
        if revokedAt != nil { return .revoked }
        if usedAt != nil { return .used }
        if nowMs >= expiresAt { return .expired }
        return .active
    }
}

public struct InvitesResponse: Codable, Equatable, Sendable {
    public var invites: [InviteListEntry]
}

// MARK: - Radio session (PROTOCOL 9)

/// `auth_ok` (WebSocket) or the data of `POST /v1/radio/http/session`
/// (HTTPS fallback, additionally carries `pollTimeoutMs`).
public struct AuthOk: Codable, Equatable, Sendable {
    public var sessionId: String
    public var user: User
    public var audio: AudioProfile
    public var heartbeatMs: Int
    public var pollTimeoutMs: Int?

    public init(sessionId: String, user: User, audio: AudioProfile, heartbeatMs: Int, pollTimeoutMs: Int? = nil) {
        self.sessionId = sessionId
        self.user = user
        self.audio = audio
        self.heartbeatMs = heartbeatMs
        self.pollTimeoutMs = pollTimeoutMs
    }
}

/// Body of `POST /v1/radio/http/session`.
public struct HTTPSessionRequest: Codable, Equatable, Sendable {
    public var client: ClientInfo

    public init(client: ClientInfo) {
        self.client = client
    }
}
