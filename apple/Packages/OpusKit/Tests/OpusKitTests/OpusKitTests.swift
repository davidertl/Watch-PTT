import Foundation
import XCTest
@testable import OpusKit

final class OpusKitTests: XCTestCase {
    /// 20 ms of a sine tone at 48 kHz as Float32, continuing the phase across frames.
    private func sineFrame(index: Int, frequency: Double = 440, amplitude: Double = 0.5) -> [Float] {
        (0..<Opus.frameSamples20ms).map { i in
            let n = Double(index * Opus.frameSamples20ms + i)
            return Float(amplitude * sin(2 * Double.pi * frequency * n / 48_000))
        }
    }

    private func rms(_ samples: [Float]) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sum = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        return (sum / Double(samples.count)).squareRoot()
    }

    func testVersionString() {
        XCTAssertTrue(Opus.versionString.hasPrefix("libopus 1.6.1"), Opus.versionString)
    }

    func testWatchPTTEncoderConfiguration() throws {
        let encoder = try OpusEncoder.watchPTT(bitrate: 32_000)
        XCTAssertEqual(try encoder.bitrate(), 32_000)
        XCTAssertEqual(encoder.sampleRate, 48_000)
        XCTAssertEqual(encoder.channels, 1)
    }

    func testFloatRoundtripPreservesSignal() throws {
        let encoder = try OpusEncoder.watchPTT()
        let decoder = try OpusDecoder()
        var input: [Float] = []
        var output: [Float] = []
        for index in 0..<50 { // 1 s
            let frame = sineFrame(index: index)
            let packet = try encoder.encode(frame)
            XCTAssertGreaterThan(packet.count, 0)
            XCTAssertLessThanOrEqual(packet.count, Opus.maxPacketBytes)
            XCTAssertEqual(try decoder.samples(in: packet), Opus.frameSamples20ms)
            let decoded = try decoder.decodeFloat(packet)
            XCTAssertEqual(decoded.count, Opus.frameSamples20ms)
            input += frame
            output += decoded
        }
        // Skip the first 200 ms (encoder/decoder warm-up and look-ahead delay).
        let inRMS = rms(Array(input[9600...]))
        let outRMS = rms(Array(output[9600...]))
        XCTAssertGreaterThan(outRMS, inRMS * 0.7, "decoded energy too low: \(outRMS) vs \(inRMS)")
        XCTAssertLessThan(outRMS, inRMS * 1.3, "decoded energy too high: \(outRMS) vs \(inRMS)")
    }

    func testInt16Roundtrip() throws {
        let encoder = try OpusEncoder(sampleRate: 48_000, channels: 1, application: .voip)
        try encoder.setBitrate(32_000)
        let decoder = try OpusDecoder(sampleRate: 48_000, channels: 1)
        var lastDecoded: [Int16] = []
        for index in 0..<20 {
            let frame = sineFrame(index: index).map { Int16(($0 * 32_767).rounded()) }
            let packet = try encoder.encode(frame)
            lastDecoded = try decoder.decode(packet)
            XCTAssertEqual(lastDecoded.count, Opus.frameSamples20ms)
        }
        let peak = lastDecoded.map { abs(Int($0)) }.max() ?? 0
        XCTAssertGreaterThan(peak, 8_000, "decoded peak too low: \(peak)")
    }

    func testPacketLossConcealment() throws {
        let encoder = try OpusEncoder.watchPTT()
        let decoder = try OpusDecoder()
        for index in 0..<10 {
            _ = try decoder.decodeFloat(try encoder.encode(sineFrame(index: index)))
        }
        // One lost packet: PLC continues the signal.
        let concealed = try decoder.decodeLossFloat()
        XCTAssertEqual(concealed.count, Opus.frameSamples20ms)
        XCTAssertGreaterThan(rms(concealed), 0.01, "PLC should extrapolate the tone")

        let concealedInt16 = try decoder.decodeLoss()
        XCTAssertEqual(concealedInt16.count, Opus.frameSamples20ms)

        // Decoding continues normally after the loss.
        let next = try decoder.decodeFloat(try encoder.encode(sineFrame(index: 12)))
        XCTAssertEqual(next.count, Opus.frameSamples20ms)
    }

    func testInbandFECDecode() throws {
        let encoder = try OpusEncoder.watchPTT()
        try encoder.setPacketLossPercentage(20)
        let decoder = try OpusDecoder()
        var packets: [[UInt8]] = []
        for index in 0..<10 {
            packets.append(try encoder.encode(sineFrame(index: index)))
        }
        for packet in packets[0..<8] { _ = try decoder.decodeFloat(packet) }
        // Packet 8 is "lost": recover it from the FEC data in packet 9.
        let recovered = try decoder.decodeFloat(packets[9], fec: true, frameSize: Opus.frameSamples20ms)
        XCTAssertEqual(recovered.count, Opus.frameSamples20ms)
        let current = try decoder.decodeFloat(packets[9])
        XCTAssertEqual(current.count, Opus.frameSamples20ms)
    }

    func testInvalidFrameSizeThrows() throws {
        let encoder = try OpusEncoder.watchPTT()
        XCTAssertThrowsError(try encoder.encode([Float](repeating: 0, count: 1000))) { error in
            XCTAssertEqual(error as? OpusError, .badArgument)
        }
        XCTAssertThrowsError(try encoder.encode([Float]()))
    }

    func testInvalidPacketThrows() throws {
        let decoder = try OpusDecoder()
        XCTAssertThrowsError(try decoder.decodeFloat([]))
        // TOC byte announcing code 3 (arbitrary frame count) without a count byte.
        XCTAssertThrowsError(try decoder.decodeFloat([0x03]))
    }

    func testResetKeepsCodecsUsable() throws {
        let encoder = try OpusEncoder.watchPTT()
        let decoder = try OpusDecoder()
        _ = try decoder.decodeFloat(try encoder.encode(sineFrame(index: 0)))
        try encoder.reset()
        try decoder.reset()
        XCTAssertEqual(try decoder.decodeFloat(try encoder.encode(sineFrame(index: 1))).count, Opus.frameSamples20ms)
    }

    func testErrorDescription() {
        XCTAssertTrue(OpusError.badArgument.description.contains("-1"))
    }
}
