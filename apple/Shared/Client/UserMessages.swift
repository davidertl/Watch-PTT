import Foundation
import WatchPTTKit

/// User facing texts for errors and states (localized, English fallback).
enum UserMessages {
    /// Text for a failed REST call (PROTOCOL 2 error codes).
    static func text(for error: any Error) -> String {
        guard let apiError = error as? APIError else {
            return String(localized: "Something went wrong. Please try again.")
        }
        switch apiError {
        case .server(_, let code, _):
            return text(forCode: code)
        case .httpStatus(let status):
            return String(localized: "The server answered with HTTP \(status).")
        case .invalidResponse:
            return String(localized: "Unexpected answer from the server. Is the server address correct?")
        case .transport:
            return String(localized: "No connection to the server.")
        case .invalidServerURL:
            return String(localized: "Invalid server address. Use https://")
        case .notAuthenticated:
            return String(localized: "Not signed in.")
        case .cancelled:
            return String(localized: "Cancelled.")
        }
    }

    static func text(forCode code: String) -> String {
        switch code {
        case APIErrorCode.invalidCode:
            return String(localized: "The code is invalid.")
        case APIErrorCode.codeExpired:
            return String(localized: "The code has expired.")
        case APIErrorCode.codeUsed:
            return String(localized: "The code has already been used.")
        case APIErrorCode.numberTaken:
            return String(localized: "This call number is already taken.")
        case APIErrorCode.rateLimited:
            return String(localized: "Too many attempts. Please wait a moment.")
        case APIErrorCode.banned:
            return String(localized: "This account is banned.")
        case APIErrorCode.policyRequired:
            return String(localized: "Please accept the current privacy policy first.")
        case APIErrorCode.httpsRequired:
            return String(localized: "The server only accepts HTTPS.")
        case APIErrorCode.unauthorized:
            return String(localized: "This device is no longer signed in.")
        case APIErrorCode.forbidden:
            return String(localized: "You are not allowed to do this.")
        case APIErrorCode.notFound:
            return String(localized: "Not found.")
        case APIErrorCode.conflict:
            return String(localized: "Conflict with the current state. Please reload.")
        case APIErrorCode.badRequest:
            return String(localized: "Invalid input.")
        case APIErrorCode.protocolUnsupported:
            return String(localized: "This app version does not match the server. Please update the app.")
        case APIErrorCode.tooManySessions:
            return String(localized: "Too many active radio sessions for this account.")
        default:
            return String(localized: "Server error (\(code)).")
        }
    }

    /// Why the radio stopped.
    static func text(for reason: RadioStopReason) -> String {
        switch reason {
        case .invalidToken:
            return String(localized: "Signed out: this watch is no longer authorized.")
        case .banned:
            return String(localized: "This account is banned.")
        case .policyRequired:
            return String(localized: "Accept the new privacy policy in the phone app.")
        case .protocolUnsupported:
            return String(localized: "This app version does not match the server. Please update the app.")
        case .revoked:
            return String(localized: "This watch was signed out.")
        case .deleted:
            return String(localized: "The account was deleted.")
        case .audioInterrupted:
            return String(localized: "Audio was interrupted. Turn the radio on again.")
        case .audioUnavailable:
            return String(localized: "Audio could not be started.")
        case .unsupportedAudioProfile:
            return String(localized: "The server uses an unsupported audio format.")
        }
    }

    static func text(for role: Role) -> String {
        switch role {
        case .user: return String(localized: "User")
        case .moderator: return String(localized: "Moderator")
        case .admin: return String(localized: "Admin")
        }
    }

    /// Three digit display of a group or call number.
    static func number(_ value: Int?) -> String {
        guard let value else { return "---" }
        return String(format: "%03d", value)
    }
}
