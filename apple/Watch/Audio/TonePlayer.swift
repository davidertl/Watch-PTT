import Foundation
import WatchPTTKit

/// Short signal tones (TX start / end beep, KRT parity; refusal tone).
/// Mixed into the playout by the source node's render block, independent of
/// the receive mixer (which is muted during the own transmission).
final class TonePlayer: @unchecked Sendable {
    enum Tone: Sendable {
        /// Rising double beep when the transmission starts.
        case transmitStart
        /// Falling double beep when the transmission ends.
        case transmitEnd
        /// Low triple beep: PTT refused (not connected, no target).
        case refused
    }

    private struct State {
        var samples: [Float] = []
        var index = 0
    }

    private let sampleRate: Double
    private let state = Locked(State())

    init(sampleRate: Double = 48_000) {
        self.sampleRate = sampleRate
    }

    /// Whether a tone is currently playing (the capture path sends silence
    /// meanwhile so the beep is not transmitted).
    var isPlaying: Bool {
        state.withLock { $0.index < $0.samples.count }
    }

    func play(_ tone: Tone) {
        let samples = render(tone)
        state.withLock { $0 = State(samples: samples, index: 0) }
    }

    func stop() {
        state.withLock { $0 = State() }
    }

    /// Adds the pending tone samples to `out` (audio render thread).
    func mix(into out: UnsafeMutablePointer<Float>, count: Int) {
        state.withLock { s in
            guard s.index < s.samples.count else { return }
            let n = min(count, s.samples.count - s.index)
            for i in 0..<n {
                out[i] = max(-1, min(1, out[i] + s.samples[s.index + i]))
            }
            s.index += n
        }
    }

    // MARK: - Synthesis

    private func render(_ tone: Tone) -> [Float] {
        switch tone {
        case .transmitStart:
            return beep(880, ms: 60) + silence(ms: 25) + beep(1_320, ms: 70)
        case .transmitEnd:
            return beep(1_320, ms: 60) + silence(ms: 25) + beep(880, ms: 70)
        case .refused:
            return beep(440, ms: 70) + silence(ms: 40) + beep(440, ms: 70) + silence(ms: 40) + beep(440, ms: 70)
        }
    }

    private func silence(ms: Double) -> [Float] {
        [Float](repeating: 0, count: Int(sampleRate * ms / 1_000))
    }

    private func beep(_ frequency: Double, ms: Double, amplitude: Float = 0.25) -> [Float] {
        let count = Int(sampleRate * ms / 1_000)
        let fade = max(1, Int(sampleRate * 0.005))
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let envelope = Float(min(1, Double(min(i, count - 1 - i)) / Double(fade)))
            out[i] = amplitude * envelope * Float(sin(2 * Double.pi * frequency * Double(i) / sampleRate))
        }
        return out
    }
}
