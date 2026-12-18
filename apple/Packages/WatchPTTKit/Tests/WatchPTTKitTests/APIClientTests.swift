import Foundation
import XCTest
@testable import WatchPTTKit

final class APIClientTests: XCTestCase {
    private let base = URL(string: "https://ptt.example.com")!
    private let userJSON = #"{"id":"u1","displayName":"Anna","callNumber":123,"role":"moderator","createdAt":1766000000000}"#
    private let deviceJSON = #"{"id":"d1","platform":"watchos","name":"Apple Watch","createdAt":1,"lastUsedAt":2,"current":true}"#
    private let audioJSON = #"{"codec":"opus","sampleRate":48000,"channels":1,"frameMs":20,"bitrate":32000}"#

    private func ok(_ data: String) -> String { #"{"ok":true,"data":\#(data)}"# }

    private func body(_ request: HTTPRequest) -> NSDictionary {
        jsonObject(request.body ?? Data())
    }

    func testServerStatusAndPolicy() async throws {
        let http = MockHTTPClient()
        http.enqueue(json: ok(#"{"version":"1.0.0","protocol":1,"dsgvoEnabled":true,"debugMode":false,"retentionDays":2,"policyVersion":"1.0","audio":\#(audioJSON)}"#))
        http.enqueue(json: ok(##"{"version":"1.0","text":"# Datenschutz"}"##))
        let api = APIClient(baseURL: base, http: http)
        let status = try await api.serverStatus()
        XCTAssertEqual(status.protocolVersion, 1)
        XCTAssertEqual(status.policyVersion, "1.0")
        XCTAssertTrue(status.dsgvoEnabled)
        XCTAssertEqual(status.audio, .standard)
        let policy = try await api.privacyPolicy()
        XCTAssertEqual(policy.text, "# Datenschutz")
        XCTAssertEqual(http.requests.map(\.url.absoluteString), ["https://ptt.example.com/server-status", "https://ptt.example.com/privacy-policy"])
        XCTAssertEqual(http.requests.map(\.method), ["GET", "GET"])
        XCTAssertNil(http.requests[0].headers["Authorization"])
        XCTAssertNil(http.requests[0].headers["Origin"])
    }

    func testRegistrationFlowRequests() async throws {
        let http = MockHTTPClient()
        http.enqueue(json: ok(#"{"callNumber":123,"available":true}"#))
        http.enqueue(json: ok(#"{"deviceToken":"wpt_x","device":\#(deviceJSON),"user":\#(userJSON)}"#))
        let api = APIClient(baseURL: base, http: http)
        let check = try await api.checkNumber(code: "ABCD-EFGH-JKMN", callNumber: 123)
        XCTAssertTrue(check.available)
        let result = try await api.redeem(RedeemRequest(code: "ABCD-EFGH-JKMN", displayName: "Anna", callNumber: 123, policyVersion: "1.0", device: DeviceDescriptor(platform: .ios, name: "iPhone")))
        XCTAssertEqual(result.deviceToken, "wpt_x")
        XCTAssertEqual(result.user.role, .moderator)
        XCTAssertEqual(result.device.platform, .watchos)

        XCTAssertEqual(http.requests[0].url.path, "/v1/auth/check-number")
        XCTAssertEqual(http.requests[0].method, "POST")
        XCTAssertEqual(http.requests[0].headers["Content-Type"], "application/json")
        XCTAssertEqual(body(http.requests[0]), jsonObject(#"{"code":"ABCD-EFGH-JKMN","callNumber":123}"#))
        XCTAssertEqual(http.requests[1].url.path, "/v1/auth/redeem")
        XCTAssertEqual(body(http.requests[1]), jsonObject(#"{"code":"ABCD-EFGH-JKMN","displayName":"Anna","callNumber":123,"policyVersion":"1.0","device":{"platform":"ios","name":"iPhone"}}"#))
    }

    func testAuthenticatedRequestsCarryBearerToken() async throws {
        let http = MockHTTPClient()
        http.enqueue(json: ok(#"{"user":\#(userJSON),"policy":{"version":"1.0","accepted":false},"audio":\#(audioJSON)}"#))
        http.enqueue(json: ok(#"{"user":\#(userJSON)}"#))
        http.enqueue(json: ok(#"{"devices":[\#(deviceJSON)]}"#))
        http.enqueue(json: ok(#"{"revoked":true}"#))
        http.enqueue(json: ok(#"{"callNumber":456,"displayName":"Ben","online":true}"#))
        http.enqueue(json: ok(#"{"deleted":true}"#))
        http.enqueue(json: ok(#"{"policyVersion":"1.1","accepted":true}"#))
        let api = APIClient(baseURL: base, token: "wpt_token", http: http)

        let me = try await api.me()
        XCTAssertFalse(me.policy.accepted)
        _ = try await api.updateMe(UpdateMeRequest(callNumber: 321))
        let devices = try await api.devices()
        XCTAssertEqual(devices.first?.current, true)
        try await api.revokeDevice(id: "d1")
        let entry = try await api.directory(number: 456)
        XCTAssertEqual(entry.displayName, "Ben")
        try await api.deleteAccount()
        _ = try await api.acceptPolicy(version: "1.1")

        let requests = http.requests
        XCTAssertTrue(requests.allSatisfy { $0.headers["Authorization"] == "Bearer wpt_token" })
        XCTAssertEqual(requests.map(\.method), ["GET", "PATCH", "GET", "DELETE", "GET", "DELETE", "POST"])
        XCTAssertEqual(requests.map(\.url.path), ["/v1/me", "/v1/me", "/v1/me/devices", "/v1/me/devices/d1", "/v1/directory/456", "/v1/me", "/v1/auth/policy"])
        // PATCH omits fields that are not changed.
        XCTAssertEqual(body(requests[1]), jsonObject(#"{"callNumber":321}"#))
        XCTAssertNil(requests[3].body)
        XCTAssertEqual(body(requests[6]), jsonObject(#"{"policyVersion":"1.1"}"#))
    }

    func testWatchEnrollmentAndPairing() async throws {
        let http = MockHTTPClient()
        http.enqueue(json: ok(#"{"enrollCode":"abc","expiresAt":10}"#))
        http.enqueue(json: ok(#"{"deviceToken":"wpt_w","device":\#(deviceJSON),"user":\#(userJSON)}"#))
        http.enqueue(json: ok(#"{"pairingId":"pid","code":"482913","expiresAt":5,"pollIntervalMs":2000}"#))
        http.enqueue(json: ok(#"{"device":{"platform":"watchos","name":"Apple Watch"}}"#))
        http.enqueue(json: ok(#"{"status":"pending"}"#))
        http.enqueue(json: ok(#"{"status":"approved","deviceToken":"wpt_p","device":\#(deviceJSON),"user":\#(userJSON)}"#))
        http.enqueue(json: ok(#"{"status":"expired"}"#))
        let phone = APIClient(baseURL: base, token: "wpt_phone", http: http)
        let watch = APIClient(baseURL: base, http: http)

        let code = try await phone.createEnrollCode()
        XCTAssertEqual(code.enrollCode, "abc")
        let enrolled = try await watch.enroll(enrollCode: "abc", device: DeviceDescriptor(platform: .watchos, name: "Apple Watch"))
        XCTAssertEqual(enrolled.deviceToken, "wpt_w")
        let start = try await watch.startPairing(device: DeviceDescriptor(platform: .watchos, name: "Apple Watch"))
        XCTAssertEqual(start.code, "482913")
        XCTAssertEqual(start.pollIntervalMs, 2000)
        let confirmed = try await phone.confirmPairing(code: "482913")
        XCTAssertEqual(confirmed.device.platform, .watchos)
        let pending = try await watch.pollPairing(pairingId: "pid")
        XCTAssertEqual(pending, .pending)
        guard case .approved(let approved) = try await watch.pollPairing(pairingId: "pid") else { return XCTFail("not approved") }
        XCTAssertEqual(approved.deviceToken, "wpt_p")
        let expired = try await watch.pollPairing(pairingId: "pid")
        XCTAssertEqual(expired, .expired)

        let r = http.requests
        XCTAssertEqual(r.map(\.url.path), ["/v1/devices/enroll-code", "/v1/devices/enroll", "/v1/pairing/start", "/v1/pairing/confirm", "/v1/pairing/poll", "/v1/pairing/poll", "/v1/pairing/poll"])
        XCTAssertEqual(r[0].headers["Authorization"], "Bearer wpt_phone")
        XCTAssertNil(r[1].headers["Authorization"])
        XCTAssertEqual(body(r[1]), jsonObject(#"{"enrollCode":"abc","device":{"platform":"watchos","name":"Apple Watch"}}"#))
        XCTAssertEqual(body(r[2]), jsonObject(#"{"device":{"platform":"watchos","name":"Apple Watch"}}"#))
        XCTAssertEqual(body(r[3]), jsonObject(#"{"code":"482913"}"#))
        XCTAssertEqual(body(r[4]), jsonObject(#"{"pairingId":"pid"}"#))
    }

    func testInvites() async throws {
        let http = MockHTTPClient()
        http.enqueue(json: ok(#"{"invite":{"id":"i1","code":"ABCD-EFGH-JKMN","role":"user","createdAt":1,"expiresAt":2,"note":null}}"#))
        http.enqueue(json: ok(#"{"invites":[{"id":"i1","role":"user","note":"Team","createdAt":1,"expiresAt":5,"usedAt":null,"usedByName":null,"revokedAt":null,"createdByName":"Anna"},{"id":"i2","role":"admin","note":null,"createdAt":1,"expiresAt":5,"usedAt":3,"usedByName":"Ben","revokedAt":null,"createdByName":"Anna"}]}"#))
        http.enqueue(json: ok(#"{"revoked":true}"#))
        let api = APIClient(baseURL: base, token: "t", http: http)
        let created = try await api.createInvite(CreateInviteRequest(role: .user, expiresInHours: 24, note: "Team"))
        XCTAssertEqual(created.code, "ABCD-EFGH-JKMN")
        XCTAssertNil(created.note)
        let list = try await api.invites()
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[0].status(nowMs: 4), .active)
        XCTAssertEqual(list[0].status(nowMs: 5), .expired)
        XCTAssertEqual(list[1].status(nowMs: 4), .used)
        try await api.revokeInvite(id: "i1")
        XCTAssertEqual(body(http.requests[0]), jsonObject(#"{"role":"user","expiresInHours":24,"note":"Team"}"#))
        XCTAssertEqual(http.requests[2].url.path, "/v1/invites/i1")
        XCTAssertEqual(http.requests[2].method, "DELETE")
    }

    func testRadioHTTPSession() async throws {
        let http = MockHTTPClient()
        http.enqueue(json: ok(#"{"sessionId":"s","user":\#(userJSON),"audio":\#(audioJSON),"heartbeatMs":15000,"pollTimeoutMs":25000}"#))
        let api = APIClient(baseURL: base, token: "wpt_w", http: http)
        let session = try await api.createRadioHTTPSession(client: ClientInfo(platform: .watchos, app: "1.0.0"))
        XCTAssertEqual(session.pollTimeoutMs, 25_000)
        XCTAssertEqual(http.requests[0].url.path, "/v1/radio/http/session")
        XCTAssertEqual(body(http.requests[0]), jsonObject(#"{"client":{"platform":"watchos","app":"1.0.0","protocol":1}}"#))
    }

    func testRadioHTTPSessionDelete() async throws {
        let http = MockHTTPClient()
        http.enqueue(json: ok(#"{"closed":true}"#))
        let api = APIClient(baseURL: base, token: "wpt_w", http: http)
        try await api.deleteRadioHTTPSession(sessionId: "s1")
        XCTAssertEqual(http.requests.count, 1)
        XCTAssertEqual(http.requests[0].method, "DELETE")
        XCTAssertEqual(http.requests[0].url.path, "/v1/radio/http/s1")
        XCTAssertEqual(http.requests[0].headers["Authorization"], "Bearer wpt_w")
        XCTAssertNil(http.requests[0].body)
        XCTAssertNil(http.requests[0].headers["Content-Type"])
    }

    func testDefaultHTTPClientIsShared() {
        // Every APIClient without an explicit client reuses one URLSession.
        XCTAssertTrue(URLSessionHTTPClient.shared === URLSessionHTTPClient.shared)
        let api = APIClient(baseURL: base)
        let mirror = Mirror(reflecting: api)
        let http = mirror.children.first { $0.label == "http" }?.value as? URLSessionHTTPClient
        XCTAssertTrue(http === URLSessionHTTPClient.shared)
    }

    func testErrorsAreDecoded() async throws {
        let http = MockHTTPClient()
        http.enqueue(status: 409, json: #"{"ok":false,"error":"number_taken"}"#)
        http.enqueue(status: 401, json: #"{"ok":false,"error":"unauthorized"}"#)
        http.enqueue(status: 502, json: "<html>Bad Gateway</html>")
        http.enqueue(status: 403, json: #"{"ok":false,"error":"policy_required","message":"x"}"#)
        let api = APIClient(baseURL: base, token: "t", http: http)
        do {
            _ = try await api.updateMe(UpdateMeRequest(callNumber: 123))
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error, .server(status: 409, code: "number_taken", message: nil))
            XCTAssertEqual(error.code, APIErrorCode.numberTaken)
        }
        do {
            _ = try await api.me()
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertTrue(error.isUnauthorized)
            XCTAssertEqual(error.radioAuthErrorReason, AuthErrorReason.invalidToken)
        }
        do {
            _ = try await api.devices()
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error, .httpStatus(502))
        }
        do {
            _ = try await api.devices()
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertTrue(error.isPolicyRequired)
            XCTAssertEqual(error.radioAuthErrorReason, AuthErrorReason.policyRequired)
        }
    }

    func testMissingTokenAndTransportErrors() async throws {
        let api = APIClient(baseURL: base, http: MockHTTPClient())
        do {
            _ = try await api.me()
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error, .notAuthenticated)
        }
        do {
            _ = try await api.serverStatus()
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error, .transport("no canned response"))
        }
    }

    func testBasePathPrefixIsKept() throws {
        let api = APIClient(baseURL: URL(string: "https://example.com/ptt")!, token: "t")
        let request = try api.makeRequest(method: "GET", path: "v1/me", body: nil, auth: true)
        XCTAssertEqual(request.url.absoluteString, "https://example.com/ptt/v1/me")
        XCTAssertEqual(request.urlRequest.value(forHTTPHeaderField: "Authorization"), "Bearer t")
        XCTAssertEqual(request.urlRequest.httpMethod, "GET")
    }
}
