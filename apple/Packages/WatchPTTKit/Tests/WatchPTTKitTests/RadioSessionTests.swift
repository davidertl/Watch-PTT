import Foundation
import XCTest
@testable import WatchPTTKit

final class RadioSessionTests: XCTestCase {
    private let me = User(id: "u1", displayName: "Anna", callNumber: 123, role: .user, createdAt: 0)
    private let key = Data(repeating: 1, count: 32)
    private let key2 = Data(repeating: 2, count: 32)

    private func authOk(heartbeat: Int = 15_000) -> AuthOk {
        AuthOk(sessionId: "s", user: me, audio: .standard, heartbeatMs: heartbeat)
    }

    private func makeSession(group: Int? = 200, hardwareGroup: Int? = 300, privateNumber: Int? = 456, selection: TargetSelection = .group) -> RadioSession {
        RadioSession(configuration: RadioConfiguration(group: group, hardwareGroup: hardwareGroup, privateNumber: privateNumber, selection: selection))
    }

    /// Turns the radio on and brings generation 1 online, joined and call ready.
    private func onlineSession(selection: TargetSelection = .group) -> RadioSession {
        var s = makeSession(selection: selection)
        _ = s.turnOn(now: 0)
        _ = s.transportOpened(generation: 1, authOk: authOk(), now: 0)
        _ = s.transportMessage(generation: 1, message: .joined(GroupKeyInfo(group: 200, key: key, keyId: 0), listeners: 2), now: 0)
        _ = s.transportMessage(generation: 1, message: .joined(GroupKeyInfo(group: 300, key: key, keyId: 3), listeners: 5), now: 0)
        _ = s.transportMessage(generation: 1, message: .callReady(CallReady(number: 456, name: "Ben", online: true, key: key2, keyId: 1)), now: 0)
        return s
    }

    // MARK: Connect and subscribe

    func testTurnOnConnectsViaWebSocketAndSubscribes() {
        var s = makeSession()
        XCTAssertEqual(s.turnOn(now: 0), [.openTransport(.webSocket, generation: 1)])
        XCTAssertEqual(s.connection, .connecting(.webSocket))
        XCTAssertEqual(s.turnOn(now: 0), [], "already on")
        let effects = s.transportOpened(generation: 1, authOk: authOk(), now: 0)
        XCTAssertEqual(effects, [
            .send(.join(group: 200), generation: 1),
            .send(.join(group: 300), generation: 1),
            .send(.callOpen(number: 456), generation: 1),
        ])
        XCTAssertEqual(s.connection, .online(.webSocket))
        XCTAssertEqual(s.user, me)
        XCTAssertEqual(s.activeGeneration, 1)
        XCTAssertEqual(s.groups[200], GroupStatus(group: 200, joined: false))
    }

    func testSameGroupAndHardwareGroupIsJoinedOnce() {
        var s = makeSession(group: 200, hardwareGroup: 200, privateNumber: nil)
        _ = s.turnOn(now: 0)
        XCTAssertEqual(s.transportOpened(generation: 1, authOk: authOk(), now: 0), [.send(.join(group: 200), generation: 1)])
    }

    func testJoinedListenersAndKeys() {
        let s = onlineSession()
        XCTAssertEqual(s.groups[200], GroupStatus(group: 200, joined: true, listeners: 2))
        XCTAssertEqual(s.groups[300]?.listeners, 5)
        XCTAssertEqual(s.keyRing.currentGroupKey(300)?.keyId, 3)
        XCTAssertEqual(s.privateStatus, PrivateStatus(number: 456, name: "Ben", online: true, ready: true))
        var t = s
        _ = t.transportMessage(generation: 1, message: .listeners(group: 200, count: 9), now: 0)
        XCTAssertEqual(t.groups[200]?.listeners, 9)
        _ = t.transportMessage(generation: 1, message: .groupKey(GroupKeyInfo(group: 200, key: key2, keyId: 1)), now: 0)
        XCTAssertEqual(t.keyRing.currentGroupKey(200)?.keyId, 1)
    }

    func testStaleGenerationIsIgnored() {
        var s = onlineSession()
        XCTAssertEqual(s.transportMessage(generation: 99, message: .kicked(reason: "revoked"), now: 0), [])
        XCTAssertEqual(s.transportClosed(generation: 99, reason: .networkError("x"), now: 0), [])
        XCTAssertEqual(s.transportOpened(generation: 99, authOk: authOk(), now: 0), [.closeTransport(generation: 99)])
        XCTAssertEqual(s.connection, .online(.webSocket))
    }

    // MARK: PTT

    func testGroupTransmission() {
        var s = onlineSession()
        XCTAssertEqual(s.pttPressed(.screen), [.send(.txStart(.group(200)), generation: 1), .startTransmit(.group(200))])
        XCTAssertEqual(s.transmitting, TransmitState(target: .group(200), source: .screen))
        XCTAssertEqual(s.pttPressed(.screen), [], "already transmitting")
        XCTAssertEqual(s.pttPressed(.hardware), [], "one transmission at a time")
        _ = s.transportMessage(generation: 1, message: .txAck(target: .group(200), listeners: 4), now: 0)
        XCTAssertEqual(s.txListeners, 4)
        XCTAssertEqual(s.pttReleased(.hardware), [], "other source")
        XCTAssertEqual(s.pttReleased(.screen), [.send(.txStop(.group(200)), generation: 1), .stopTransmit(.group(200))])
        XCTAssertNil(s.transmitting)
        XCTAssertNil(s.txListeners)
    }

    func testPrivateAndHardwareTransmission() {
        var s = onlineSession(selection: .privateCall)
        XCTAssertEqual(s.pttPressed(.screen), [.send(.txStart(.privateCall(456)), generation: 1), .startTransmit(.privateCall(456))])
        _ = s.pttReleased(.screen)
        XCTAssertEqual(s.pttPressed(.hardware), [.send(.txStart(.group(300)), generation: 1), .startTransmit(.group(300))])
        XCTAssertEqual(s.pttReleased(.hardware).last, .stopTransmit(.group(300)))
    }

    func testTransmitRejections() {
        var off = makeSession()
        XCTAssertEqual(off.pttPressed(.screen), [.transmitRejected(.offline)])
        var noTarget = makeSession(group: nil)
        _ = noTarget.turnOn(now: 0)
        _ = noTarget.transportOpened(generation: 1, authOk: authOk(), now: 0)
        XCTAssertEqual(noTarget.pttPressed(.screen), [.transmitRejected(.noTarget)])
        var notJoined = makeSession()
        _ = notJoined.turnOn(now: 0)
        _ = notJoined.transportOpened(generation: 1, authOk: authOk(), now: 0)
        XCTAssertEqual(notJoined.pttPressed(.screen), [.transmitRejected(.notReady)])
        notJoined.select(.privateCall)
        XCTAssertEqual(notJoined.pttPressed(.screen), [.transmitRejected(.notReady)], "no call_ready yet")
    }

    func testIncomingCallReadyAloneDoesNotAllowTransmitting() {
        var s = makeSession(privateNumber: nil, selection: .privateCall)
        _ = s.turnOn(now: 0)
        _ = s.transportOpened(generation: 1, authOk: authOk(), now: 0)
        // Peer 789 opened a call to us: key known, but we did not call_open.
        _ = s.transportMessage(generation: 1, message: .callReady(CallReady(number: 789, name: "Cem", online: true, key: key2, keyId: 0)), now: 0)
        XCTAssertTrue(s.keyRing.hasPrivateKey(789))
        XCTAssertFalse(s.canTransmit(to: .privateCall(789)))
    }

    func testTransmitErrorEndsTransmission() {
        var s = onlineSession()
        _ = s.pttPressed(.screen)
        let effects = s.transportMessage(generation: 1, message: .error(ServerErrorMessage(op: "tx_start", reason: "not_joined", group: 200)), now: 0)
        XCTAssertEqual(effects, [.stopTransmit(.group(200)), .serverError(ServerErrorMessage(op: "tx_start", reason: "not_joined", group: 200))])
        XCTAssertNil(s.transmitting)
    }

    // MARK: Receive

    func testReceiveSourcesAndSpeakers() {
        var s = onlineSession()
        let groupEvent = RxEvent(kind: .group, group: 200, from: Peer(number: 777, name: "Dora"))
        let hwEvent = RxEvent(kind: .group, group: 300, from: Peer(number: 778, name: "Emil"))
        let start = s.transportMessage(generation: 1, message: .rxStart(groupEvent), now: 0)
        XCTAssertEqual(start, [.rxStarted(RxSpeaker(source: .group(200), number: 777, name: "Dora", stream: StreamKey(kind: .group, channel: 200, sender: 777)))])
        _ = s.transportMessage(generation: 1, message: .rxStart(hwEvent), now: 0)
        XCTAssertEqual(s.rxSpeakers.map(\.source), [.group(200), .hardwareGroup(300)])
        let stop = s.transportMessage(generation: 1, message: .rxStop(groupEvent), now: 0)
        XCTAssertEqual(stop.count, 1)
        XCTAssertEqual(s.rxSpeakers.map(\.name), ["Emil"])
    }

    func testIncomingPrivateCallBecomesPrivateTarget() {
        var s = onlineSession()
        let event = RxEvent(kind: .privateCall, group: nil, from: Peer(number: 789, name: "Cem"))
        let effects = s.transportMessage(generation: 1, message: .rxStart(event), now: 0)
        XCTAssertEqual(effects, [
            .rxStarted(RxSpeaker(source: .privateCall, number: 789, name: "Cem", stream: StreamKey(kind: .privateCall, channel: 789, sender: 789))),
            .send(.callClose(number: 456), generation: 1),
            .send(.callOpen(number: 789), generation: 1),
            .privateTargetChanged(789),
        ])
        XCTAssertEqual(s.configuration.privateNumber, 789)
        XCTAssertEqual(s.privateStatus?.number, 789)
        XCTAssertEqual(s.privateStatus?.ready, false, "until call_ready")
        _ = s.transportMessage(generation: 1, message: .callReady(CallReady(number: 789, name: "Cem", online: true, key: key, keyId: 0)), now: 0)
        XCTAssertEqual(s.privateStatus?.ready, true)
    }

    func testIncomingPrivateCallKeepsTargetWhileTransmittingPrivately() {
        var s = onlineSession(selection: .privateCall)
        _ = s.pttPressed(.screen)
        let event = RxEvent(kind: .privateCall, group: nil, from: Peer(number: 789, name: "Cem"))
        XCTAssertEqual(s.transportMessage(generation: 1, message: .rxStart(event), now: 0).count, 1)
        XCTAssertEqual(s.configuration.privateNumber, 456)
    }

    func testIncomingPrivateCallSwitchesWhileTransmittingToGroup() {
        var s = onlineSession()
        _ = s.pttPressed(.screen)
        let event = RxEvent(kind: .privateCall, group: nil, from: Peer(number: 789, name: "Cem"))
        _ = s.transportMessage(generation: 1, message: .rxStart(event), now: 0)
        XCTAssertEqual(s.configuration.privateNumber, 789)
        XCTAssertNotNil(s.transmitting, "group transmission continues")
    }

    // MARK: Configuration changes

    func testGroupChangeWhileOnline() {
        var s = onlineSession()
        _ = s.pttPressed(.screen)
        _ = s.transportMessage(generation: 1, message: .rxStart(RxEvent(kind: .group, group: 200, from: Peer(number: 777, name: "Dora"))), now: 0)
        let effects = s.setGroup(201)
        XCTAssertEqual(effects, [
            .send(.txStop(.group(200)), generation: 1),
            .stopTransmit(.group(200)),
            .send(.leave(group: 200), generation: 1),
            .rxStopped(RxSpeaker(source: .group(200), number: 777, name: "Dora", stream: StreamKey(kind: .group, channel: 200, sender: 777))),
            .send(.join(group: 201), generation: 1),
        ])
        XCTAssertEqual(s.configuration.group, 201)
        XCTAssertNil(s.groups[200])
        _ = s.transportMessage(generation: 1, message: .left(group: 200), now: 0)
        XCTAssertFalse(s.keyRing.hasGroupKey(200))
        XCTAssertEqual(s.setGroup(1000), [], "invalid group ignored")
        XCTAssertEqual(s.setHardwareGroup(nil), [.send(.leave(group: 300), generation: 1)])
    }

    func testGroupChangeWhileOffline() {
        var s = makeSession()
        XCTAssertEqual(s.setGroup(555), [])
        XCTAssertEqual(s.configuration.group, 555)
    }

    func testPrivateNumberChange() {
        var s = onlineSession()
        XCTAssertEqual(s.setPrivateNumber(457), [.send(.callClose(number: 456), generation: 1), .send(.callOpen(number: 457), generation: 1)])
        XCTAssertEqual(s.setPrivateNumber(457), [])
        _ = s.transportMessage(generation: 1, message: .error(ServerErrorMessage(op: "call_open", reason: "unknown_number", number: 457)), now: 0)
        XCTAssertEqual(s.privateStatus?.problem, .unknownNumber)
        // 457 was already closed by the server error; the own number gets no call_open.
        XCTAssertEqual(s.setPrivateNumber(123), [])
        XCTAssertEqual(s.privateStatus?.problem, .ownNumber)
        XCTAssertEqual(s.setPrivateNumber(nil), [])
        XCTAssertNil(s.privateStatus)
    }

    func testDirectoryInfoUpdatesPrivateStatus() {
        var s = makeSession()
        s.updatePeer(number: 456, name: "Ben", online: false)
        XCTAssertEqual(s.privateStatus, PrivateStatus(number: 456, name: "Ben", online: false))
        s.markPeerUnknown(number: 456)
        XCTAssertEqual(s.privateStatus?.problem, .unknownNumber)
    }

    // MARK: Transport selection (PROTOCOL 10)

    func testWebSocketTimeoutFallsBackToHTTPSAndProbesEvery60s() {
        var s = makeSession()
        _ = s.turnOn(now: 0)
        let fallback = s.transportClosed(generation: 1, reason: .connectTimeout, now: 5)
        XCTAssertEqual(fallback, [.closeTransport(generation: 1), .clearRx, .openTransport(.https, generation: 2)])
        XCTAssertEqual(s.connection, .reconnecting(attempt: 1))
        _ = s.transportOpened(generation: 2, authOk: authOk(), now: 6)
        XCTAssertEqual(s.connection, .online(.https))
        XCTAssertEqual(s.tick(now: 30), [], "WebSocket blocked for 60 s")
        XCTAssertEqual(s.tick(now: 65), [.openTransport(.webSocket, generation: 3)])
        XCTAssertEqual(s.probingGeneration, 3)
        XCTAssertEqual(s.tick(now: 66), [], "probe running")
        // The server replaces the HTTPS session when the probe authenticates.
        XCTAssertEqual(s.transportMessage(generation: 2, message: .kicked(reason: "replaced"), now: 66), [])
        let promoted = s.transportOpened(generation: 3, authOk: authOk(), now: 66)
        XCTAssertEqual(promoted, [
            .closeTransport(generation: 2),
            .clearRx,
            .send(.join(group: 200), generation: 3),
            .send(.join(group: 300), generation: 3),
            .send(.callOpen(number: 456), generation: 3),
        ])
        XCTAssertEqual(s.connection, .online(.webSocket))
        XCTAssertEqual(s.transportClosed(generation: 2, reason: .closedByClient, now: 67), [], "old transport is stale")
    }

    func testFailedProbeStaysOnHTTPS() {
        var s = makeSession()
        _ = s.turnOn(now: 0)
        _ = s.transportClosed(generation: 1, reason: .pathUnsatisfied, now: 0)
        _ = s.transportOpened(generation: 2, authOk: authOk(), now: 1)
        XCTAssertEqual(s.tick(now: 61), [.openTransport(.webSocket, generation: 3)])
        XCTAssertEqual(s.transportClosed(generation: 3, reason: .connectTimeout, now: 66), [])
        XCTAssertNil(s.probingGeneration)
        XCTAssertEqual(s.connection, .online(.https))
        XCTAssertEqual(s.tick(now: 100), [])
        XCTAssertEqual(s.tick(now: 127), [.openTransport(.webSocket, generation: 4)])
    }

    func testProbeDuringTransmissionRestartsTransmit() {
        var s = makeSession()
        _ = s.turnOn(now: 0)
        _ = s.transportClosed(generation: 1, reason: .connectTimeout, now: 0)
        _ = s.transportOpened(generation: 2, authOk: authOk(), now: 0)
        _ = s.transportMessage(generation: 2, message: .joined(GroupKeyInfo(group: 200, key: key, keyId: 0), listeners: 1), now: 0)
        _ = s.pttPressed(.screen)
        _ = s.tick(now: 61)
        let effects = s.transportOpened(generation: 3, authOk: authOk(), now: 62)
        XCTAssertEqual(Array(effects.suffix(2)), [.send(.txStart(.group(200)), generation: 3), .restartTransmit(.group(200))])
        XCTAssertNotNil(s.transmitting)
    }

    func testPathUnsatisfiedOnWebSocketSwitchesToHTTPS() {
        var s = onlineSession()
        XCTAssertEqual(s.pathChanged(satisfied: true, now: 10), [])
        let effects = s.pathChanged(satisfied: false, now: 10)
        XCTAssertEqual(effects, [.closeTransport(generation: 1), .clearRx, .openTransport(.https, generation: 2)])
    }

    func testNetworkErrorReconnectsWithBackoff() {
        var s = onlineSession()
        _ = s.pttPressed(.screen)
        let lost = s.transportClosed(generation: 1, reason: .networkError("reset"), now: 10)
        XCTAssertEqual(lost, [.stopTransmit(.group(200)), .closeTransport(generation: 1), .clearRx, .openTransport(.webSocket, generation: 2)], "TX ends on connection loss; first retry immediately")
        XCTAssertNil(s.transmitting)
        XCTAssertFalse(s.keyRing.hasGroupKey(200))
        XCTAssertEqual(s.transportClosed(generation: 2, reason: .networkError("x"), now: 11), [.closeTransport(generation: 2), .clearRx, .scheduleReconnect(after: 1)])
        XCTAssertEqual(s.connection, .reconnecting(attempt: 2))
        XCTAssertEqual(s.reconnectTimerFired(now: 12), [.openTransport(.webSocket, generation: 3)])
        XCTAssertEqual(s.transportClosed(generation: 3, reason: .closedByServer(code: 1006, reason: nil), now: 13), [.closeTransport(generation: 3), .clearRx, .scheduleReconnect(after: 2)])
        _ = s.reconnectTimerFired(now: 15)
        _ = s.transportOpened(generation: 4, authOk: authOk(), now: 15)
        XCTAssertEqual(s.connection, .online(.webSocket))
        XCTAssertEqual(s.transportClosed(generation: 4, reason: .networkError("x"), now: 20).last, .openTransport(.webSocket, generation: 5), "attempts reset after success")
    }

    func testReplacedWithoutProbeReconnectsAfterDelay() {
        var s = onlineSession()
        let effects = s.transportMessage(generation: 1, message: .kicked(reason: "replaced"), now: 0)
        XCTAssertEqual(effects, [.closeTransport(generation: 1), .clearRx, .scheduleReconnect(after: 1)])
    }

    func testTooManySessionsWaits() {
        var s = makeSession()
        _ = s.turnOn(now: 0)
        XCTAssertEqual(s.transportClosed(generation: 1, reason: .authFailed(reason: "too_many_sessions"), now: 0), [.closeTransport(generation: 1), .clearRx, .scheduleReconnect(after: 15)])
    }

    // MARK: Fatal errors and stopping

    func testFatalAuthErrorsStopTheRadio() {
        let cases: [(String, RadioStopReason)] = [
            ("invalid_token", .invalidToken),
            ("banned", .banned),
            ("policy_required", .policyRequired),
            ("protocol_unsupported", .protocolUnsupported),
        ]
        for (reason, stop) in cases {
            var s = makeSession()
            _ = s.turnOn(now: 0)
            let effects = s.transportClosed(generation: 1, reason: .authFailed(reason: reason), now: 0)
            XCTAssertEqual(effects, [.closeTransport(generation: 1), .cancelReconnect, .clearRx, .stopped(stop)], reason)
            XCTAssertEqual(s.connection, .stopped(stop))
            XCTAssertFalse(s.isOn)
        }
        XCTAssertTrue(RadioStopReason.invalidToken.requiresSignOut)
        XCTAssertFalse(RadioStopReason.policyRequired.requiresSignOut)
    }

    func testKickedRevokedStops() {
        var s = onlineSession()
        _ = s.pttPressed(.screen)
        let effects = s.transportMessage(generation: 1, message: .kicked(reason: "revoked"), now: 0)
        XCTAssertEqual(effects, [
            .send(.txStop(.group(200)), generation: 1),
            .stopTransmit(.group(200)),
            .closeTransport(generation: 1),
            .cancelReconnect,
            .clearRx,
            .stopped(.revoked),
        ])
        XCTAssertTrue(RadioStopReason.revoked.requiresSignOut)
        // Turning on again is possible (e.g. after re-enrollment).
        XCTAssertEqual(s.turnOn(now: 1), [.openTransport(.webSocket, generation: 2)])
    }

    func testUnsupportedAudioProfileStops() {
        var s = makeSession()
        _ = s.turnOn(now: 0)
        var ok = authOk()
        ok.audio = AudioProfile(codec: "opus", sampleRate: 16_000, channels: 1, frameMs: 20, bitrate: 16_000)
        XCTAssertEqual(s.transportOpened(generation: 1, authOk: ok, now: 0).last, .stopped(.unsupportedAudioProfile))
    }

    func testTurnOffAndInterruption() {
        var s = onlineSession()
        _ = s.pttPressed(.screen)
        XCTAssertEqual(s.turnOff(), [
            .send(.txStop(.group(200)), generation: 1),
            .stopTransmit(.group(200)),
            .closeTransport(generation: 1),
            .cancelReconnect,
            .clearRx,
        ])
        XCTAssertEqual(s.connection, .off)
        XCTAssertEqual(s.turnOff(), [])
        XCTAssertFalse(s.keyRing.hasGroupKey(200))

        var t = onlineSession()
        XCTAssertEqual(t.stop(.audioInterrupted).last, .stopped(.audioInterrupted))
        XCTAssertEqual(t.connection, .stopped(.audioInterrupted))
        XCTAssertEqual(t.turnOff(), [])
        XCTAssertEqual(t.connection, .off)
    }

    func testReconnectResubscribes() {
        var s = onlineSession()
        _ = s.transportClosed(generation: 1, reason: .networkError("x"), now: 0)
        let effects = s.transportOpened(generation: 2, authOk: authOk(), now: 0)
        XCTAssertEqual(effects, [
            .send(.join(group: 200), generation: 2),
            .send(.join(group: 300), generation: 2),
            .send(.callOpen(number: 456), generation: 2),
        ])
    }

    func testHTTPSOnlyPolicy() {
        var s = RadioSession(configuration: RadioConfiguration(group: 200), policy: RadioSessionPolicy(preferWebSocket: false))
        XCTAssertEqual(s.turnOn(now: 0), [.openTransport(.https, generation: 1)])
        _ = s.transportOpened(generation: 1, authOk: authOk(), now: 0)
        XCTAssertEqual(s.tick(now: 1000), [], "never probes")
    }
}
