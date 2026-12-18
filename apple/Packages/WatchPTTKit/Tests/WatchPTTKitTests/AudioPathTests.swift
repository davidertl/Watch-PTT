import Foundation
import XCTest
@testable import WatchPTTKit

/// Fake decoder: a packet `[v]` decodes to `frameSamples` samples of value
/// `Float(v) / 100`; concealment yields -0.01 (or FEC of `next` as -value).
final class FakeDecoder: AudioStreamDecoder {
    let frameSamples: Int
    private(set) var log: [String] = []

    init(frameSamples: Int = 4) {
        self.frameSamples = frameSamples
    }

    func decode(_ packet: [UInt8]) -> [Float]? {
        log.append("d\(packet[0])")
        return [Float](repeating: Float(packet[0]) / 100, count: frameSamples)
    }

    func conceal(next: [UInt8]?) -> [Float]? {
        if let next {
            log.append("fec\(next[0])")
            return [Float](repeating: -Float(next[0]) / 100, count: frameSamples)
        }
        log.append("plc")
        return [Float](repeating: -0.01, count: frameSamples)
    }
}

final class JitterBufferTests: XCTestCase {
    func testWaitsForTargetThenPlaysInOrder() {
        var jb = JitterBuffer(targetFrames: 3, maxFrames: 10)
        XCTAssertEqual(jb.pop(), .none)
        jb.insert(seq: 1, packet: [1])
        jb.insert(seq: 0, packet: [0])
        XCTAssertEqual(jb.pop(), .none, "below target (60 ms)")
        jb.insert(seq: 2, packet: [2])
        XCTAssertEqual(jb.pop(), .packet([0]))
        XCTAssertEqual(jb.pop(), .packet([1]))
        XCTAssertEqual(jb.pop(), .packet([2]))
        XCTAssertTrue(jb.isPlaying)
    }

    func testGapProducesLossWithNextPacketForFEC() {
        var jb = JitterBuffer(targetFrames: 2, maxFrames: 10)
        jb.insert(seq: 0, packet: [0])
        jb.insert(seq: 2, packet: [2])
        jb.insert(seq: 3, packet: [3])
        XCTAssertEqual(jb.pop(), .packet([0]))
        XCTAssertEqual(jb.pop(), .lost(next: [2]))
        XCTAssertEqual(jb.pop(), .packet([2]))
        XCTAssertEqual(jb.pop(), .packet([3]))
    }

    func testLatePacketsAndDuplicatesAreDropped() {
        var jb = JitterBuffer(targetFrames: 1, maxFrames: 10)
        XCTAssertTrue(jb.insert(seq: 5, packet: [5]))
        XCTAssertFalse(jb.insert(seq: 5, packet: [5]), "duplicate")
        XCTAssertEqual(jb.pop(), .packet([5]))
        XCTAssertFalse(jb.insert(seq: 4, packet: [4]), "late")
        XCTAssertFalse(jb.insert(seq: 5, packet: [5]), "already played")
    }

    func testUnderrunConcealsThenRebuffers() {
        var jb = JitterBuffer(targetFrames: 2, maxFrames: 10, maxConcealFrames: 2)
        jb.insert(seq: 0, packet: [0])
        jb.insert(seq: 1, packet: [1])
        XCTAssertEqual(jb.pop(), .packet([0]))
        XCTAssertEqual(jb.pop(), .packet([1]))
        XCTAssertEqual(jb.pop(), .lost(next: nil))
        XCTAssertEqual(jb.pop(), .lost(next: nil))
        XCTAssertEqual(jb.pop(), .none, "rebuffering after max concealment")
        XCTAssertFalse(jb.isPlaying)
        // seq 2 and 3 were concealed; 4 and 5 restart playback.
        XCTAssertFalse(jb.insert(seq: 3, packet: [3]))
        jb.insert(seq: 4, packet: [4])
        XCTAssertEqual(jb.pop(), .none)
        jb.insert(seq: 5, packet: [5])
        XCTAssertEqual(jb.pop(), .packet([4]))
        XCTAssertEqual(jb.pop(), .packet([5]))
    }

    func testLatencyIsBounded() {
        var jb = JitterBuffer(targetFrames: 3, maxFrames: 10)
        for seq in UInt32(0)..<15 {
            jb.insert(seq: seq, packet: [UInt8(seq)])
        }
        // 15 frames buffered (300 ms) > max 200 ms: skip to newest - 2.
        XCTAssertEqual(jb.pop(), .packet([12]))
        XCTAssertEqual(jb.pop(), .packet([13]))
        XCTAssertEqual(jb.pop(), .packet([14]))
        XCTAssertEqual(jb.bufferedCount, 0)
    }

    func testEndedStreamDrainsWithoutTarget() {
        var jb = JitterBuffer(targetFrames: 3, maxFrames: 10)
        jb.insert(seq: 0, packet: [0])
        XCTAssertEqual(jb.pop(), .none)
        jb.markEnded()
        XCTAssertEqual(jb.pop(), .packet([0]))
        XCTAssertTrue(jb.isDrained)
        XCTAssertEqual(jb.pop(), .none)
    }

    func testSequenceRestartIsDetected() {
        var jb = JitterBuffer(targetFrames: 1, maxFrames: 10, restartThreshold: 50)
        for seq in UInt32(500)..<503 {
            jb.insert(seq: seq, packet: [1])
            XCTAssertEqual(jb.pop(), .packet([1]))
        }
        // New transmission of the same sender starts at 0 again.
        XCTAssertTrue(jb.insert(seq: 0, packet: [9]))
        XCTAssertEqual(jb.pop(), .packet([9]))
    }

    func testWrapAround() {
        var jb = JitterBuffer(targetFrames: 2, maxFrames: 10)
        jb.insert(seq: UInt32.max, packet: [1])
        jb.insert(seq: 0, packet: [2])
        XCTAssertEqual(jb.pop(), .packet([1]))
        XCTAssertEqual(jb.pop(), .packet([2]))
        XCTAssertEqual(JitterBuffer.distance(0, UInt32.max), 1)
        XCTAssertEqual(JitterBuffer.distance(UInt32.max, 0), -1)
    }
}

final class MixerTests: XCTestCase {
    private func makeMixer() -> StreamMixer {
        StreamMixer(frameSamples: 4, idleLimitFrames: 3, makeBuffer: { JitterBuffer(targetFrames: 1, maxFrames: 10) }, makeDecoder: { FakeDecoder() })
    }

    private let groupStream = StreamKey(kind: .group, channel: 123, sender: 456)
    private let privateStream = StreamKey(kind: .privateCall, channel: 789, sender: 789)

    func testSilenceWithoutStreams() {
        XCTAssertNil(makeMixer().renderFrame())
    }

    func testMixesSeveralStreams() throws {
        let mixer = makeMixer()
        mixer.push(ReceivedAudio(stream: groupStream, seq: 0, opus: [10]))
        mixer.push(ReceivedAudio(stream: privateStream, seq: 0, opus: [20]))
        XCTAssertEqual(mixer.activeStreamCount, 2)
        let frame = try XCTUnwrap(mixer.renderFrame())
        XCTAssertEqual(frame.count, 4)
        XCTAssertEqual(frame[0], 0.3, accuracy: 0.0001)
    }

    func testGainMuteAndClipping() throws {
        let mixer = makeMixer()
        mixer.gain = 0.5
        mixer.push(ReceivedAudio(stream: groupStream, seq: 0, opus: [100]))
        XCTAssertEqual(try XCTUnwrap(mixer.renderFrame())[0], 0.5, accuracy: 0.0001)
        mixer.gain = 1
        mixer.push(ReceivedAudio(stream: groupStream, seq: 1, opus: [200]))
        mixer.push(ReceivedAudio(stream: privateStream, seq: 0, opus: [200]))
        XCTAssertEqual(try XCTUnwrap(mixer.renderFrame())[0], 1, "clipped")
        mixer.muted = true
        mixer.push(ReceivedAudio(stream: groupStream, seq: 2, opus: [10]))
        XCTAssertNil(mixer.renderFrame())
        mixer.gain = 7
        XCTAssertEqual(mixer.gain, 1)
    }

    func testEndedStreamIsRemovedAfterDraining() {
        let mixer = makeMixer()
        mixer.push(ReceivedAudio(stream: groupStream, seq: 0, opus: [10]))
        mixer.endStream(groupStream)
        XCTAssertNotNil(mixer.renderFrame())
        XCTAssertEqual(mixer.activeStreamCount, 0)
    }

    func testIdleStreamIsRemoved() {
        let mixer = makeMixer()
        mixer.push(ReceivedAudio(stream: groupStream, seq: 0, opus: [10]))
        _ = mixer.renderFrame()
        for _ in 0..<20 { _ = mixer.renderFrame() }
        XCTAssertEqual(mixer.activeStreamCount, 0)
    }

    func testStartStreamResetsBuffer() {
        let mixer = makeMixer()
        mixer.push(ReceivedAudio(stream: groupStream, seq: 100, opus: [1]))
        _ = mixer.renderFrame()
        mixer.startStream(groupStream)
        mixer.push(ReceivedAudio(stream: groupStream, seq: 0, opus: [2]))
        XCTAssertEqual(mixer.renderFrame()?.first ?? 0, 0.02, accuracy: 0.0001)
    }

    func testRendererServesArbitraryBlockSizes() {
        let mixer = makeMixer()
        for seq in UInt32(0)..<3 {
            mixer.push(ReceivedAudio(stream: groupStream, seq: seq, opus: [UInt8(seq + 1)]))
        }
        let renderer = PlayoutRenderer(mixer: mixer)
        let a = renderer.render(count: 3)
        let b = renderer.render(count: 6)
        let c = renderer.render(count: 7)
        let all = a + b + c
        XCTAssertEqual(all.count, 16)
        XCTAssertEqual(Array(all[0..<4]), [0.01, 0.01, 0.01, 0.01])
        XCTAssertEqual(Array(all[4..<8]), [0.02, 0.02, 0.02, 0.02])
        XCTAssertEqual(Array(all[8..<12]), [0.03, 0.03, 0.03, 0.03])
        // After the last packet: concealment, never a crash.
        XCTAssertEqual(all[12], -0.01)
    }

    func testPCMFramer() {
        var framer = PCMFramer(frameSamples: 960)
        XCTAssertTrue(framer.append([Float](repeating: 0.1, count: 500)).isEmpty)
        let frames = framer.append([Float](repeating: 0.2, count: 1500))
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0].count, 960)
        XCTAssertEqual(frames[0][499], 0.1)
        XCTAssertEqual(frames[0][500], 0.2)
        XCTAssertEqual(framer.pendingCount, 80)
        framer.reset()
        XCTAssertEqual(framer.pendingCount, 0)
    }
}

final class FrameSealingTests: XCTestCase {
    private let groupKey = Data(repeating: 0x11, count: 32)
    private let newGroupKey = Data(repeating: 0x22, count: 32)
    private let pairKey = Data(repeating: 0x33, count: 32)

    /// Applies the server rewrite of PROTOCOL 9.4.
    private func serverRewrite(_ frame: Data, senderNumber: UInt16) -> [UInt8] {
        var bytes = [UInt8](frame)
        if bytes[1] == FrameKind.privateCall.rawValue {
            bytes[2] = UInt8(senderNumber >> 8)
            bytes[3] = UInt8(senderNumber & 0xff)
        }
        bytes[4] = UInt8(senderNumber >> 8)
        bytes[5] = UInt8(senderNumber & 0xff)
        return bytes
    }

    func testGroupTransmitToReceive() throws {
        let senderRing = KeyRing()
        senderRing.setGroupKey(group: 123, keyId: 4, key: groupKey)
        let sealer = TxFrameSealer(keyRing: senderRing)
        XCTAssertNil(sealer.seal(opus: [1]), "not transmitting")
        sealer.begin(.group(123))
        let first = try XCTUnwrap(sealer.seal(opus: [1, 2, 3]))
        let second = try XCTUnwrap(sealer.seal(opus: [4]))
        let parsed = try AudioFrame.parse([UInt8](first))
        XCTAssertEqual(parsed.header, AudioFrameHeader(kind: .group, channel: 123, sender: 0, keyId: 4, flags: 0, seq: 0))
        XCTAssertEqual(try AudioFrame.parse([UInt8](second)).header.seq, 1)

        let receiverRing = KeyRing()
        receiverRing.setGroupKey(group: 123, keyId: 4, key: groupKey)
        let opener = RxFrameOpener(keyRing: receiverRing)
        let received = try XCTUnwrap(opener.open(serverRewrite(first, senderNumber: 456)))
        XCTAssertEqual(received, ReceivedAudio(stream: StreamKey(kind: .group, channel: 123, sender: 456), seq: 0, opus: [1, 2, 3]))

        // A new transmission restarts the sequence at 0.
        sealer.end()
        XCTAssertNil(sealer.seal(opus: [1]))
        sealer.begin(.group(123))
        XCTAssertEqual(try AudioFrame.parse([UInt8](try XCTUnwrap(sealer.seal(opus: [1])))).header.seq, 0)
    }

    func testPrivateTransmitToReceive() throws {
        let senderRing = KeyRing()
        senderRing.setPrivateKey(number: 789, keyId: 7, key: pairKey)
        let sealer = TxFrameSealer(keyRing: senderRing)
        sealer.begin(.privateCall(789))
        let frame = try XCTUnwrap(sealer.seal(opus: [9, 9]))
        XCTAssertEqual(try AudioFrame.parse([UInt8](frame)).header.channel, 789)

        // The receiver (number 789) knows the pair key under the caller's number 456.
        let receiverRing = KeyRing()
        receiverRing.setPrivateKey(number: 456, keyId: 7, key: pairKey)
        let received = try XCTUnwrap(RxFrameOpener(keyRing: receiverRing).open(serverRewrite(frame, senderNumber: 456)))
        XCTAssertEqual(received.stream, StreamKey(kind: .privateCall, channel: 456, sender: 456))
        XCTAssertEqual(received.opus, [9, 9])
    }

    func testUnknownKeyIdAndWrongKeyAreDropped() throws {
        let ring = KeyRing()
        ring.setGroupKey(group: 123, keyId: 1, key: groupKey)
        let sealer = TxFrameSealer(keyRing: ring)
        sealer.begin(.group(123))
        let frame = serverRewrite(try XCTUnwrap(sealer.seal(opus: [5])), senderNumber: 456)

        let other = KeyRing()
        other.setGroupKey(group: 123, keyId: 2, key: groupKey)
        XCTAssertNil(RxFrameOpener(keyRing: other).open(frame), "unknown keyId")
        let wrong = KeyRing()
        wrong.setGroupKey(group: 123, keyId: 1, key: newGroupKey)
        XCTAssertNil(RxFrameOpener(keyRing: wrong).open(frame), "authentication fails")
        XCTAssertNil(RxFrameOpener(keyRing: ring).open([0, 1, 2]), "malformed")
    }

    func testKeyRotationKeepsPreviousKey() throws {
        let ring = KeyRing()
        ring.setGroupKey(group: 123, keyId: 0, key: groupKey)
        let sealer = TxFrameSealer(keyRing: ring)
        sealer.begin(.group(123))
        let old = serverRewrite(try XCTUnwrap(sealer.seal(opus: [1])), senderNumber: 456)
        ring.setGroupKey(group: 123, keyId: 1, key: newGroupKey)
        XCTAssertEqual(ring.currentGroupKey(123)?.keyId, 1)
        let new = serverRewrite(try XCTUnwrap(sealer.seal(opus: [2])), senderNumber: 456)
        XCTAssertEqual(try AudioFrame.parse(new).header.keyId, 1)
        let opener = RxFrameOpener(keyRing: ring)
        XCTAssertEqual(opener.open(old)?.opus, [1], "previous key still accepted")
        XCTAssertEqual(opener.open(new)?.opus, [2])
        ring.setGroupKey(group: 123, keyId: 2, key: Data(repeating: 0x44, count: 32))
        XCTAssertNil(opener.open(old), "only two keys are kept")
        ring.removeGroup(123)
        XCTAssertFalse(ring.hasGroupKey(123))
        ring.setGroupKey(group: 1, keyId: 0, key: Data(count: 5))
        XCTAssertFalse(ring.hasGroupKey(1), "invalid key length ignored")
    }

    func testFixedNonceSource() throws {
        let ring = KeyRing()
        ring.setGroupKey(group: 123, keyId: 0, key: Data((0..<32).map { UInt8($0) }))
        let sealer = TxFrameSealer(keyRing: ring, nonceSource: { [UInt8](hex: "a0a1a2a3a4a5a6a7a8a9aaab") })
        sealer.begin(.group(123))
        let frame = try XCTUnwrap(sealer.seal(opus: [UInt8](hex: "fc0102030405")))
        // Matches test vector "group_client_to_server".
        XCTAssertEqual([UInt8](frame).hex, "0101007b0000000000000000a0a1a2a3a4a5a6a7a8a9aaab1a197e2e41cefd5d339dca14bf1004a4f880e92bf3bc")
    }
}
