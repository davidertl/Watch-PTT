import Foundation
import OpusKit
import WatchPTTKit

/// Opus decoder of one received stream (used by `StreamMixer` on the render
/// thread only).
final class OpusStreamDecoder: AudioStreamDecoder {
    private let decoder: OpusDecoder
    private let frameSamples: Int

    init?(frameSamples: Int = Opus.frameSamples20ms) {
        guard let decoder = try? OpusDecoder(sampleRate: Opus.sampleRate, channels: 1) else { return nil }
        self.decoder = decoder
        self.frameSamples = frameSamples
    }

    func decode(_ packet: [UInt8]) -> [Float]? {
        try? decoder.decodeFloat(packet, frameSize: frameSamples)
    }

    func conceal(next: [UInt8]?) -> [Float]? {
        // In-band FEC of the following packet recovers the lost one when the
        // sender encoded it (OpusEncoder.watchPTT enables FEC); otherwise PLC.
        if let next, let recovered = try? decoder.decodeFloat(next, fec: true, frameSize: frameSamples) {
            return recovered
        }
        return try? decoder.decodeLossFloat(frameSize: frameSamples)
    }
}
