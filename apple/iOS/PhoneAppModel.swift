import Foundation
import Observation
import UIKit
import WatchPTTKit

/// App state of the phone app: account, profile and the REST calls.
@MainActor
@Observable
final class PhoneAppModel {
    enum Phase: Equatable {
        case onboarding
        case signedIn
    }

    private(set) var phase: Phase
    private(set) var user: User?
    private(set) var policy: PolicyState?
    private(set) var credentials: StoredCredentials?
    /// Shown on the onboarding screen after an automatic sign-out.
    private(set) var signedOutNotice: String?

    let watch = PhoneWatchConnector()

    private let store = CredentialStore()
    private static let deviceIdKey = "deviceId"

    init() {
        if let credentials = store.load() {
            self.credentials = credentials
            phase = .signedIn
        } else {
            phase = .onboarding
        }
        watch.activate()
    }

    var serverURLString: String { store.serverURLString }

    /// Client for authenticated calls.
    var api: APIClient? {
        credentials.map { APIClient(baseURL: $0.serverURL, token: $0.token) }
    }

    static var deviceDescriptor: DeviceDescriptor {
        let name = Validation.normalizeDeviceName(UIDevice.current.name) ?? "iPhone"
        return DeviceDescriptor(platform: .ios, name: name)
    }

    // MARK: - Onboarding (PROTOCOL 4)

    func completeRegistration(serverURL: URL, result: AuthResult) throws {
        let credentials = StoredCredentials(serverURL: serverURL, token: result.deviceToken)
        try store.save(credentials)
        UserDefaults.standard.set(result.device.id, forKey: Self.deviceIdKey)
        self.credentials = credentials
        user = result.user
        signedOutNotice = nil
        phase = .signedIn
    }

    // MARK: - Profile (PROTOCOL 6)

    /// Loads user and policy state (`GET /v1/me`).
    func refresh() async {
        guard let api else { return }
        do {
            let me = try await api.me()
            user = me.user
            policy = me.policy
        } catch {
            handle(error)
        }
    }

    func updateProfile(displayName: String?, callNumber: Int?) async throws {
        guard let api else { throw APIError.notAuthenticated }
        do {
            user = try await api.updateMe(UpdateMeRequest(displayName: displayName, callNumber: callNumber))
        } catch {
            handle(error)
            throw error
        }
    }

    func acceptPolicy(version: String) async throws {
        guard let api else { throw APIError.notAuthenticated }
        _ = try await api.acceptPolicy(version: version)
        await refresh()
    }

    /// DSGVO: deletes the account and all its data (`DELETE /v1/me`).
    func deleteAccount() async throws {
        guard let api else { throw APIError.notAuthenticated }
        try await api.deleteAccount()
        signOutLocally(notice: String(localized: "Your account was deleted."))
    }

    /// Revokes this phone on the server and forgets the token.
    func signOut() async {
        if let api, let deviceId = UserDefaults.standard.string(forKey: Self.deviceIdKey) {
            try? await api.revokeDevice(id: deviceId)
        }
        signOutLocally(notice: nil)
    }

    var currentDeviceId: String? {
        UserDefaults.standard.string(forKey: Self.deviceIdKey)
    }

    func signOutLocally(notice: String?) {
        store.clearToken()
        UserDefaults.standard.removeObject(forKey: Self.deviceIdKey)
        credentials = nil
        user = nil
        policy = nil
        signedOutNotice = notice
        phase = .onboarding
    }

    /// Central handling of errors of authenticated calls: an invalid token
    /// signs out locally.
    func handle(_ error: any Error) {
        if let apiError = error as? APIError, apiError.isUnauthorized {
            signOutLocally(notice: UserMessages.text(forCode: APIErrorCode.unauthorized))
        } else if let apiError = error as? APIError, apiError.code == APIErrorCode.banned {
            signOutLocally(notice: UserMessages.text(forCode: APIErrorCode.banned))
        }
    }

    // MARK: - Watch (PROTOCOL 5)

    /// Creates an enroll code and sends it to the Apple Watch.
    func sendProvisionToWatch() async throws -> Date {
        guard let api, let credentials else { throw APIError.notAuthenticated }
        do {
            let code = try await api.createEnrollCode()
            let provision = WatchProvision(serverUrl: ServerURL.display(credentials.serverURL), enrollCode: code.enrollCode)
            try watch.send(provision)
            return Date(timeIntervalSince1970: TimeInterval(code.expiresAt) / 1_000)
        } catch {
            handle(error)
            throw error
        }
    }

    /// Confirms the pairing code shown on a watch.
    func confirmPairing(code: String) async throws -> DeviceDescriptor {
        guard let api else { throw APIError.notAuthenticated }
        do {
            return try await api.confirmPairing(code: code).device
        } catch {
            handle(error)
            throw error
        }
    }
}
