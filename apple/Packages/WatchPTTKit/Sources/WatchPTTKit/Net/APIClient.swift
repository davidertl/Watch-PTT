import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// REST client for the Watch-PTT server (PROTOCOL 2-7, 9.6 session creation).
///
/// Responses are `{ ok: true, data }` or `{ ok: false, error, message? }`
/// (PROTOCOL 2). Requests never carry an `Origin` header (browser requests
/// are rejected by the server).
public struct APIClient: Sendable {
    public let baseURL: URL
    public var token: String?
    private let http: any HTTPClient

    /// - Parameter http: defaults to the process-wide `URLSessionHTTPClient.shared`
    ///   (one `URLSession` for every `APIClient`, see `URLSessionHTTPClient`).
    public init(baseURL: URL, token: String? = nil, http: any HTTPClient = URLSessionHTTPClient.shared) {
        self.baseURL = baseURL
        self.token = token
        self.http = http
    }

    /// A copy using another device token.
    public func with(token: String?) -> APIClient {
        var copy = self
        copy.token = token
        return copy
    }

    // MARK: - Public (PROTOCOL 3)

    public func serverStatus() async throws -> ServerStatus {
        try await get("server-status", auth: false)
    }

    public func privacyPolicy() async throws -> PrivacyPolicy {
        try await get("privacy-policy", auth: false)
    }

    // MARK: - Registration (PROTOCOL 4)

    public func checkNumber(code: String, callNumber: Int) async throws -> CheckNumberResult {
        try await send("POST", "v1/auth/check-number", body: CheckNumberRequest(code: code, callNumber: callNumber), auth: false)
    }

    public func redeem(_ request: RedeemRequest) async throws -> AuthResult {
        try await send("POST", "v1/auth/redeem", body: request, auth: false)
    }

    public func acceptPolicy(version: String) async throws -> PolicyAcceptResult {
        try await send("POST", "v1/auth/policy", body: PolicyAcceptRequest(policyVersion: version), auth: true)
    }

    // MARK: - Watch enrollment (PROTOCOL 5)

    /// Phone: one-time code for the automatic transfer to the watch.
    public func createEnrollCode() async throws -> EnrollCode {
        try await send("POST", "v1/devices/enroll-code", body: EmptyBody(), auth: true)
    }

    /// Watch: exchange the enroll code for an own device token.
    public func enroll(enrollCode: String, device: DeviceDescriptor) async throws -> AuthResult {
        try await send("POST", "v1/devices/enroll", body: EnrollRequest(enrollCode: enrollCode, device: device), auth: false)
    }

    /// Watch: start a pairing; the returned code is shown on the watch.
    public func startPairing(device: DeviceDescriptor) async throws -> PairingStart {
        try await send("POST", "v1/pairing/start", body: PairingStartRequest(device: device), auth: false)
    }

    /// Phone: confirm the code shown on the watch.
    public func confirmPairing(code: String) async throws -> PairingConfirmResult {
        try await send("POST", "v1/pairing/confirm", body: PairingConfirmRequest(code: code), auth: true)
    }

    /// Watch: poll the pairing state.
    public func pollPairing(pairingId: String) async throws -> PairingPollResult {
        try await send("POST", "v1/pairing/poll", body: PairingPollRequest(pairingId: pairingId), auth: false)
    }

    // MARK: - Profile, devices, directory (PROTOCOL 6)

    public func me() async throws -> MeResponse {
        try await get("v1/me", auth: true)
    }

    public func updateMe(_ update: UpdateMeRequest) async throws -> User {
        let envelope: UserEnvelope = try await send("PATCH", "v1/me", body: update, auth: true)
        return envelope.user
    }

    public func deleteAccount() async throws {
        let _: DeletedResult = try await send("DELETE", "v1/me", body: nil as EmptyBody?, auth: true)
    }

    public func devices() async throws -> [Device] {
        let response: DevicesResponse = try await get("v1/me/devices", auth: true)
        return response.devices
    }

    public func revokeDevice(id: String) async throws {
        let _: RevokedResult = try await send("DELETE", "v1/me/devices/\(Self.pathSegment(id))", body: nil as EmptyBody?, auth: true)
    }

    public func directory(number: Int) async throws -> DirectoryEntry {
        try await get("v1/directory/\(number)", auth: true)
    }

    // MARK: - Invites (PROTOCOL 7)

    public func createInvite(_ request: CreateInviteRequest) async throws -> CreatedInvite {
        let envelope: CreatedInviteEnvelope = try await send("POST", "v1/invites", body: request, auth: true)
        return envelope.invite
    }

    public func invites() async throws -> [InviteListEntry] {
        let response: InvitesResponse = try await get("v1/invites", auth: true)
        return response.invites
    }

    public func revokeInvite(id: String) async throws {
        let _: RevokedResult = try await send("DELETE", "v1/invites/\(Self.pathSegment(id))", body: nil as EmptyBody?, auth: true)
    }

    // MARK: - Radio HTTPS fallback (PROTOCOL 9.6)

    /// Creates an HTTPS fallback radio session (equivalent of `auth_ok`).
    public func createRadioHTTPSession(client: ClientInfo) async throws -> AuthOk {
        try await send("POST", "v1/radio/http/session", body: HTTPSessionRequest(client: client), auth: true)
    }

    /// Ends an HTTPS fallback radio session (`DELETE /v1/radio/http/:sessionId`).
    public func deleteRadioHTTPSession(sessionId: String) async throws {
        let _: ClosedResult = try await send("DELETE", "v1/radio/http/\(Self.pathSegment(sessionId))", body: nil as EmptyBody?, auth: true)
    }

    // MARK: - Plumbing

    struct EmptyBody: Codable, Sendable {}

    struct Envelope<T: Decodable>: Decodable {
        let ok: Bool
        let data: T?
        let error: String?
        let message: String?
    }

    struct ErrorEnvelope: Decodable {
        let ok: Bool
        let error: String?
        let message: String?
    }

    static func pathSegment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? value
    }

    /// Builds the request for an endpoint (exposed for tests and transports).
    public func makeRequest(method: String, path: String, body: Data?, auth: Bool) throws -> HTTPRequest {
        var headers = ["Accept": "application/json"]
        if body != nil {
            headers["Content-Type"] = "application/json"
        }
        if auth {
            guard let token, !token.isEmpty else { throw APIError.notAuthenticated }
            headers["Authorization"] = "Bearer \(token)"
        }
        return HTTPRequest(method: method, url: ServerURL.endpoint(baseURL, path), headers: headers, body: body)
    }

    private func get<T: Decodable>(_ path: String, auth: Bool) async throws -> T {
        try await perform(try makeRequest(method: "GET", path: path, body: nil, auth: auth))
    }

    private func send<T: Decodable, B: Encodable>(_ method: String, _ path: String, body: B?, auth: Bool) async throws -> T {
        let data: Data?
        if let body {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            data = try encoder.encode(body)
        } else {
            data = nil
        }
        return try await perform(try makeRequest(method: method, path: path, body: data, auth: auth))
    }

    private func perform<T: Decodable>(_ request: HTTPRequest) async throws -> T {
        let response: HTTPResponse
        do {
            response = try await http.send(request)
        } catch let error as APIError {
            throw error
        } catch is CancellationError {
            throw APIError.cancelled
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
        return try Self.decode(response)
    }

    /// Decodes a response envelope (PROTOCOL 2).
    static func decode<T: Decodable>(_ response: HTTPResponse) throws -> T {
        let decoder = JSONDecoder()
        if (200..<300).contains(response.status) {
            guard let envelope = try? decoder.decode(Envelope<T>.self, from: response.body) else {
                throw APIError.invalidResponse("unexpected response body (HTTP \(response.status))")
            }
            if envelope.ok, let data = envelope.data {
                return data
            }
            if !envelope.ok, let code = envelope.error {
                throw APIError.server(status: response.status, code: code, message: envelope.message)
            }
            throw APIError.invalidResponse("missing data")
        }
        if let envelope = try? decoder.decode(ErrorEnvelope.self, from: response.body), let code = envelope.error {
            throw APIError.server(status: response.status, code: code, message: envelope.message)
        }
        throw APIError.httpStatus(response.status)
    }
}
