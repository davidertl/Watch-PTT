import COpus

/// The libopus coding mode.
public enum OpusApplication: Sendable {
    /// Best for most VoIP / speech applications (Watch-PTT default).
    case voip
    /// Best for broadcast / high-fidelity music.
    case audio
    /// Lowest achievable latency, voice-optimized modes are not used.
    case restrictedLowDelay

    var rawValue: Int32 {
        switch self {
        case .voip: return OPUS_APPLICATION_VOIP
        case .audio: return OPUS_APPLICATION_AUDIO
        case .restrictedLowDelay: return OPUS_APPLICATION_RESTRICTED_LOWDELAY
        }
    }
}

/// An Opus encoder (wrapper around `OpusEncoder*`).
///
/// Not thread-safe: confine an instance to one thread or serial queue.
/// Each call to `encode` consumes exactly one frame (e.g. 960 samples per
/// channel for 20 ms at 48 kHz) and returns one Opus packet.
public final class OpusEncoder {
    private let handle: OpaquePointer
    public let sampleRate: Int32
    public let channels: Int32
    private var packetBuffer: [UInt8]

    /// Creates an encoder. Watch-PTT uses the defaults: 48 kHz, mono, VOIP.
    public init(sampleRate: Int32 = Opus.sampleRate, channels: Int32 = 1, application: OpusApplication = .voip) throws {
        var error: Int32 = OPUS_OK
        guard let encoder = opus_encoder_create(sampleRate, channels, application.rawValue, &error), error == OPUS_OK else {
            throw OpusError(code: error == OPUS_OK ? OPUS_ALLOC_FAIL : error)
        }
        self.handle = encoder
        self.sampleRate = sampleRate
        self.channels = channels
        self.packetBuffer = [UInt8](repeating: 0, count: 1500)
    }

    deinit {
        opus_encoder_destroy(handle)
    }

    // MARK: - Configuration

    /// Target bit rate in bits per second (Watch-PTT default: 32 000).
    public func setBitrate(_ bitsPerSecond: Int32) throws {
        try OpusError.check(copus_encoder_set_bitrate(handle, bitsPerSecond))
    }

    /// The currently configured bit rate in bits per second.
    public func bitrate() throws -> Int32 {
        var value: Int32 = 0
        try OpusError.check(copus_encoder_get_bitrate(handle, &value))
        return value
    }

    /// Enables in-band forward error correction (LBRR) in SILK mode.
    public func setInbandFEC(_ enabled: Bool) throws {
        try OpusError.check(copus_encoder_set_inband_fec(handle, enabled ? 1 : 0))
    }

    /// Expected packet loss in percent (0-100); influences FEC redundancy.
    public func setPacketLossPercentage(_ percent: Int32) throws {
        try OpusError.check(copus_encoder_set_packet_loss_perc(handle, percent))
    }

    /// Computational complexity 0 (fastest) ... 10 (best quality).
    public func setComplexity(_ complexity: Int32) throws {
        try OpusError.check(copus_encoder_set_complexity(handle, complexity))
    }

    /// Hints libopus that the signal is speech.
    public func setSignalVoice() throws {
        try OpusError.check(copus_encoder_set_signal_voice(handle))
    }

    /// Discontinuous transmission. Watch-PTT keeps DTX off so that every
    /// 20 ms frame is sent and sequence numbers stay contiguous.
    public func setDTX(_ enabled: Bool) throws {
        try OpusError.check(copus_encoder_set_dtx(handle, enabled ? 1 : 0))
    }

    /// Resets the codec state (call between independent transmissions).
    public func reset() throws {
        try OpusError.check(copus_encoder_reset(handle))
    }

    // MARK: - Encoding

    /// Encodes one frame of interleaved 16-bit PCM.
    public func encode(_ pcm: UnsafeBufferPointer<Int16>) throws -> [UInt8] {
        guard let base = pcm.baseAddress, pcm.count > 0, pcm.count % Int(channels) == 0 else {
            throw OpusError.badArgument
        }
        let frameSize = Int32(pcm.count / Int(channels))
        let capacity = Int32(packetBuffer.count)
        let length = try packetBuffer.withUnsafeMutableBufferPointer { out -> Int32 in
            try OpusError.check(opus_encode(handle, base, frameSize, out.baseAddress!, capacity))
        }
        return Array(packetBuffer[0..<Int(length)])
    }

    /// Encodes one frame of interleaved 16-bit PCM.
    public func encode(_ pcm: [Int16]) throws -> [UInt8] {
        try pcm.withUnsafeBufferPointer { try encode($0) }
    }

    /// Encodes one frame of interleaved Float32 PCM (nominal range -1...1).
    public func encode(_ pcm: UnsafeBufferPointer<Float>) throws -> [UInt8] {
        guard let base = pcm.baseAddress, pcm.count > 0, pcm.count % Int(channels) == 0 else {
            throw OpusError.badArgument
        }
        let frameSize = Int32(pcm.count / Int(channels))
        let capacity = Int32(packetBuffer.count)
        let length = try packetBuffer.withUnsafeMutableBufferPointer { out -> Int32 in
            try OpusError.check(opus_encode_float(handle, base, frameSize, out.baseAddress!, capacity))
        }
        return Array(packetBuffer[0..<Int(length)])
    }

    /// Encodes one frame of interleaved Float32 PCM (nominal range -1...1).
    public func encode(_ pcm: [Float]) throws -> [UInt8] {
        try pcm.withUnsafeBufferPointer { try encode($0) }
    }
}

extension OpusEncoder {
    /// Creates an encoder configured with the Watch-PTT audio profile
    /// (PROTOCOL 9.4): Opus VOIP, 48 kHz, mono, speech signal, no DTX,
    /// in-band FEC enabled with an assumed packet loss of 10 %.
    public static func watchPTT(bitrate: Int32 = 32_000, complexity: Int32 = 5) throws -> OpusEncoder {
        let encoder = try OpusEncoder(sampleRate: Opus.sampleRate, channels: 1, application: .voip)
        try encoder.setBitrate(bitrate)
        try encoder.setSignalVoice()
        try encoder.setComplexity(complexity)
        try encoder.setInbandFEC(true)
        try encoder.setPacketLossPercentage(10)
        try encoder.setDTX(false)
        return encoder
    }
}
