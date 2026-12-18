import Foundation
import XCTest
@testable import WatchPTTKit

final class ProtocolMessageTests: XCTestCase {
    private let key32 = Data((0..<32).map { UInt8($0) })
    private var key32Base64: String { key32.base64EncodedString() }

    // MARK: Client -> server

    func testClientMessagesEncodeExactly() throws {
        let client = ClientInfo(platform: .watchos, app: "1.0.0")
        let cases: [(ClientMessage, String)] = [
            (.auth(token: "wpt_abc", client: client), #"{"type":"auth","token":"wpt_abc","client":{"platform":"watchos","app":"1.0.0","protocol":1}}"#),
            (.join(group: 123), #"{"type":"join","group":123}"#),
            (.leave(group: 123), #"{"type":"leave","group":123}"#),
            (.mute(group: 200), #"{"type":"mute","group":200}"#),
            (.unmute(group: 200), #"{"type":"unmute","group":200}"#),
            (.callOpen(number: 456), #"{"type":"call_open","number":456}"#),
            (.callClose(number: 456), #"{"type":"call_close","number":456}"#),
            (.txStart(.group(123)), #"{"type":"tx_start","target":{"kind":"group","group":123}}"#),
            (.txStop(.privateCall(456)), #"{"type":"tx_stop","target":{"kind":"private","number":456}}"#),
            (.ping, #"{"type":"ping"}"#),
        ]
        for (message, expected) in cases {
            XCTAssertEqual(jsonObject(try message.jsonData()), jsonObject(expected), message.type)
        }
    }

    func testClientMessageJSONIsDeterministic() throws {
        XCTAssertEqual(try ClientMessage.txStart(.group(123)).jsonString(), #"{"target":{"group":123,"kind":"group"},"type":"tx_start"}"#)
    }

    // MARK: Server -> client

    private func decode(_ json: String) throws -> ServerMessage {
        try ServerMessage.decode(Data(json.utf8))
    }

    func testAuthOkAndError() throws {
        let json = #"{"type":"auth_ok","sessionId":"s1","user":{"id":"u1","displayName":"Anna","callNumber":123,"role":"user","createdAt":1766000000000},"audio":{"codec":"opus","sampleRate":48000,"channels":1,"frameMs":20,"bitrate":32000},"heartbeatMs":15000}"#
        guard case .authOk(let ok) = try decode(json) else { return XCTFail("not auth_ok") }
        XCTAssertEqual(ok.sessionId, "s1")
        XCTAssertEqual(ok.user, User(id: "u1", displayName: "Anna", callNumber: 123, role: .user, createdAt: 1_766_000_000_000))
        XCTAssertEqual(ok.audio, .standard)
        XCTAssertEqual(ok.heartbeatMs, 15_000)
        XCTAssertNil(ok.pollTimeoutMs)
        XCTAssertEqual(try decode(#"{"type":"auth_error","reason":"invalid_token"}"#), .authError(reason: "invalid_token"))
    }

    func testGroupMessages() throws {
        XCTAssertEqual(
            try decode(#"{"type":"joined","group":123,"key":"\#(key32Base64)","keyId":5,"listeners":3}"#),
            .joined(GroupKeyInfo(group: 123, key: key32, keyId: 5), listeners: 3)
        )
        XCTAssertEqual(try decode(#"{"type":"left","group":123}"#), .left(group: 123))
        XCTAssertEqual(try decode(#"{"type":"muted","group":123,"muted":true}"#), .muted(group: 123, muted: true))
        XCTAssertEqual(try decode(#"{"type":"listeners","group":123,"count":7}"#), .listeners(group: 123, count: 7))
        XCTAssertEqual(
            try decode(#"{"type":"group_key","group":123,"key":"\#(key32Base64)","keyId":255}"#),
            .groupKey(GroupKeyInfo(group: 123, key: key32, keyId: 255))
        )
    }

    func testCallMessages() throws {
        XCTAssertEqual(
            try decode(#"{"type":"call_ready","number":456,"name":"Ben","online":false,"key":"\#(key32Base64)","keyId":0}"#),
            .callReady(CallReady(number: 456, name: "Ben", online: false, key: key32, keyId: 0))
        )
        XCTAssertEqual(try decode(#"{"type":"call_closed","number":456}"#), .callClosed(number: 456))
    }

    func testTxAndRxMessages() throws {
        XCTAssertEqual(
            try decode(#"{"type":"tx_ack","target":{"kind":"group","group":123},"listeners":4}"#),
            .txAck(target: .group(123), listeners: 4)
        )
        XCTAssertEqual(
            try decode(#"{"type":"tx_ack","target":{"kind":"private","number":456},"listeners":1}"#),
            .txAck(target: .privateCall(456), listeners: 1)
        )
        let groupStart = try decode(#"{"type":"rx_start","kind":"group","group":123,"from":{"number":456,"name":"Ben"}}"#)
        XCTAssertEqual(groupStart, .rxStart(RxEvent(kind: .group, group: 123, from: Peer(number: 456, name: "Ben"))))
        let privateStop = try decode(#"{"type":"rx_stop","kind":"private","from":{"number":456,"name":"Ben"}}"#)
        XCTAssertEqual(privateStop, .rxStop(RxEvent(kind: .privateCall, group: nil, from: Peer(number: 456, name: "Ben"))))
        if case .rxStart(let e) = groupStart {
            XCTAssertEqual(e.streamKey, StreamKey(kind: .group, channel: 123, sender: 456))
        }
        if case .rxStop(let e) = privateStop {
            XCTAssertEqual(e.streamKey, StreamKey(kind: .privateCall, channel: 456, sender: 456))
        }
    }

    func testErrorPongKicked() throws {
        XCTAssertEqual(
            try decode(#"{"type":"error","op":"call_open","reason":"unknown_number","number":999}"#),
            .error(ServerErrorMessage(op: "call_open", reason: "unknown_number", number: 999))
        )
        XCTAssertEqual(
            try decode(#"{"type":"error","op":null,"reason":"bad_message"}"#),
            .error(ServerErrorMessage(op: nil, reason: "bad_message"))
        )
        XCTAssertEqual(try decode(#"{"type":"pong","t":1766000000123}"#), .pong(t: 1_766_000_000_123))
        XCTAssertEqual(try decode(#"{"type":"kicked","reason":"replaced"}"#), .kicked(reason: "replaced"))
        XCTAssertEqual(try decode(#"{"type":"future_thing","x":1}"#), .unknown(type: "future_thing"))
    }

    func testInvalidMessagesAreRejected() {
        XCTAssertThrowsError(try decode("not json"))
        XCTAssertThrowsError(try decode(#"{"no":"type"}"#))
        XCTAssertThrowsError(try decode(#"{"type":"joined","group":123}"#))
        // Key must be 32 bytes.
        XCTAssertThrowsError(try decode(#"{"type":"joined","group":123,"key":"AAAA","keyId":0,"listeners":1}"#))
        // keyId must be 0-255.
        XCTAssertThrowsError(try decode(#"{"type":"group_key","group":123,"key":"\#(key32Base64)","keyId":256}"#))
        XCTAssertThrowsError(try decode(#"{"type":"rx_start","kind":"group","from":{"number":1,"name":"x"}}"#))
        XCTAssertThrowsError(try decode(#"{"type":"muted","group":123,"muted":1}"#))
    }

    func testTxTargetCodable() throws {
        let encoded = try JSONEncoder().encode(TxTarget.privateCall(789))
        XCTAssertEqual(jsonObject(encoded), jsonObject(#"{"kind":"private","number":789}"#))
        XCTAssertEqual(try JSONDecoder().decode(TxTarget.self, from: Data(#"{"kind":"group","group":101}"#.utf8)), .group(101))
        XCTAssertThrowsError(try JSONDecoder().decode(TxTarget.self, from: Data(#"{"kind":"radio","group":101}"#.utf8)))
    }
}
