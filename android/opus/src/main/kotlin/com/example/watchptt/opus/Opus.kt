package com.example.watchptt.opus

import com.example.watchptt.core.audio.PcmDecoder

/** libopus version string, e.g. "libopus 1.6.1". */
val opusVersion: String get() = OpusNative.version()

/**
 * Opus encoder in VOIP mode with in-band FEC (PROTOCOL.md 9.4: 48 kHz, mono, 20 ms frames,
 * bitrate from the server's audio profile). Not thread-safe; use from one thread.
 */
class OpusEncoder(
    val sampleRate: Int = 48_000,
    val channels: Int = 1,
    bitrate: Int = 32_000,
    complexity: Int = 5,
    packetLossPercent: Int = 10,
    val frameSamples: Int = sampleRate / 50,
) : AutoCloseable {
    private var handle: Long = OpusNative.encoderCreate(sampleRate, channels, bitrate, complexity, packetLossPercent)
    private val buffer = ByteArray(MAX_PACKET)

    fun setBitrate(bitrate: Int) {
        check(handle != 0L) { "encoder closed" }
        OpusNative.encoderSetBitrate(handle, bitrate)
    }

    /** Encodes exactly one frame ([frameSamples] per channel). Returns the Opus packet. */
    fun encode(pcm: ShortArray): ByteArray {
        check(handle != 0L) { "encoder closed" }
        val n = OpusNative.encode(handle, pcm, frameSamples, channels, buffer)
        check(n > 0) { "opus_encode failed: $n" }
        return buffer.copyOf(n)
    }

    override fun close() {
        if (handle != 0L) {
            OpusNative.encoderDestroy(handle)
            handle = 0L
        }
    }

    companion object {
        private const val MAX_PACKET = 1275
    }
}

/**
 * Opus decoder for one received stream. Supports packet loss concealment (`packet == null`) and
 * in-band FEC recovery (`fec == true` with the packet following the lost one).
 */
class OpusDecoder(
    val sampleRate: Int = 48_000,
    val channels: Int = 1,
    val frameSamples: Int = sampleRate / 50,
) : PcmDecoder {
    private var handle: Long = OpusNative.decoderCreate(sampleRate, channels)

    @Synchronized
    override fun decode(packet: ByteArray?, fec: Boolean): ShortArray {
        check(handle != 0L) { "decoder closed" }
        val out = ShortArray(frameSamples * channels)
        val n = OpusNative.decode(handle, packet, packet?.size ?: 0, out, frameSamples, channels, fec && packet != null)
        if (n < 0) {
            // Corrupt packet: fall back to concealment so the stream keeps its timing.
            val plc = OpusNative.decode(handle, null, 0, out, frameSamples, channels, false)
            if (plc < 0) out.fill(0)
        }
        return out
    }

    @Synchronized
    override fun close() {
        if (handle != 0L) {
            OpusNative.decoderDestroy(handle)
            handle = 0L
        }
    }
}
