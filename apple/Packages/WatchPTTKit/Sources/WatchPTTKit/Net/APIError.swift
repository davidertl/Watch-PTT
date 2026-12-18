import Foundation

/// Error codes of the REST API (PROTOCOL 2, 4-7, 9.6).
public enum APIErrorCode {
    public static let badRequest = "bad_request"
    public static let unauthorized = "unauthorized"
    public static let banned = "banned"
    public static let forbidden = "forbidden"
    public static let policyRequired = "policy_required"
    public static let notFound = "not_found"
    public static let conflict = "conflict"
    public static let rateLimited = "rate_limited"
    public static let httpsRequired = "https_required"
    public static let serverError = "server_error"
    public static let invalidCode = "invalid_code"
    public static let codeExpired = "code_expired"
    public static let codeUsed = "code_used"
    public static let numberTaken = "number_taken"
    public static let protocolUnsupported = "protocol_unsupported"
    public static let tooManySessions = "too_many_sessions"
}

/// Errors of `APIClient`.
public enum APIError: Error, Equatable, Sendable {
    /// `{ ok: false, error, message? }` from the server.
    case server(status: Int, code: String, message: String?)
    /// Non-JSON error response (e.g. from a proxy).
    case httpStatus(Int)
    /// The server answered with something that is not the expected JSON.
    case invalidResponse(String)
    /// Network failure (offline, DNS, TLS, timeout).
    case transport(String)
    /// The configured server URL cannot be used.
    case invalidServerURL
    /// No device token stored, but the endpoint needs one.
    case notAuthenticated
    /// The task was cancelled.
    case cancelled

    /// The server error code (`error` field), if any.
    public var code: String? {
        if case .server(_, let code, _) = self { return code }
        return nil
    }

    /// HTTP status of the response, if any.
    public var status: Int? {
        switch self {
        case .server(let status, _, _): return status
        case .httpStatus(let status): return status
        default: return nil
        }
    }

    /// The device token is unknown, revoked or expired: sign out locally.
    public var isUnauthorized: Bool {
        code == APIErrorCode.unauthorized || (code == nil && status == 401)
    }

    /// The current privacy policy must be accepted first.
    public var isPolicyRequired: Bool { code == APIErrorCode.policyRequired }

    /// Maps a failed HTTPS fallback session creation (PROTOCOL 9.6: errors
    /// "wie `auth_error` als REST-Fehler") to an `auth_error` reason.
    public var radioAuthErrorReason: String? {
        switch code {
        case APIErrorCode.unauthorized: return AuthErrorReason.invalidToken
        case APIErrorCode.banned: return AuthErrorReason.banned
        case APIErrorCode.policyRequired: return AuthErrorReason.policyRequired
        case APIErrorCode.protocolUnsupported: return AuthErrorReason.protocolUnsupported
        case APIErrorCode.tooManySessions: return AuthErrorReason.tooManySessions
        default: return status == 401 ? AuthErrorReason.invalidToken : nil
        }
    }
}
