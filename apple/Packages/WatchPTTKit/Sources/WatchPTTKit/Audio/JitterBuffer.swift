import Foundation

/// Per-stream jitter buffer (PROTOCOL 9.4: target 60 ms, max 200 ms).
///
/// The buffer is driven by the playout clock: every 20 ms the mixer calls
/// `pop()`. Playback of a stream starts once `targetFrames` packets are
/// buffered (or the stream has ended). Missing sequence numbers produce
/// `.lost`, which the decoder turns into packet loss concealment (or FEC
/// decoding when the next packet is already available). When the buffered
/// span exceeds `maxFrames` the buffer skips ahead to bound the latency.
///
/// Sequence numbers are uint32 and compared with wrap-around arithmetic.
public struct JitterBuffer: Sendable {
    public enum Output: Equatable, Sendable {
        /// The next packet in sequence.
        case packet([UInt8])
        /// The packet with the next sequence number is missing. `next` is the
        /// following packet if already buffered (usable for Opus in-band FEC).
        case lost(next: [UInt8]?)
        /// Nothing to play (not started, rebuffering or drained).
        case none
    }

    public let targetFrames: Int
    public let maxFrames: Int
    /// Consecutive concealed frames on underrun before rebuffering.
    public let maxConcealFrames: Int
    /// A packet this far behind the playout position starts a new stream
    /// (sender restarted its sequence at 0 with a new `tx_start`).
    public let restartThreshold: Int32

    private var frames: [UInt32: [UInt8]] = [:]
    private var nextSeq: UInt32?
    private var playing = false
    private var concealed = 0
    public private(set) var ended = false

    public init(targetFrames: Int = 3, maxFrames: Int = 10, maxConcealFrames: Int = 5, restartThreshold: Int32 = 50) {
        precondition(targetFrames >= 1 && maxFrames >= targetFrames)
        self.targetFrames = targetFrames
        self.maxFrames = maxFrames
        self.maxConcealFrames = maxConcealFrames
        self.restartThreshold = restartThreshold
    }

    /// Number of buffered packets.
    public var bufferedCount: Int { frames.count }

    /// Whether playback is running (target reached, not rebuffering).
    public var isPlaying: Bool { playing }

    /// The stream ended (`rx_stop`) and every buffered packet was played.
    public var isDrained: Bool { ended && frames.isEmpty }

    /// Signed distance `a - b` with uint32 wrap-around.
    @inline(__always)
    static func distance(_ a: UInt32, _ b: UInt32) -> Int32 {
        Int32(bitPattern: a &- b)
    }

    /// Adds a received packet. Returns `false` if it was dropped (late or duplicate).
    @discardableResult
    public mutating func insert(seq: UInt32, packet: [UInt8]) -> Bool {
        if let next = nextSeq {
            let d = Self.distance(seq, next)
            if d < -restartThreshold {
                // New transmission of the same sender (sequence restarted).
                reset()
            } else if d < 0 {
                return false // too late, already concealed or played
            }
        }
        if ended {
            // Audio after rx_stop: a new transmission started before its
            // rx_start arrived; keep it.
            ended = false
        }
        guard frames[seq] == nil else { return false }
        frames[seq] = packet
        return true
    }

    /// The stream ended (`rx_stop`): play what is buffered without waiting.
    public mutating func markEnded() {
        ended = true
    }

    /// Forgets all state (new transmission).
    public mutating func reset() {
        frames.removeAll(keepingCapacity: true)
        nextSeq = nil
        playing = false
        concealed = 0
        ended = false
    }

    /// Returns what to play for the next 20 ms.
    public mutating func pop() -> Output {
        if !playing {
            guard !frames.isEmpty, frames.count >= targetFrames || ended else { return .none }
            // (Re)start at the oldest buffered packet.
            nextSeq = oldestSeq()
            playing = true
            concealed = 0
        }
        guard var next = nextSeq else { return .none }

        // Bound the latency: skip ahead if the buffered span is too large.
        if let newest = newestSeq(), Self.distance(newest, next) >= Int32(maxFrames) {
            next = newest &- UInt32(targetFrames - 1)
            frames = frames.filter { Self.distance($0.key, next) >= 0 }
            nextSeq = next
        }

        if let packet = frames.removeValue(forKey: next) {
            nextSeq = next &+ 1
            concealed = 0
            return .packet(packet)
        }

        if frames.isEmpty {
            // Underrun.
            if ended {
                playing = false
                return .none
            }
            concealed += 1
            if concealed > maxConcealFrames {
                playing = false
                concealed = 0
                return .none
            }
            nextSeq = next &+ 1
            return .lost(next: nil)
        }

        // A gap: conceal the missing packet, offer the following one for FEC.
        nextSeq = next &+ 1
        return .lost(next: frames[next &+ 1])
    }

    private func oldestSeq() -> UInt32? {
        guard var candidate = frames.keys.first else { return nil }
        for seq in frames.keys where Self.distance(seq, candidate) < 0 {
            candidate = seq
        }
        return candidate
    }

    private func newestSeq() -> UInt32? {
        guard var candidate = frames.keys.first else { return nil }
        for seq in frames.keys where Self.distance(seq, candidate) > 0 {
            candidate = seq
        }
        return candidate
    }
}
