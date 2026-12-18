import Foundation
import XCTest
@testable import WatchPTTKit

final class UtilityTests: XCTestCase {
    // MARK: Invite codes (PROTOCOL 1)

    func testInviteCodeNormalization() {
        XCTAssertEqual(InviteCode.normalize("ABCD-EFGH-JKMN"), "ABCDEFGHJKMN")
        XCTAssertEqual(InviteCode.normalize("abcd efgh jkmn"), "ABCDEFGHJKMN")
        XCTAssertEqual(InviteCode.normalize(" abcd-efgh-jkmn \n"), "ABCDEFGHJKMN")
        // O -> 0, I/L -> 1
        XCTAssertEqual(InviteCode.normalize("OOOO-IIII-LLLL"), "000011111111")
        XCTAssertEqual(InviteCode.normalize("oooo-iiii-llll"), "000011111111")
        // U is not in the Crockford alphabet, wrong lengths are rejected.
        XCTAssertNil(InviteCode.normalize("UUUU-UUUU-UUUU"))
        XCTAssertNil(InviteCode.normalize("ABCD-EFGH-JKM"))
        XCTAssertNil(InviteCode.normalize("ABCD-EFGH-JKMNP"))
        XCTAssertNil(InviteCode.normalize("ABCD_EFGH_JKMN"))
        XCTAssertNil(InviteCode.normalize(""))
        XCTAssertEqual(InviteCode.format("abcdefghjkmn"), "ABCD-EFGH-JKMN")
        XCTAssertNil(InviteCode.format("abc"))
    }

    func testInviteCodePartialFormatting() {
        XCTAssertEqual(InviteCode.formatPartial(""), "")
        XCTAssertEqual(InviteCode.formatPartial("abc"), "ABC")
        XCTAssertEqual(InviteCode.formatPartial("abcde"), "ABCD-E")
        XCTAssertEqual(InviteCode.formatPartial("ABCD-EFGH-JKMNXYZ"), "ABCD-EFGH-JKMN")
        XCTAssertEqual(InviteCode.formatPartial("o-i-l-u"), "011")
    }

    // MARK: Validation

    func testNumbers() {
        XCTAssertTrue(Validation.isValidGroup(100))
        XCTAssertTrue(Validation.isValidGroup(999))
        XCTAssertFalse(Validation.isValidGroup(99))
        XCTAssertFalse(Validation.isValidGroup(1000))
        XCTAssertTrue(Validation.isValidCallNumber(456))
        XCTAssertEqual(Validation.parseThreeDigit("123"), 123)
        XCTAssertEqual(Validation.parseThreeDigit(" 999 "), 999)
        XCTAssertNil(Validation.parseThreeDigit("099"))
        XCTAssertNil(Validation.parseThreeDigit("12a"))
        XCTAssertNil(Validation.parseThreeDigit("1234"))
    }

    func testDisplayNames() {
        XCTAssertEqual(Validation.normalizeDisplayName("  Anna  "), "Anna")
        XCTAssertNil(Validation.normalizeDisplayName("   "))
        XCTAssertNil(Validation.normalizeDisplayName("Anna\u{7}"))
        XCTAssertEqual(Validation.normalizeDisplayName(String(repeating: "x", count: 32))?.count, 32)
        XCTAssertNil(Validation.normalizeDisplayName(String(repeating: "x", count: 33)))
        // NFC: "e" + combining acute counts as one scalar after normalization.
        let decomposed = String(repeating: "e\u{301}", count: 32)
        XCTAssertEqual(Validation.normalizeDisplayName(decomposed)?.unicodeScalars.count, 32)
        // Emoji count as Unicode scalars (as on the server).
        XCTAssertNotNil(Validation.normalizeDisplayName("Funk 📻"))
    }

    func testPairingCodeAndNotes() {
        XCTAssertEqual(Validation.normalizePairingCode("482 913"), "482913")
        XCTAssertNil(Validation.normalizePairingCode("48291"))
        XCTAssertNil(Validation.normalizePairingCode("48291a"))
        XCTAssertEqual(Validation.normalizeInviteNote("  "), .some(nil))
        XCTAssertEqual(Validation.normalizeInviteNote(" Team "), .some("Team"))
        XCTAssertTrue(Validation.normalizeInviteNote(String(repeating: "n", count: 65)) == nil, "too long")
    }

    func testRoleRankRule() {
        XCTAssertEqual(Role.user.creatableInviteRoles, [])
        XCTAssertEqual(Role.moderator.creatableInviteRoles, [.user])
        XCTAssertEqual(Role.admin.creatableInviteRoles, [.user, .moderator, .admin])
        XCTAssertFalse(Role.user.canManageInvites)
        XCTAssertTrue(Role.moderator.canManageInvites)
        XCTAssertTrue(Role.user < Role.moderator && Role.moderator < Role.admin)
    }

    // MARK: Server URL

    func testServerURLNormalization() {
        XCTAssertEqual(ServerURL.normalize("ptt.example.com")?.absoluteString, "https://ptt.example.com")
        XCTAssertEqual(ServerURL.normalize("https://PTT.Example.com/")?.absoluteString, "https://ptt.example.com")
        XCTAssertEqual(ServerURL.normalize(" https://example.com/ptt/ ")?.absoluteString, "https://example.com/ptt")
        XCTAssertEqual(ServerURL.normalize("https://example.com:8443")?.absoluteString, "https://example.com:8443")
        XCTAssertEqual(ServerURL.normalize("http://localhost:3000")?.absoluteString, "http://localhost:3000")
        XCTAssertNil(ServerURL.normalize("http://ptt.example.com"))
        XCTAssertNil(ServerURL.normalize("ftp://ptt.example.com"))
        XCTAssertNil(ServerURL.normalize("https://example.com/?x=1"))
        XCTAssertNil(ServerURL.normalize("https://user:pw@example.com"))
        XCTAssertNil(ServerURL.normalize(""))
        XCTAssertNil(ServerURL.normalize("exa mple.com"))
    }

    func testWebSocketURL() {
        XCTAssertEqual(ServerURL.webSocketURL(for: URL(string: "https://ptt.example.com")!)?.absoluteString, "wss://ptt.example.com/v1/radio")
        XCTAssertEqual(ServerURL.webSocketURL(for: URL(string: "https://example.com/ptt")!)?.absoluteString, "wss://example.com/ptt/v1/radio")
        XCTAssertEqual(ServerURL.webSocketURL(for: URL(string: "http://127.0.0.1:3000")!)?.absoluteString, "ws://127.0.0.1:3000/v1/radio")
        XCTAssertEqual(ServerURL.endpoint(URL(string: "https://x.org")!, "v1/radio/http/abc/down").absoluteString, "https://x.org/v1/radio/http/abc/down")
    }

    // MARK: Watch provisioning payload (PROTOCOL 5.1)

    func testWatchProvisionPayload() {
        let provision = WatchProvision(serverUrl: "https://ptt.example.com", enrollCode: "abc")
        let payload = provision.watchConnectivityPayload
        XCTAssertNotNil(payload["provision"] as? [String: Any])
        XCTAssertEqual(WatchProvision(watchConnectivityPayload: payload), provision)
        XCTAssertNil(WatchProvision(watchConnectivityPayload: ["other": 1]))
        XCTAssertNil(WatchProvision(watchConnectivityPayload: ["provision": ["serverUrl": "x"]]))
    }

    func testAudioProfileSupport() {
        XCTAssertTrue(AudioProfile.standard.isSupported)
        XCTAssertTrue(AudioProfile(codec: "opus", sampleRate: 48_000, channels: 1, frameMs: 20, bitrate: 64_000).isSupported)
        XCTAssertFalse(AudioProfile(codec: "opus", sampleRate: 16_000, channels: 1, frameMs: 20, bitrate: 32_000).isSupported)
    }

    func testAudioProfileBitrateClamp() {
        XCTAssertEqual(AudioProfile.clampedBitrate(32_000), 32_000)
        XCTAssertEqual(AudioProfile.clampedBitrate(6_000), 6_000)
        XCTAssertEqual(AudioProfile.clampedBitrate(510_000), 510_000)
        XCTAssertEqual(AudioProfile.clampedBitrate(1), 6_000)
        XCTAssertEqual(AudioProfile.clampedBitrate(-5), 6_000)
        XCTAssertEqual(AudioProfile.clampedBitrate(1_000_000), 510_000)
    }

    // MARK: Records (PROTOCOL 9.6)

    func testRecordEncoding() throws {
        let record = Record(type: .json, body: Data(#"{"type":"ping"}"#.utf8))
        let encoded = [UInt8](record.encoded)
        XCTAssertEqual(Array(encoded[0..<5]), [0x01, 0x00, 0x00, 0x00, 0x0f])
        XCTAssertEqual(encoded.count, 5 + 15)
        let audio = Record(type: .audio, body: Data([1, 2, 3]))
        XCTAssertEqual([UInt8](Record.encode([record, audio])).suffix(8), [0x02, 0, 0, 0, 3, 1, 2, 3])
        XCTAssertEqual(try Record.control(.ping).body, try ClientMessage.ping.jsonData())
    }

    func testRecordStreamDecoderHandlesArbitrarySplits() throws {
        let records = [
            Record(type: .json, body: Data(#"{"type":"pong","t":1}"#.utf8)),
            Record(type: .audio, body: Data((0..<60).map { UInt8($0) })),
            Record(type: .json, body: Data()),
            Record(type: .audio, body: Data([9])),
        ]
        let stream = [UInt8](Record.encode(records))
        for chunkSize in [1, 2, 3, 5, 7, 64, stream.count] {
            var decoder = RecordStreamDecoder()
            var decoded: [Record] = []
            var index = 0
            while index < stream.count {
                let end = min(index + chunkSize, stream.count)
                decoded += try decoder.feed(Data(stream[index..<end]))
                index = end
            }
            XCTAssertEqual(decoded, records, "chunk size \(chunkSize)")
            XCTAssertEqual(decoder.pendingByteCount, 0)
        }
    }

    func testRecordStreamDecoderRejectsGarbage() {
        var decoder = RecordStreamDecoder()
        XCTAssertThrowsError(try decoder.feed(Data([0x07, 0, 0, 0, 0])))
        var small = RecordStreamDecoder(maxBodyLength: 10)
        XCTAssertThrowsError(try small.feed(Data([0x02, 0, 0, 0, 11])))
        var partial = RecordStreamDecoder()
        XCTAssertEqual(try partial.feed(Data([0x02, 0, 0])), [])
        XCTAssertEqual(partial.pendingByteCount, 3)
        partial.reset()
        XCTAssertEqual(partial.pendingByteCount, 0)
    }

    func testBackoff() {
        let backoff = Backoff()
        XCTAssertEqual(backoff.delay(forAttempt: 0), 0)
        XCTAssertEqual(backoff.delay(forAttempt: 1), 1)
        XCTAssertEqual(backoff.delay(forAttempt: 5), 15)
        XCTAssertEqual(backoff.delay(forAttempt: 50), 15)
    }
}
