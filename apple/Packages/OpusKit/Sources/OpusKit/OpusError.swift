import COpus

/// A libopus error code (negative `OPUS_*` constant) with its description.
public struct OpusError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The raw libopus error code, e.g. `OPUS_BAD_ARG` (-1).
    public let code: Int32

    public init(code: Int32) {
        self.code = code
    }

    public var description: String {
        guard let cString = opus_strerror(code) else { return "opus error \(code)" }
        return "opus error \(code): \(String(cString: cString))"
    }

    public static let badArgument = OpusError(code: OPUS_BAD_ARG)
    public static let bufferTooSmall = OpusError(code: OPUS_BUFFER_TOO_SMALL)
    public static let internalError = OpusError(code: OPUS_INTERNAL_ERROR)
    public static let invalidPacket = OpusError(code: OPUS_INVALID_PACKET)
    public static let unimplemented = OpusError(code: OPUS_UNIMPLEMENTED)
    public static let invalidState = OpusError(code: OPUS_INVALID_STATE)
    public static let allocationFailed = OpusError(code: OPUS_ALLOC_FAIL)

    /// Throws if `result` is a libopus error code (negative), returns it otherwise.
    @discardableResult
    static func check(_ result: Int32) throws -> Int32 {
        if result < 0 { throw OpusError(code: result) }
        return result
    }
}

/// Information about the bundled libopus build.
public enum Opus {
    /// The libopus version string, e.g. "libopus 1.6.1".
    public static var versionString: String {
        String(cString: opus_get_version_string())
    }

    /// Sample rate used by Watch-PTT (PROTOCOL 9.4).
    public static let sampleRate: Int32 = 48_000

    /// Samples per channel of one 20 ms frame at 48 kHz.
    public static let frameSamples20ms: Int = 960

    /// Largest Opus packet libopus can produce for one frame (RFC 6716: 1275 bytes).
    public static let maxPacketBytes: Int = 1275

    /// Largest frame duration libopus can decode: 120 ms at 48 kHz.
    public static let maxFrameSamples: Int = 5760
}
