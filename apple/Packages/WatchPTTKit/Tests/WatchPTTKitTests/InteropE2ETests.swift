import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import WatchPTTKit

/// End-to-end interoperability test: WatchPTTKit (`APIClient`, `RadioSession`,
/// record framing, frame sealing) against the real Node.js backend
/// (server/backend, started with test/interop/serve.js on a random port with a
/// temporary database).
///
/// The radio runs over the HTTPS fallback (PROTOCOL 9.6) through
/// `FallbackTestTransport`, a minimal `RadioTransport` with the cursor rules of
/// the watch app's `HTTPSTransport` (the WebSocket transport needs the Network
/// framework and is not available on Linux).
///
/// Opt-in: skipped unless `WATCHPTT_E2E` is set. `WATCHPTT_NODE` may point to the
/// node binary; `npm ci` must have been run in server/backend.
///
///     WATCHPTT_E2E=1 swift test --filter InteropE2ETests
final class InteropE2ETests: XCTestCase {
    private static let server = Locked<InteropServer?>(nil)
    private static let numbers = Locked(600)

    private var info: InteropServer.Info!
    private var stations: [Station] = []

    override func setUpWithError() throws {
        let flag = ProcessInfo.processInfo.environment["WATCHPTT_E2E"] ?? ""
        try XCTSkipUnless(!flag.isEmpty && flag != "0", "set WATCHPTT_E2E=1 to run the interoperability test")
        info = try Self.server.withLock { server in
            if server == nil { server = try InteropServer.start() }
            return server!.info
        }
    }

    override func tearDown() {
        stations.forEach { $0.turnOff() }
        stations.removeAll()
        super.tearDown()
    }

    override class func tearDown() {
        server.withLock { server in
            server?.stop()
            server = nil
        }
        super.tearDown()
    }

    // MARK: - Helpers

    private var baseURL: URL { URL(string: info.url)! }

    private func publicAPI() -> APIClient { APIClient(baseURL: baseURL) }

    private func api(_ token: String) -> APIClient { APIClient(baseURL: baseURL, token: token) }

    private func nextNumber() -> Int {
        Self.numbers.withLock { n -> Int in
            n += 1
            precondition(n <= 999)
            return n
        }
    }

    /// Admin API (x-admin-token, loopback). Returns `data`.
    @discardableResult
    private func admin(_ method: String, _ path: String, _ body: [String: Any] = [:]) async throws -> [String: Any] {
        let request = HTTPRequest(
            method: method,
            url: baseURL.appendingPathComponent(String(path.dropFirst())),
            headers: ["x-admin-token": info.adminToken, "Content-Type": "application/json"],
            body: method == "GET" ? nil : try JSONSerialization.data(withJSONObject: body)
        )
        let response = try await URLSessionHTTPClient.shared.send(request)
        let text = String(decoding: response.body, as: UTF8.self)
        XCTAssertEqual(response.status, 200, "admin \(method) \(path): \(text)")
        let json = try JSONSerialization.jsonObject(with: response.body) as? [String: Any]
        return json?["data"] as? [String: Any] ?? [:]
    }

    private func adminInvite(_ role: Role) async throws -> String {
        let data = try await admin("POST", "/admin/invites", ["role": role.rawValue])
        return try XCTUnwrap((data["invite"] as? [String: Any])?["code"] as? String)
    }

    private func register(_ name: String, platform: Platform = .ios) async throws -> AuthResult {
        let code = try await adminInvite(.user)
        return try await publicAPI().redeem(RedeemRequest(
            code: code, displayName: name, callNumber: nextNumber(), policyVersion: info.policyVersion,
            device: DeviceDescriptor(platform: platform, name: "\(name) iPhone")
        ))
    }

    /// Automatic watch enrolment (PROTOCOL 5.1).
    private func enrollWatch(_ phone: AuthResult, name: String = "Apple Watch") async throws -> AuthResult {
        let code = try await api(phone.deviceToken).createEnrollCode()
        return try await publicAPI().enroll(enrollCode: code.enrollCode, device: DeviceDescriptor(platform: .watchos, name: name))
    }

    private func assertAPIError(_ status: Int, _ code: String, file: StaticString = #filePath, line: UInt = #line, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("expected \(status) \(code)", file: file, line: line)
        } catch let error as APIError {
            XCTAssertEqual(error.status, status, "\(error)", file: file, line: line)
            XCTAssertEqual(error.code, code, "\(error)", file: file, line: line)
        } catch {
            XCTFail("unexpected error \(error)", file: file, line: line)
        }
    }

    private func eventually<T>(_ what: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line, _ probe: () -> T?) async throws -> T {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let value = probe() { return value }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("timed out waiting for \(what)", file: file, line: line)
        throw CancellationError()
    }

    private func station(_ label: String, token: String, configuration: RadioConfiguration = RadioConfiguration(), protocolVersion: Int = WatchPTTProtocol.version) -> Station {
        let station = Station(label: label, api: api(token), configuration: configuration, protocolVersion: protocolVersion)
        stations.append(station)
        return station
    }

    private static func opusPacket(_ i: Int) -> [UInt8] {
        [0xFC, UInt8(truncatingIfNeeded: i), 0x11, 0x22, 0x33, UInt8(truncatingIfNeeded: i &* 7)]
    }

    // MARK: - REST (PROTOCOL 3-7)

    func testRESTRegistrationEnrollmentPairingAndInvites() async throws {
        let pub = publicAPI()
        let status = try await pub.serverStatus()
        XCTAssertEqual(status.protocolVersion, WatchPTTProtocol.version)
        XCTAssertEqual(status.audio, .standard)
        XCTAssertEqual(status.policyVersion, info.policyVersion)
        XCTAssertFalse(status.dsgvoEnabled)
        XCTAssertFalse(status.version.isEmpty)
        let policy = try await pub.privacyPolicy()
        XCTAssertEqual(policy.version, info.policyVersion)

        // Registration with an admin invite; sloppy code input (PROTOCOL 1).
        let adminCode = try await adminInvite(.admin)
        let n1 = nextNumber()
        let check = try await pub.checkNumber(code: adminCode, callNumber: n1)
        XCTAssertEqual(check.callNumber, n1)
        XCTAssertTrue(check.available)
        await assertAPIError(404, APIErrorCode.invalidCode) { _ = try await pub.checkNumber(code: "ZZZZ-ZZZZ-ZZZZ", callNumber: n1) }
        await assertAPIError(403, APIErrorCode.policyRequired) {
            _ = try await pub.redeem(RedeemRequest(code: adminCode, displayName: "Admin", callNumber: n1, policyVersion: "0.0-old", device: DeviceDescriptor(platform: .ios, name: "iPhone")))
        }
        let sloppy = adminCode.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "0", with: "o")
        let adminAccount = try await pub.redeem(RedeemRequest(code: sloppy, displayName: "Admin", callNumber: n1, policyVersion: info.policyVersion, device: DeviceDescriptor(platform: .ios, name: "iPhone")))
        XCTAssertTrue(adminAccount.deviceToken.hasPrefix("wpt_"))
        XCTAssertEqual(adminAccount.user.role, .admin)
        XCTAssertEqual(adminAccount.user.callNumber, n1)
        XCTAssertEqual(adminAccount.device.platform, .ios)
        XCTAssertTrue(adminAccount.device.current)
        await assertAPIError(410, APIErrorCode.codeUsed) {
            _ = try await pub.redeem(RedeemRequest(code: adminCode, displayName: "Again", callNumber: self.nextNumber(), policyVersion: self.info.policyVersion, device: DeviceDescriptor(platform: .ios, name: "iPhone")))
        }

        let adminAPI = api(adminAccount.deviceToken)
        let me = try await adminAPI.me()
        XCTAssertEqual(me.user, adminAccount.user)
        XCTAssertEqual(me.policy, PolicyState(version: info.policyVersion, accepted: true))
        XCTAssertEqual(me.audio, .standard)
        let renamed = try await adminAPI.updateMe(UpdateMeRequest(displayName: "Admina"))
        XCTAssertEqual(renamed.displayName, "Admina")
        let accepted = try await adminAPI.acceptPolicy(version: info.policyVersion)
        XCTAssertEqual(accepted, PolicyAcceptResult(policyVersion: info.policyVersion, accepted: true))

        // Invites (PROTOCOL 7).
        let invite = try await adminAPI.createInvite(CreateInviteRequest(role: .user, expiresInHours: 2, note: "interop"))
        XCTAssertEqual(invite.role, .user)
        XCTAssertEqual(invite.note, "interop")
        XCTAssertEqual(invite.expiresAt - invite.createdAt, 2 * 3_600_000)
        XCTAssertEqual(InviteCode.format(invite.code), invite.code)
        await assertAPIError(409, APIErrorCode.numberTaken) {
            _ = try await pub.redeem(RedeemRequest(code: invite.code, displayName: "Ulf", callNumber: n1, policyVersion: self.info.policyVersion, device: DeviceDescriptor(platform: .ios, name: "iPhone")))
        }
        let user = try await pub.redeem(RedeemRequest(code: invite.code, displayName: "Ulf", callNumber: nextNumber(), policyVersion: info.policyVersion, device: DeviceDescriptor(platform: .ios, name: "iPhone")))
        let listed = try await adminAPI.invites()
        let used = try XCTUnwrap(listed.first { $0.id == invite.id })
        XCTAssertEqual(used.usedByName, "Ulf")
        XCTAssertEqual(used.createdByName, "Admina")
        XCTAssertNotNil(used.usedAt)
        XCTAssertEqual(used.status(nowMs: Int64(Date().timeIntervalSince1970 * 1000)), .used)
        let revocable = try await adminAPI.createInvite(CreateInviteRequest(role: .moderator))
        XCTAssertEqual(revocable.expiresAt - revocable.createdAt, Int64(CreateInviteRequest.defaultExpiresInHours) * 3_600_000)
        try await adminAPI.revokeInvite(id: revocable.id)
        let revoked = try await adminAPI.invites().first { $0.id == revocable.id }
        XCTAssertNotNil(revoked?.revokedAt)
        let userAPI = api(user.deviceToken)
        await assertAPIError(403, APIErrorCode.forbidden) { _ = try await userAPI.invites() }
        await assertAPIError(409, APIErrorCode.numberTaken) { _ = try await userAPI.updateMe(UpdateMeRequest(callNumber: n1)) }

        // Directory (PROTOCOL 6).
        let entry = try await userAPI.directory(number: n1)
        XCTAssertEqual(entry, DirectoryEntry(callNumber: n1, displayName: "Admina", online: false))
        await assertAPIError(404, APIErrorCode.notFound) { _ = try await userAPI.directory(number: 999) }

        // Watch enrolment (5.1) and pairing (5.2).
        let watch = try await enrollWatch(user)
        XCTAssertEqual(watch.user.id, user.user.id)
        XCTAssertEqual(watch.device.platform, .watchos)
        let start = try await pub.startPairing(device: DeviceDescriptor(platform: .watchos, name: "Second Watch"))
        XCTAssertEqual(Validation.normalizePairingCode(start.code), start.code)
        XCTAssertEqual(start.pollIntervalMs, 2_000)
        let pending = try await pub.pollPairing(pairingId: start.pairingId)
        XCTAssertEqual(pending, .pending)
        let confirmed = try await userAPI.confirmPairing(code: start.code)
        XCTAssertEqual(confirmed.device, DeviceDescriptor(platform: .watchos, name: "Second Watch"))
        guard case .approved(let paired) = try await pub.pollPairing(pairingId: start.pairingId) else {
            return XCTFail("pairing not approved")
        }
        XCTAssertEqual(paired.user.id, user.user.id)
        let expired = try await pub.pollPairing(pairingId: start.pairingId)
        XCTAssertEqual(expired, .expired)

        let devices = try await userAPI.devices()
        XCTAssertEqual(Set(devices.map(\.id)), [user.device.id, watch.device.id, paired.device.id])
        XCTAssertEqual(devices.filter(\.current).map(\.id), [user.device.id])
        try await userAPI.revokeDevice(id: paired.device.id)
        await assertAPIError(401, APIErrorCode.unauthorized) { _ = try await self.api(paired.deviceToken).me() }

        try await userAPI.deleteAccount()
        await assertAPIError(401, APIErrorCode.unauthorized) { _ = try await userAPI.me() }
    }

    // MARK: - Radio over the HTTPS fallback (PROTOCOL 9)

    func testRadioGroupAndPrivateCallsOverHTTPSFallback() async throws {
        let a = try await register("Anna")
        let aw = try await enrollWatch(a)
        let b = try await register("Ben")
        let bw = try await enrollWatch(b)
        let c = try await register("Cleo")
        let na = a.user.callNumber
        let nb = b.user.callNumber
        let group = 640

        let sa = station("A", token: aw.deviceToken, configuration: RadioConfiguration(group: group))
        let sb = station("B", token: bw.deviceToken, configuration: RadioConfiguration(group: group))
        let sc = station("C", token: c.deviceToken, configuration: RadioConfiguration(group: group))
        for s in [sa, sb, sc] { s.turnOn() }
        for s in [sa, sb, sc] {
            _ = try await eventually("\(s.label) joined") { s.read { $0.groups[group]?.joined == true ? true : nil } }
        }
        XCTAssertEqual(sa.read(\.connection), .online(.https))
        XCTAssertEqual(sa.read(\.user)?.id, a.user.id)
        XCTAssertEqual(sa.read(\.audioProfile), .standard)
        _ = try await eventually("A sees 3 listeners") { sa.read { $0.groups[group]?.listeners == 3 ? true : nil } }
        let keyId0 = try XCTUnwrap(sc.keyRing.currentGroupKey(group)?.keyId)

        // --- Group transmission A -> B, C
        XCTAssertEqual(sa.ptt(pressed: true), [.send(.txStart(.group(group)), generation: sa.read { $0.activeGeneration! }), .startTransmit(.group(group))])
        let packets = (0..<5).map(Self.opusPacket)
        sa.transmit(packets)
        let fromA = Peer(number: na, name: "Anna")
        let groupStream = StreamKey(kind: .group, channel: UInt16(group), sender: UInt16(na))
        for s in [sb, sc] {
            let speaker = try await eventually("\(s.label) rx_start") { s.effect { effect -> RxSpeaker? in
                if case .rxStarted(let speaker) = effect { return speaker }
                return nil
            } }
            XCTAssertEqual(speaker, RxSpeaker(source: .group(group), number: na, name: "Anna", stream: groupStream))
            let audio = try await eventually("\(s.label) audio") { s.audio(groupStream).count >= packets.count ? s.audio(groupStream) : nil }
            XCTAssertEqual(audio.map(\.seq), Array(0..<UInt32(packets.count)))
            XCTAssertEqual(audio.map(\.opus), packets)
        }
        // Server -> client header: channel = group, sender = sender number.
        let header = try AudioFrame.parse(try XCTUnwrap(sb.rawFrames.first)).header
        XCTAssertEqual(header.kind, .group)
        XCTAssertEqual(header.channel, UInt16(group))
        XCTAssertEqual(header.sender, UInt16(na))
        XCTAssertEqual(header.keyId, keyId0)
        XCTAssertEqual(header.flags, 0)
        let txListeners = try await eventually("tx_ack") { sa.read(\.txListeners) }
        XCTAssertEqual(txListeners, 2)
        _ = sa.ptt(pressed: false)
        _ = try await eventually("B rx_stop") { sb.effect { effect -> Bool? in
            if case .rxStopped(let speaker) = effect, speaker.stream == groupStream { return true }
            return nil
        } }
        XCTAssertNil(sb.message { message -> RxEvent? in
            if case .rxStart(let event) = message, event.from != fromA { return event }
            return nil
        }, "only A transmitted")
        XCTAssertTrue(sa.audio(groupStream).isEmpty, "no echo to the sender")

        // --- Private call A -> B: call_open, call_ready on both sides
        for s in [sa, sb, sc] { s.clear() }
        _ = sa.mutate { $0.setPrivateNumber(nb) }
        sa.mutate { $0.select(.privateCall); return [] }
        let privateA = try await eventually("A private ready") { sa.read { $0.privateStatus?.ready == true ? $0.privateStatus : nil } }
        XCTAssertEqual(privateA.name, "Ben")
        XCTAssertEqual(privateA.online, true)
        let incoming = try await eventually("B call_ready") { sb.message { message -> CallReady? in
            if case .callReady(let ready) = message, ready.number == na { return ready }
            return nil
        } }
        XCTAssertEqual(incoming.name, "Anna")
        XCTAssertTrue(incoming.online)
        XCTAssertTrue(sb.keyRing.hasPrivateKey(na))

        _ = sa.ptt(pressed: true)
        let privatePackets = (20..<23).map(Self.opusPacket)
        sa.transmit(privatePackets)
        let privateStream = StreamKey(kind: .privateCall, channel: UInt16(na), sender: UInt16(na))
        let privateAudio = try await eventually("B private audio") { sb.audio(privateStream).count >= privatePackets.count ? sb.audio(privateStream) : nil }
        XCTAssertEqual(privateAudio.map(\.opus), privatePackets)
        XCTAssertEqual(privateAudio.map(\.seq), [0, 1, 2])
        let txAck = try await eventually("private tx_ack") { sa.read(\.txListeners) }
        XCTAssertEqual(txAck, 1)
        // Incoming private call: B's private target becomes A and B opens its own channel.
        _ = try await eventually("B private target") { sb.effect { effect -> Int? in
            if case .privateTargetChanged(let n) = effect { return n }
            return nil
        } }
        _ = sa.ptt(pressed: false)
        _ = try await eventually("B private rx_stop") { sb.effect { effect -> Bool? in
            if case .rxStopped(let speaker) = effect, speaker.source == .privateCall { return true }
            return nil
        } }
        XCTAssertTrue(sc.audio.isEmpty, "private audio only to the callee")

        // Reply B -> A on B's own channel.
        sb.mutate { $0.select(.privateCall); return [] }
        _ = try await eventually("B private ready") { sb.read { $0.privateStatus?.number == na && $0.privateStatus?.ready == true ? true : nil } }
        _ = sb.ptt(pressed: true)
        sb.transmit([Self.opusPacket(30)])
        let reply = try await eventually("A reply audio") { sa.audio(StreamKey(kind: .privateCall, channel: UInt16(nb), sender: UInt16(nb))).first }
        XCTAssertEqual(reply.opus, Self.opusPacket(30))
        _ = sb.ptt(pressed: false)

        // --- Errors (PROTOCOL 9.3)
        _ = sa.mutate { $0.setPrivateNumber(999) }
        let unknown = try await eventually("unknown_number") { sa.read { $0.privateStatus?.problem } }
        XCTAssertEqual(unknown, .unknownNumber)
        XCTAssertEqual(sa.read(\.lastServerError), ServerErrorMessage(op: "call_open", reason: RadioErrorReason.unknownNumber, number: 999))

        // --- Revoke B's watch: kicked(revoked) via the HTTPS fallback, group key rotation for the rest
        for s in [sa, sc] { s.clear() }
        try await api(b.deviceToken).revokeDevice(id: bw.device.id)
        let stopped = try await eventually("B stopped") { sb.read { if case .stopped(let r) = $0.connection { return r } else { return nil } } }
        XCTAssertEqual(stopped, .revoked)
        let rotated = try await eventually("C group_key") { sc.message { message -> GroupKeyInfo? in
            if case .groupKey(let info) = message { return info }
            return nil
        } }
        XCTAssertEqual(rotated.group, group)
        XCTAssertEqual(rotated.keyId, keyId0 &+ 1)
        _ = try await eventually("A rotated key") { sa.keyRing.currentGroupKey(group)?.keyId == rotated.keyId ? true : nil }
        sa.mutate { $0.select(.group); return [] }
        _ = sa.ptt(pressed: true)
        sa.transmit([Self.opusPacket(40)])
        let afterRotation = try await eventually("C audio after rotation") { sc.audio(groupStream).first }
        XCTAssertEqual(afterRotation.opus, Self.opusPacket(40))
        XCTAssertEqual(try AudioFrame.parse(try XCTUnwrap(sc.rawFrames.last)).header.keyId, rotated.keyId)
        _ = sa.ptt(pressed: false)

        // --- Same device opens another session: the old one gets kicked(replaced),
        // the station reconnects (one replacement is not fatal) and replaces the other one.
        let generationBefore = try XCTUnwrap(sa.read(\.activeGeneration))
        let other = try await api(aw.deviceToken).createRadioHTTPSession(client: ClientInfo(platform: .watchos, app: "probe"))
        _ = try await eventually("A replaced") { sa.message { message -> Bool? in
            if case .kicked(KickReason.replaced) = message { return true }
            return nil
        } }
        _ = try await eventually("A back online") { sa.read { $0.activeGeneration.map { $0 != generationBefore && $0 > generationBefore } == true && $0.groups[group]?.joined == true ? true : nil } }
        // The replaced session still delivers its remaining records (cursor 0 = nothing
        // acknowledged, so a repeated request returns them again); once they are
        // acknowledged with the next cursor, the closed session answers 404.
        let kickedOther = try await downRecords(token: aw.deviceToken, sessionId: other.sessionId)
        XCTAssertTrue(kickedOther.messages.contains(.kicked(reason: KickReason.replaced)), "\(kickedOther.messages)")
        let again = try await downRecords(token: aw.deviceToken, sessionId: other.sessionId)
        XCTAssertEqual(again.messages, kickedOther.messages)
        await assertAPIError(404, APIErrorCode.notFound) {
            _ = try await self.downRecords(token: aw.deviceToken, sessionId: other.sessionId, cursor: kickedOther.next)
        }

        // --- Ban (admin API): kicked(banned)
        let ban = try await admin("POST", "/admin/ban", ["userId": c.user.id, "reason": "interop"])
        XCTAssertEqual(ban["banned"] as? Bool, true)
        let cStopped = try await eventually("C stopped") { sc.read { if case .stopped(let r) = $0.connection { return r } else { return nil } } }
        XCTAssertEqual(cStopped, .banned)

        // --- Account deletion: kicked(deleted)
        try await api(a.deviceToken).deleteAccount()
        let aStopped = try await eventually("A stopped") { sa.read { if case .stopped(let r) = $0.connection { return r } else { return nil } } }
        XCTAssertEqual(aStopped, .deleted)
    }

    /// One `down` request of an HTTPS session: the control messages and the next cursor
    /// (`X-Cursor-Start` + records received).
    private func downRecords(token: String, sessionId: String, cursor: Int = 0) async throws -> (messages: [ServerMessage], next: Int) {
        let api = api(token)
        var request = try api.makeRequest(method: "GET", path: "v1/radio/http/\(sessionId)/down", body: nil, auth: true)
        var components = try XCTUnwrap(URLComponents(url: request.url, resolvingAgainstBaseURL: false))
        components.queryItems = [URLQueryItem(name: "cursor", value: String(cursor))]
        request.url = try XCTUnwrap(components.url)
        let response = try await URLSessionHTTPClient.shared.send(request)
        guard response.status == 200 else {
            let envelope = try JSONSerialization.jsonObject(with: response.body) as? [String: Any]
            throw APIError.server(status: response.status, code: envelope?["error"] as? String ?? "", message: envelope?["message"] as? String)
        }
        let start = try XCTUnwrap(response.headers["x-cursor-start"].flatMap(Int.init))
        XCTAssertEqual(start, cursor)
        var decoder = RecordStreamDecoder()
        let records = try decoder.feed(response.body)
        XCTAssertEqual(decoder.pendingByteCount, 0)
        let messages = try records.filter { $0.type == .json }.map { try ServerMessage.decode($0.body) }
        return (messages, start + records.count)
    }

    // MARK: - HTTPS session errors (PROTOCOL 9.6: auth_error reasons as REST errors)

    func testHTTPSFallbackSessionErrors() async throws {
        let e = try await register("Emil")
        let watches = [try await enrollWatch(e, name: "W1"), try await enrollWatch(e, name: "W2"), try await enrollWatch(e, name: "W3")]

        let bogus = station("bogus", token: "wpt_" + String(repeating: "A", count: 43))
        bogus.turnOn()
        let bogusReason = try await eventually("bogus stopped") { bogus.read { if case .stopped(let r) = $0.connection { return r } else { return nil } } }
        XCTAssertEqual(bogusReason, .invalidToken)

        let future = station("protocol 2", token: e.deviceToken, protocolVersion: 2)
        future.turnOn()
        let futureReason = try await eventually("protocol stopped") { future.read { if case .stopped(let r) = $0.connection { return r } else { return nil } } }
        XCTAssertEqual(futureReason, .protocolUnsupported)

        // Max. 3 sessions per user: the 4th gets 409 too_many_sessions and retries.
        let client = ClientInfo(platform: .watchos, app: "interop")
        var sessions: [String] = []
        for (token, i) in zip([e.deviceToken, watches[0].deviceToken, watches[1].deviceToken], 0...) {
            let ok = try await api(token).createRadioHTTPSession(client: client)
            XCTAssertEqual(ok.user.id, e.user.id, "session \(i)")
            XCTAssertEqual(ok.heartbeatMs, WatchPTTProtocol.defaultHeartbeatMs)
            XCTAssertNotNil(ok.pollTimeoutMs)
            sessions.append(ok.sessionId)
        }
        await assertAPIError(409, APIErrorCode.tooManySessions) {
            _ = try await self.api(watches[2].deviceToken).createRadioHTTPSession(client: client)
        }
        let fourth = station("E w3", token: watches[2].deviceToken)
        fourth.turnOn()
        _ = try await eventually("too_many_sessions retry") { fourth.read { if case .reconnecting = $0.connection { return true } else { return nil } } }
        // A session ends (DELETE): the 4th gets in on its next attempt.
        try await api(e.deviceToken).deleteRadioHTTPSession(sessionId: sessions[0])
        _ = try await eventually("4th online") { fourth.read { $0.connection.isOnline ? true : nil } }
        // A closed session answers 404 session_closed.
        await assertAPIError(404, APIErrorCode.notFound) { _ = try await self.downRecords(token: e.deviceToken, sessionId: sessions[0]) }
        // Malformed upstream records: 400.
        var up = try api(watches[0].deviceToken).makeRequest(method: "POST", path: "v1/radio/http/\(sessions[1])/up", body: Data([1, 0, 0, 0, 9, 0x7B]), auth: true)
        up.headers["Content-Type"] = "application/octet-stream"
        let malformed = try await URLSessionHTTPClient.shared.send(up)
        XCTAssertEqual(malformed.status, 400)
        // Well-formed records: `{ records: n }`.
        up.body = Record.encode([try Record.control(.ping), try Record.control(.join(group: 650))])
        let accepted = try await URLSessionHTTPClient.shared.send(up)
        XCTAssertEqual(accepted.status, 200)
        XCTAssertEqual(((try JSONSerialization.jsonObject(with: accepted.body) as? [String: Any])?["data"] as? [String: Any])?["records"] as? Int, 2)
        let replies = try await downRecords(token: watches[0].deviceToken, sessionId: sessions[1]).messages
        XCTAssertTrue(replies.contains { if case .pong = $0 { return true } else { return false } }, "\(replies)")
        XCTAssertTrue(replies.contains { if case .joined(let info, 1) = $0 { return info.group == 650 } else { return false } }, "\(replies)")

        // policy_required (403) on session creation stops the radio.
        let original = info.policyVersion
        try "POLICY_VERSION=2.0-interop\n".write(toFile: info.envFile, atomically: true, encoding: .utf8)
        do {
            let reloaded = try await admin("POST", "/admin/reload")
            XCTAssertEqual(reloaded["policyVersion"] as? String, "2.0-interop")
            let blocked = station("policy", token: watches[2].deviceToken)
            blocked.turnOn()
            let reason = try await eventually("policy stopped") { blocked.read { if case .stopped(let r) = $0.connection { return r } else { return nil } } }
            XCTAssertEqual(reason, .policyRequired)
        } catch {
            XCTFail("\(error)")
        }
        try "POLICY_VERSION=\(original)\n".write(toFile: info.envFile, atomically: true, encoding: .utf8)
        try await admin("POST", "/admin/reload")
    }
}

// MARK: - Server process

/// The backend started with server/backend/test/interop/serve.js.
final class InteropServer: @unchecked Sendable {
    struct Info: Decodable, Sendable {
        var url: String
        var adminToken: String
        var policyVersion: String
        var envFile: String
    }

    let info: Info
    private let process: Process
    private let stdin: Pipe

    private init(info: Info, process: Process, stdin: Pipe) {
        self.info = info
        self.process = process
        self.stdin = stdin
    }

    static func start() throws -> InteropServer {
        let serverDir = TestSupport.repositoryRoot.appendingPathComponent("server").appendingPathComponent("backend")
        let process = Process()
        let node = ProcessInfo.processInfo.environment["WATCHPTT_NODE"].flatMap { $0.isEmpty ? nil : $0 }
        if let node {
            process.executableURL = URL(fileURLWithPath: node)
            process.arguments = ["test/interop/serve.js"]
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["node", "test/interop/serve.js"]
        }
        process.currentDirectoryURL = serverDir
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        try process.run()

        // First line on stdout: the server info JSON.
        var line = Data()
        let handle = stdout.fileHandleForReading
        while !line.contains(UInt8(ascii: "\n")) {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            line.append(chunk)
        }
        guard let end = line.firstIndex(of: UInt8(ascii: "\n")),
              let info = try? JSONDecoder().decode(Info.self, from: line[..<end]) else {
            process.terminate()
            throw XCTSkip("interop server did not start (is `npm ci` done in \(serverDir.path)?)")
        }
        return InteropServer(info: info, process: process, stdin: stdin)
    }

    func stop() {
        // serve.js exits (and removes its temp directory) when stdin closes.
        try? stdin.fileHandleForWriting.close()
        let deadline = Date().addingTimeInterval(10)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning { process.terminate() }
    }
}

// MARK: - Radio station (RadioSession + effects executor)

/// Runs a `RadioSession` like the watch app's `RadioController`: executes its
/// effects with `FallbackTestTransport`s and records what happened.
final class Station: @unchecked Sendable {
    let label: String
    let keyRing = KeyRing()
    private let api: APIClient
    private let clientInfo: ClientInfo
    private let sealer: TxFrameSealer
    private let opener: RxFrameOpener
    private let lock = NSLock()
    private var session: RadioSession
    private var transports: [Int: FallbackTestTransport] = [:]
    private var effects: [RadioEffect] = []
    private var messages: [ServerMessage] = []
    private var received: [ReceivedAudio] = []
    private var frames: [Data] = []

    init(label: String, api: APIClient, configuration: RadioConfiguration, protocolVersion: Int) {
        self.label = label
        self.api = api
        self.clientInfo = ClientInfo(platform: .watchos, app: "interop", protocolVersion: protocolVersion)
        self.sealer = TxFrameSealer(keyRing: keyRing)
        self.opener = RxFrameOpener(keyRing: keyRing)
        self.session = RadioSession(
            configuration: configuration,
            keyRing: keyRing,
            policy: RadioSessionPolicy(preferWebSocket: false, backoff: Backoff(delays: [0.2, 0.5, 1]), tooManySessionsDelay: 0.5)
        )
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func turnOn() { mutate { $0.turnOn(now: Self.now) } }

    func turnOff() { mutate { $0.turnOff() } }

    /// Screen PTT press / release; returns the effects.
    @discardableResult
    func ptt(pressed: Bool) -> [RadioEffect] {
        mutate { pressed ? $0.pttPressed(.screen) : $0.pttReleased(.screen) }
    }

    /// Seals and sends Opus packets for the running transmission.
    func transmit(_ packets: [[UInt8]]) {
        lock.lock()
        let transport = session.activeGeneration.flatMap { transports[$0] }
        lock.unlock()
        for packet in packets {
            if let frame = sealer.seal(opus: packet) { transport?.sendAudio(frame) }
        }
    }

    @discardableResult
    func mutate(_ body: (inout RadioSession) -> [RadioEffect]) -> [RadioEffect] {
        lock.lock()
        defer { lock.unlock() }
        let produced = body(&session)
        execute(produced)
        return produced
    }

    func read<T>(_ body: (RadioSession) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(session)
    }

    /// First recorded effect the matcher accepts.
    func effect<T>(_ match: (RadioEffect) -> T?) -> T? {
        lock.lock()
        defer { lock.unlock() }
        return effects.lazy.compactMap(match).first
    }

    /// First received control message the matcher accepts.
    func message<T>(_ match: (ServerMessage) -> T?) -> T? {
        lock.lock()
        defer { lock.unlock() }
        return messages.lazy.compactMap(match).first
    }

    func audio(_ stream: StreamKey) -> [ReceivedAudio] {
        lock.lock()
        defer { lock.unlock() }
        return received.filter { $0.stream == stream }
    }

    var audio: [ReceivedAudio] {
        lock.lock()
        defer { lock.unlock() }
        return received
    }

    var rawFrames: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return frames
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        effects.removeAll()
        messages.removeAll()
        received.removeAll()
        frames.removeAll()
    }

    /// Called with the lock held.
    private func execute(_ produced: [RadioEffect]) {
        effects += produced
        for effect in produced {
            switch effect {
            case .openTransport(let kind, let generation):
                precondition(kind == .https, "WebSocket transport is not available in this test")
                let transport = FallbackTestTransport(generation: generation, api: api, client: clientInfo) { [weak self] event in
                    self?.handle(event, generation: generation)
                }
                transports[generation] = transport
                transport.start()
            case .closeTransport(let generation):
                transports.removeValue(forKey: generation)?.close()
            case .send(let message, let generation):
                transports[generation]?.send(message)
            case .scheduleReconnect(let delay):
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.mutate { $0.reconnectTimerFired(now: Self.now) }
                }
            case .startTransmit(let target), .restartTransmit(let target):
                sealer.begin(target)
            case .stopTransmit:
                sealer.end()
            case .cancelReconnect, .transmitRejected, .rxStarted, .rxStopped, .clearRx, .privateTargetChanged, .serverError, .stopped:
                break
            }
        }
    }

    private func handle(_ event: TransportEvent, generation: Int) {
        switch event {
        case .opened(let authOk):
            mutate { $0.transportOpened(generation: generation, authOk: authOk, now: Self.now) }
        case .message(let message):
            mutate { session in
                messages.append(message)
                return session.transportMessage(generation: generation, message: message, now: Self.now)
            }
        case .audio(let data):
            lock.lock()
            defer { lock.unlock() }
            guard generation == session.activeGeneration else { return }
            frames.append(data)
            if let audio = opener.open(data) { received.append(audio) }
        case .closed(let reason):
            mutate { $0.transportClosed(generation: generation, reason: reason, now: Self.now) }
        }
    }
}

// MARK: - HTTPS fallback transport for tests

/// Minimal HTTPS fallback transport (PROTOCOL 9.6) on `HTTPClient`: session
/// creation, `down` polling with `cursor = X-Cursor-Start + records received`,
/// serialized `up` uploads, `DELETE` on close. Events are always delivered
/// asynchronously (never from inside `start`/`send`/`close`).
final class FallbackTestTransport: RadioTransport, @unchecked Sendable {
    let kind: TransportKind = .https
    let generation: Int

    private struct State {
        var sessionId: String?
        var closed = false
        var pending: [Record] = []
        var uploading = false
    }

    private let api: APIClient
    private let client: ClientInfo
    private let http: any HTTPClient = URLSessionHTTPClient.shared
    private let onEvent: @Sendable (TransportEvent) -> Void
    private let state = Locked(State())

    init(generation: Int, api: APIClient, client: ClientInfo, onEvent: @escaping @Sendable (TransportEvent) -> Void) {
        self.generation = generation
        self.api = api
        self.client = client
        self.onEvent = onEvent
    }

    func start() {
        Task { await self.run() }
    }

    func send(_ message: ClientMessage) {
        guard let record = try? Record.control(message) else { return }
        enqueue(record)
    }

    func sendAudio(_ frame: Data) {
        enqueue(Record(type: .audio, body: frame))
    }

    func close() {
        let sessionId: String? = state.withLock { s in
            guard !s.closed else { return nil }
            s.closed = true
            return s.sessionId ?? ""
        }
        guard let sessionId else { return }
        let api = self.api
        let onEvent = self.onEvent
        Task {
            if !sessionId.isEmpty { try? await api.deleteRadioHTTPSession(sessionId: sessionId) }
            onEvent(.closed(.closedByClient))
        }
    }

    private var isClosed: Bool { state.withLock { $0.closed } }

    /// Ends the transport from the inside (server or network); emits `.closed` once.
    private func finish(_ reason: TransportCloseReason) {
        let first: Bool = state.withLock { s in
            defer { s.closed = true }
            return !s.closed
        }
        if first { onEvent(.closed(reason)) }
    }

    private func run() async {
        let authOk: AuthOk
        do {
            authOk = try await api.createRadioHTTPSession(client: client)
        } catch let error as APIError {
            finish(error.radioAuthErrorReason.map { .authFailed(reason: $0) } ?? .networkError(String(describing: error)))
            return
        } catch {
            finish(.networkError(String(describing: error)))
            return
        }
        let accepted: Bool = state.withLock { s in
            guard !s.closed else { return false }
            s.sessionId = authOk.sessionId
            return true
        }
        guard accepted else {
            try? await api.deleteRadioHTTPSession(sessionId: authOk.sessionId)
            return
        }
        onEvent(.opened(authOk))
        flush()

        var cursor = 0
        while !isClosed {
            let response: HTTPResponse
            do {
                var request = try api.makeRequest(method: "GET", path: "v1/radio/http/\(authOk.sessionId)/down", body: nil, auth: true)
                guard var components = URLComponents(url: request.url, resolvingAgainstBaseURL: false) else { return finish(.networkError("down URL")) }
                components.queryItems = [URLQueryItem(name: "cursor", value: String(cursor))]
                request.url = components.url!
                request.headers["Accept"] = "application/octet-stream"
                request.timeout = Double(authOk.pollTimeoutMs ?? WatchPTTProtocol.defaultPollTimeoutMs) / 1_000 + 15
                response = try await http.send(request)
            } catch {
                return finish(.networkError(String(describing: error)))
            }
            guard !isClosed else { return }
            switch response.status {
            case 200:
                let start = response.headers["x-cursor-start"].flatMap(Int.init) ?? cursor
                var decoder = RecordStreamDecoder()
                let records: [Record]
                do {
                    records = try decoder.feed(response.body)
                } catch {
                    return finish(.networkError("malformed records"))
                }
                guard decoder.pendingByteCount == 0 else { return finish(.networkError("truncated record")) }
                for record in records {
                    guard !isClosed else { return }
                    switch record.type {
                    case .json:
                        if let message = try? ServerMessage.decode(record.body) { onEvent(.message(message)) }
                    case .audio:
                        onEvent(.audio(record.body))
                    }
                }
                cursor = start + records.count
            case 404:
                return finish(.closedByServer(code: nil, reason: "session_closed"))
            case 401:
                return finish(.authFailed(reason: AuthErrorReason.invalidToken))
            default:
                return finish(.networkError("down: HTTP \(response.status)"))
            }
        }
    }

    private func enqueue(_ record: Record) {
        let start: Bool = state.withLock { s in
            guard !s.closed else { return false }
            s.pending.append(record)
            return s.sessionId != nil && !s.uploading
        }
        if start { flush() }
    }

    /// Uploads pending records in order, one request at a time.
    private func flush() {
        let batch: (String, [Record])? = state.withLock { s in
            guard !s.closed, !s.uploading, let id = s.sessionId, !s.pending.isEmpty else { return nil }
            s.uploading = true
            defer { s.pending.removeAll() }
            return (id, s.pending)
        }
        guard let (sessionId, records) = batch else { return }
        let api = self.api
        let http = self.http
        Task {
            var status = 0
            do {
                var request = try api.makeRequest(method: "POST", path: "v1/radio/http/\(sessionId)/up", body: Record.encode(records), auth: true)
                request.headers["Content-Type"] = "application/octet-stream"
                status = try await http.send(request).status
            } catch {
                status = -1
            }
            self.state.withLock { $0.uploading = false }
            switch status {
            case 200..<300, 429:
                self.flush()
            case 404:
                self.finish(.closedByServer(code: nil, reason: "session_closed"))
            case 401:
                self.finish(.authFailed(reason: AuthErrorReason.invalidToken))
            default:
                self.finish(.networkError("up: HTTP \(status)"))
            }
        }
    }
}
