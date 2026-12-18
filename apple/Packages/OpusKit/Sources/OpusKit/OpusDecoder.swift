import COpus

/// An Opus decoder (wrapper around `OpusDecoder*`) with packet loss concealment.
///
/// Not thread-safe: confine an instance to one thread or serial queue.
/// Watch-PTT uses one decoder per received stream (PROTOCOL 9.4).
public final class OpusDecoder {
    private let handle: OpaquePointer
    public let sampleRate: Int32
    public let channels: Int32
    private var int16Buffer: [Int16]
    private var floatBuffer: [Float]

    public init(sampleRate: Int32 = Opus.sampleRate, channels: Int32 = 1) throws {
        var error: Int32 = OPUS_OK
        guard let decoder = opus_decoder_create(sampleRate, channels, &error), error == OPUS_OK else {
            throw OpusError(code: error == OPUS_OK ? OPUS_ALLOC_FAIL : error)
        }
        self.handle = decoder
        self.sampleRate = sampleRate
        self.channels = channels
        let capacity = Opus.maxFrameSamples * Int(channels)
        self.int16Buffer = [Int16](repeating: 0, count: capacity)
        self.floatBuffer = [Float](repeating: 0, count: capacity)
    }

    deinit {
        opus_decoder_destroy(handle)
    }

    /// Resets the decoder state (e.g. when a new transmission starts).
    public func reset() throws {
        try OpusError.check(copus_decoder_reset(handle))
    }

    /// Samples per channel of an Opus packet, without decoding it.
    public func samples(in packet: [UInt8]) throws -> Int {
        guard !packet.isEmpty else { throw OpusError.badArgument }
        let count = try packet.withUnsafeBufferPointer { p -> Int32 in
            try OpusError.check(opus_decoder_get_nb_samples(handle, p.baseAddress!, Int32(p.count)))
        }
        return Int(count)
    }

    // MARK: - Int16

    /// Decodes one packet to interleaved 16-bit PCM.
    /// - Parameter fec: decode the in-band FEC data of `packet` (the redundant
    ///   copy of the *previous* frame) instead of the packet itself. `frameSize`
    ///   must then be the duration of the missing frame.
    public func decode(_ packet: [UInt8], fec: Bool = false, frameSize: Int = Opus.frameSamples20ms) throws -> [Int16] {
        guard !packet.isEmpty else { throw OpusError.badArgument }
        let maxSamples = fec ? frameSize : Opus.maxFrameSamples
        return try packet.withUnsafeBufferPointer { p in
            try decodeInt16(data: p.baseAddress, length: Int32(p.count), frameSize: maxSamples, fec: fec)
        }
    }

    /// Packet loss concealment: synthesizes `frameSize` samples per channel for
    /// one missing packet (libopus is called with a NULL packet).
    public func decodeLoss(frameSize: Int = Opus.frameSamples20ms) throws -> [Int16] {
        try decodeInt16(data: nil, length: 0, frameSize: frameSize, fec: false)
    }

    private func decodeInt16(data: UnsafePointer<UInt8>?, length: Int32, frameSize: Int, fec: Bool) throws -> [Int16] {
        guard frameSize > 0, frameSize <= Opus.maxFrameSamples else { throw OpusError.badArgument }
        let decoded = try int16Buffer.withUnsafeMutableBufferPointer { out -> Int32 in
            try OpusError.check(opus_decode(handle, data, length, out.baseAddress!, Int32(frameSize), fec ? 1 : 0))
        }
        return Array(int16Buffer[0..<(Int(decoded) * Int(channels))])
    }

    // MARK: - Float32

    /// Decodes one packet to interleaved Float32 PCM (nominal range -1...1).
    public func decodeFloat(_ packet: [UInt8], fec: Bool = false, frameSize: Int = Opus.frameSamples20ms) throws -> [Float] {
        guard !packet.isEmpty else { throw OpusError.badArgument }
        let maxSamples = fec ? frameSize : Opus.maxFrameSamples
        return try packet.withUnsafeBufferPointer { p in
            try decodeFloat(data: p.baseAddress, length: Int32(p.count), frameSize: maxSamples, fec: fec)
        }
    }

    /// Packet loss concealment producing Float32 PCM.
    public func decodeLossFloat(frameSize: Int = Opus.frameSamples20ms) throws -> [Float] {
        try decodeFloat(data: nil, length: 0, frameSize: frameSize, fec: false)
    }

    private func decodeFloat(data: UnsafePointer<UInt8>?, length: Int32, frameSize: Int, fec: Bool) throws -> [Float] {
        guard frameSize > 0, frameSize <= Opus.maxFrameSamples else { throw OpusError.badArgument }
        let decoded = try floatBuffer.withUnsafeMutableBufferPointer { out -> Int32 in
            try OpusError.check(opus_decode_float(handle, data, length, out.baseAddress!, Int32(frameSize), fec ? 1 : 0))
        }
        return Array(floatBuffer[0..<(Int(decoded) * Int(channels))])
    }
}
