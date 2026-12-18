import Foundation

/// Decoder of one received stream (implemented with OpusKit in the watch app).
/// Called only from the mixer's render path, never concurrently.
public protocol AudioStreamDecoder: AnyObject {
    /// Decodes one packet to `frameSamples` Float32 samples (mono, 48 kHz).
    func decode(_ packet: [UInt8]) -> [Float]?
    /// Conceals one missing packet. `next` is the following packet if
    /// available (Opus in-band FEC), otherwise packet loss concealment.
    func conceal(next: [UInt8]?) -> [Float]?
}

/// Mixes all received streams (group, private call, hardware group) into one
/// mono signal (PROTOCOL 9.3: several speakers at once are mixed).
///
/// Thread-safe: `push` is called from the network queue, `startStream` /
/// `endStream` from the controller, `renderFrame` from the audio render thread.
public final class StreamMixer: @unchecked Sendable {
    public typealias DecoderFactory = @Sendable () -> AudioStreamDecoder?

    private final class Stream {
        var buffer: JitterBuffer
        let decoder: AudioStreamDecoder
        var idleFrames = 0

        init(buffer: JitterBuffer, decoder: AudioStreamDecoder) {
            self.buffer = buffer
            self.decoder = decoder
        }
    }

    private struct State {
        var streams: [StreamKey: Stream] = [:]
        var gain: Float = 1
        var muted = false
    }

    public let frameSamples: Int
    private let makeDecoder: DecoderFactory
    private let makeBuffer: @Sendable () -> JitterBuffer
    /// Streams without packets for this many frames are removed (2 s).
    private let idleLimitFrames: Int
    private let state = Locked(State())

    public init(
        frameSamples: Int = 960,
        idleLimitFrames: Int = 100,
        makeBuffer: @escaping @Sendable () -> JitterBuffer = { JitterBuffer() },
        makeDecoder: @escaping DecoderFactory
    ) {
        self.frameSamples = frameSamples
        self.idleLimitFrames = idleLimitFrames
        self.makeBuffer = makeBuffer
        self.makeDecoder = makeDecoder
    }

    /// Linear output gain (volume setting), 0...1.
    public var gain: Float {
        get { state.withLock { $0.gain } }
        set { state.withLock { $0.gain = max(0, min(1, newValue)) } }
    }

    /// Mutes the output while keeping the streams running (own transmission).
    public var muted: Bool {
        get { state.withLock { $0.muted } }
        set { state.withLock { $0.muted = newValue } }
    }

    public var activeStreamCount: Int {
        state.withLock { $0.streams.count }
    }

    public var activeStreams: Set<StreamKey> {
        state.withLock { Set($0.streams.keys) }
    }

    /// A transmission started (`rx_start`): reset the stream's buffer.
    public func startStream(_ key: StreamKey) {
        state.withLock { s in
            if let stream = s.streams[key] {
                stream.buffer.reset()
                stream.idleFrames = 0
            }
        }
    }

    /// A transmission ended (`rx_stop`): play the rest, then remove the stream.
    public func endStream(_ key: StreamKey) {
        state.withLock { s in
            s.streams[key]?.buffer.markEnded()
        }
    }

    /// Adds a decrypted packet.
    public func push(_ audio: ReceivedAudio) {
        state.withLock { s in
            let stream: Stream
            if let existing = s.streams[audio.stream] {
                stream = existing
            } else {
                guard let decoder = makeDecoder() else { return }
                stream = Stream(buffer: makeBuffer(), decoder: decoder)
                s.streams[audio.stream] = stream
            }
            stream.buffer.insert(seq: audio.seq, packet: audio.opus)
            stream.idleFrames = 0
        }
    }

    /// Removes every stream (radio off, reconnect).
    public func removeAll() {
        state.withLock { $0.streams.removeAll() }
    }

    /// Produces the next 20 ms of mixed audio, or `nil` when no stream
    /// contributed (the caller plays silence).
    public func renderFrame() -> [Float]? {
        state.withLock { s in
            var mix = [Float](repeating: 0, count: frameSamples)
            var contributed = false
            var finished: [StreamKey] = []
            for (key, stream) in s.streams {
                let pcm: [Float]?
                switch stream.buffer.pop() {
                case .packet(let packet):
                    pcm = stream.decoder.decode(packet)
                    stream.idleFrames = 0
                case .lost(let next):
                    pcm = stream.decoder.conceal(next: next)
                    stream.idleFrames = 0
                case .none:
                    pcm = nil
                    stream.idleFrames += 1
                }
                if let pcm {
                    contributed = true
                    let n = min(pcm.count, frameSamples)
                    for i in 0..<n { mix[i] += pcm[i] }
                }
                if stream.buffer.isDrained || stream.idleFrames > idleLimitFrames {
                    finished.append(key)
                }
            }
            for key in finished { s.streams.removeValue(forKey: key) }
            guard contributed, !s.muted else { return nil }
            let gain = s.gain
            for i in 0..<frameSamples {
                // Hard limit after summing several speakers.
                mix[i] = max(-1, min(1, mix[i] * gain))
            }
            return mix
        }
    }
}

/// Pulls 20 ms frames from the mixer and serves arbitrary render block sizes
/// (the audio render callback asks for e.g. 512 or 1024 frames).
/// Must only be used from one thread (the render thread).
public final class PlayoutRenderer: @unchecked Sendable {
    private let mixer: StreamMixer
    private var pending: [Float] = []
    private var pendingIndex = 0

    public init(mixer: StreamMixer) {
        self.mixer = mixer
        pending.reserveCapacity(mixer.frameSamples)
    }

    /// Fills `count` samples at `out`.
    public func render(into out: UnsafeMutablePointer<Float>, count: Int) {
        var written = 0
        while written < count {
            if pendingIndex >= pending.count {
                pending = mixer.renderFrame() ?? [Float](repeating: 0, count: mixer.frameSamples)
                pendingIndex = 0
            }
            let n = min(count - written, pending.count - pendingIndex)
            for i in 0..<n {
                out[written + i] = pending[pendingIndex + i]
            }
            written += n
            pendingIndex += n
        }
    }

    /// Fills an array of `count` samples (tests, convenience).
    public func render(count: Int) -> [Float] {
        var result = [Float](repeating: 0, count: count)
        result.withUnsafeMutableBufferPointer { render(into: $0.baseAddress!, count: count) }
        return result
    }
}

/// Splits captured PCM of arbitrary block sizes into frames of a fixed size
/// (960 samples = 20 ms at 48 kHz) for the encoder.
public struct PCMFramer: Sendable {
    public let frameSamples: Int
    private var buffer: [Float] = []

    public init(frameSamples: Int = 960) {
        self.frameSamples = frameSamples
        buffer.reserveCapacity(frameSamples * 2)
    }

    /// Number of samples waiting for a complete frame.
    public var pendingCount: Int { buffer.count }

    /// Appends samples and returns every completed frame.
    public mutating func append<S: Sequence>(_ samples: S) -> [[Float]] where S.Element == Float {
        buffer.append(contentsOf: samples)
        var frames: [[Float]] = []
        while buffer.count >= frameSamples {
            frames.append(Array(buffer[0..<frameSamples]))
            buffer.removeFirst(frameSamples)
        }
        return frames
    }

    /// Drops buffered samples (start of a new transmission).
    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
    }
}
