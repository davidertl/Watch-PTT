import Foundation
import XCTest
@testable import WatchPTTKit

/// Reproduces docs/test-vectors.json byte-for-byte (PROTOCOL 9.4).
final class TestVectorTests: XCTestCase {
    struct Vectors: Decodable {
        let keyHex: String
        let cases: [Case]
    }

    struct Case: Decodable {
        let name: String
        let kind: UInt8
        let channel: UInt16
        let sender: UInt16
        let keyId: UInt8
        let seq: UInt32
        let nonceHex: String
        let opusHex: String
        let headerHex: String
        let aadHex: String
        let ciphertextHex: String
        let tagHex: String
        let frameHex: String
    }

    private func loadVectors() throws -> Vectors {
        let data = try Data(contentsOf: TestSupport.testVectorsURL)
        return try JSONDecoder().decode(Vectors.self, from: data)
    }

    func testVectorFileHasAllCases() throws {
        let vectors = try loadVectors()
        XCTAssertEqual(vectors.cases.map(\.name), [
            "group_client_to_server",
            "group_server_to_client",
            "private_client_to_server",
            "private_server_to_client",
        ])
    }

    func testHeaderAndAAD() throws {
        for c in try loadVectors().cases {
            let header = AudioFrameHeader(kind: try XCTUnwrap(FrameKind(rawValue: c.kind)), channel: c.channel, sender: c.sender, keyId: c.keyId, flags: 0, seq: c.seq)
            XCTAssertEqual(header.bytes.hex, c.headerHex, c.name)
            XCTAssertEqual(header.aad.hex, c.aadHex, c.name)
        }
    }

    func testSealProducesExactFrame() throws {
        let vectors = try loadVectors()
        let key = try AudioCrypto.makeKey(Data([UInt8](hex: vectors.keyHex)))
        for c in vectors.cases {
            let header = AudioFrameHeader(kind: try XCTUnwrap(FrameKind(rawValue: c.kind)), channel: c.channel, sender: c.sender, keyId: c.keyId, flags: 0, seq: c.seq)
            let payload = try AudioCrypto.seal(opus: [UInt8](hex: c.opusHex), key: key, header: header, nonce: [UInt8](hex: c.nonceHex))
            XCTAssertEqual(Array(payload[0..<12]).hex, c.nonceHex, c.name)
            XCTAssertEqual(Array(payload[12..<(payload.count - 16)]).hex, c.ciphertextHex, c.name)
            XCTAssertEqual(Array(payload[(payload.count - 16)...]).hex, c.tagHex, c.name)
            let frame = AudioFrame(header: header, payload: payload)
            XCTAssertEqual(frame.bytes.hex, c.frameHex, c.name)
            XCTAssertEqual([UInt8](frame.data), [UInt8](hex: c.frameHex), c.name)
        }
    }

    func testParseAndOpenFrame() throws {
        let vectors = try loadVectors()
        let key = try AudioCrypto.makeKey(Data([UInt8](hex: vectors.keyHex)))
        for c in vectors.cases {
            let frame = try AudioFrame.parse([UInt8](hex: c.frameHex))
            XCTAssertEqual(frame.header.version, 1)
            XCTAssertEqual(frame.header.kind.rawValue, c.kind, c.name)
            XCTAssertEqual(frame.header.channel, c.channel, c.name)
            XCTAssertEqual(frame.header.sender, c.sender, c.name)
            XCTAssertEqual(frame.header.keyId, c.keyId, c.name)
            XCTAssertEqual(frame.header.flags, 0, c.name)
            XCTAssertEqual(frame.header.seq, c.seq, c.name)
            XCTAssertEqual(try AudioCrypto.openFrame(frame, key: key).hex, c.opusHex, c.name)
        }
    }

    /// The server rewrites channel/sender; the AAD does not cover them, so
    /// a client-to-server frame decrypts after the rewrite (and vice versa).
    func testServerRewriteKeepsAuthentication() throws {
        let vectors = try loadVectors()
        let key = try AudioCrypto.makeKey(Data([UInt8](hex: vectors.keyHex)))
        let pairs = [("group_client_to_server", "group_server_to_client"), ("private_client_to_server", "private_server_to_client")]
        for (upName, downName) in pairs {
            let up = try XCTUnwrap(vectors.cases.first { $0.name == upName })
            let down = try XCTUnwrap(vectors.cases.first { $0.name == downName })
            var rewritten = [UInt8](hex: up.frameHex)
            if up.kind == FrameKind.privateCall.rawValue {
                rewritten[2] = UInt8(down.channel >> 8)
                rewritten[3] = UInt8(down.channel & 0xff)
            }
            rewritten[4] = UInt8(down.sender >> 8)
            rewritten[5] = UInt8(down.sender & 0xff)
            XCTAssertEqual(rewritten.hex, down.frameHex)
            let frame = try AudioFrame.parse(rewritten)
            XCTAssertEqual(try AudioCrypto.openFrame(frame, key: key).hex, up.opusHex)
        }
    }

    func testTamperedAADFailsAuthentication() throws {
        let vectors = try loadVectors()
        let key = try AudioCrypto.makeKey(Data([UInt8](hex: vectors.keyHex)))
        let c = vectors.cases[0]
        // keyId (6) and seq (8...11) are part of the AAD.
        for index in [6, 8, 11] {
            var bytes = [UInt8](hex: c.frameHex)
            bytes[index] ^= 0x01
            let frame = try AudioFrame.parse(bytes)
            XCTAssertThrowsError(try AudioCrypto.openFrame(frame, key: key), "byte \(index)") { error in
                XCTAssertEqual(error as? AudioCrypto.CryptoError, .authenticationFailed)
            }
        }
        // Flipping a bit of the tag fails as well.
        var bytes = [UInt8](hex: c.frameHex)
        bytes[bytes.count - 1] ^= 0x80
        XCTAssertThrowsError(try AudioCrypto.openFrame(try AudioFrame.parse(bytes), key: key))
    }

    func testFrameValidation() {
        XCTAssertThrowsError(try AudioFrame.parse([UInt8](repeating: 1, count: 40))) { error in
            XCTAssertEqual(error as? AudioFrameError, .tooShort(40))
        }
        var tooLong = [UInt8](repeating: 0, count: 1501)
        tooLong[0] = 1
        tooLong[1] = 1
        XCTAssertThrowsError(try AudioFrame.parse(tooLong)) { error in
            XCTAssertEqual(error as? AudioFrameError, .tooLong(1501))
        }
        var badVersion = [UInt8](repeating: 0, count: 41)
        badVersion[0] = 2
        badVersion[1] = 1
        XCTAssertThrowsError(try AudioFrame.parse(badVersion)) { error in
            XCTAssertEqual(error as? AudioFrameError, .unsupportedVersion(2))
        }
        var badKind = [UInt8](repeating: 0, count: 41)
        badKind[0] = 1
        badKind[1] = 3
        XCTAssertThrowsError(try AudioFrame.parse(badKind)) { error in
            XCTAssertEqual(error as? AudioFrameError, .unknownKind(3))
        }
        var minimal = [UInt8](repeating: 0, count: 41)
        minimal[0] = 1
        minimal[1] = 2
        XCTAssertNoThrow(try AudioFrame.parse(minimal))
    }

    func testRandomNonceSealRoundtrip() throws {
        let key = try AudioCrypto.makeKey(Data(repeating: 7, count: 32))
        let header = AudioFrameHeader(kind: .group, channel: 500, keyId: 3, seq: 42)
        let a = try AudioCrypto.makeFrame(opus: [1, 2, 3], key: key, header: header)
        let b = try AudioCrypto.makeFrame(opus: [1, 2, 3], key: key, header: header)
        XCTAssertNotEqual(a.payload, b.payload, "nonces must be random")
        XCTAssertEqual(try AudioCrypto.openFrame(a, key: key), [1, 2, 3])
        XCTAssertThrowsError(try AudioCrypto.makeKey(Data(repeating: 0, count: 16)))
        XCTAssertThrowsError(try AudioCrypto.seal(opus: [], key: key, header: header))
    }
}
