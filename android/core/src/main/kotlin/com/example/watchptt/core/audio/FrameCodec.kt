package com.example.watchptt.core.audio

import com.example.watchptt.core.protocol.TargetKind

/** Frame `kind` byte (PROTOCOL.md 9.4). */
enum class FrameKind(val code: Int) {
    GROUP(1),
    PRIVATE(2);

    fun toTargetKind(): TargetKind = when (this) {
        GROUP -> TargetKind.GROUP
        PRIVATE -> TargetKind.PRIVATE
    }

    companion object {
        fun fromCode(code: Int): FrameKind? = entries.firstOrNull { it.code == code }

        fun of(kind: TargetKind): FrameKind = when (kind) {
            TargetKind.GROUP -> GROUP
            TargetKind.PRIVATE -> PRIVATE
        }
    }
}

/**
 * The 12 byte audio frame header (PROTOCOL.md 9.4).
 *
 * @property channel group number, or the private call number (target number client->server,
 *   sender number server->client)
 * @property sender sender call number (0 in client->server frames, set by the server)
 * @property seq unsigned 32 bit sequence number, stored as Long in 0..0xFFFFFFFF
 */
data class FrameHeader(
    val kind: FrameKind,
    val channel: Int,
    val sender: Int,
    val keyId: Int,
    val seq: Long,
    val flags: Int = 0,
    val version: Int = FrameCodec.VERSION,
) {
    init {
        require(version in 0..0xFF) { "version out of range" }
        require(channel in 0..0xFFFF) { "channel out of range" }
        require(sender in 0..0xFFFF) { "sender out of range" }
        require(keyId in 0..0xFF) { "keyId out of range" }
        require(flags in 0..0xFF) { "flags out of range" }
        require(seq in 0..0xFFFF_FFFFL) { "seq out of range" }
    }
}

/** A parsed audio frame: header plus `nonce(12) || ciphertext || tag(16)`. */
class AudioFrame(val header: FrameHeader, val payload: ByteArray)

/** Binary layout of audio frames (PROTOCOL.md 9.4). */
object FrameCodec {
    const val VERSION: Int = 1
    const val HEADER_SIZE: Int = 12
    const val AAD_SIZE: Int = 7
    const val NONCE_SIZE: Int = 12
    const val TAG_SIZE: Int = 16

    /** Minimum frame length: header + nonce + at least one ciphertext byte + tag. */
    const val MIN_FRAME_SIZE: Int = HEADER_SIZE + NONCE_SIZE + 1 + TAG_SIZE

    /** Maximum frame length accepted by the server. */
    const val MAX_FRAME_SIZE: Int = 1500

    fun encodeHeader(header: FrameHeader): ByteArray {
        val out = ByteArray(HEADER_SIZE)
        writeHeader(header, out)
        return out
    }

    private fun writeHeader(h: FrameHeader, out: ByteArray) {
        out[0] = h.version.toByte()
        out[1] = h.kind.code.toByte()
        out[2] = (h.channel ushr 8).toByte()
        out[3] = h.channel.toByte()
        out[4] = (h.sender ushr 8).toByte()
        out[5] = h.sender.toByte()
        out[6] = h.keyId.toByte()
        out[7] = h.flags.toByte()
        out[8] = (h.seq ushr 24).toByte()
        out[9] = (h.seq ushr 16).toByte()
        out[10] = (h.seq ushr 8).toByte()
        out[11] = h.seq.toByte()
    }

    /** Additional authenticated data: `version || kind || keyId || seq(4, BE)` (never changed by the server). */
    fun aad(header: FrameHeader): ByteArray = byteArrayOf(
        header.version.toByte(),
        header.kind.code.toByte(),
        header.keyId.toByte(),
        (header.seq ushr 24).toByte(),
        (header.seq ushr 16).toByte(),
        (header.seq ushr 8).toByte(),
        header.seq.toByte(),
    )

    /** Builds a complete frame from a header and the encrypted payload. */
    fun encode(header: FrameHeader, payload: ByteArray): ByteArray {
        val out = ByteArray(HEADER_SIZE + payload.size)
        writeHeader(header, out)
        payload.copyInto(out, HEADER_SIZE)
        return out
    }

    /** Parses a header; returns null if the buffer is too short or contains invalid values. */
    fun decodeHeader(bytes: ByteArray): FrameHeader? {
        if (bytes.size < HEADER_SIZE) return null
        val version = bytes[0].toInt() and 0xFF
        val kind = FrameKind.fromCode(bytes[1].toInt() and 0xFF) ?: return null
        val channel = ((bytes[2].toInt() and 0xFF) shl 8) or (bytes[3].toInt() and 0xFF)
        val sender = ((bytes[4].toInt() and 0xFF) shl 8) or (bytes[5].toInt() and 0xFF)
        val keyId = bytes[6].toInt() and 0xFF
        val flags = bytes[7].toInt() and 0xFF
        val seq = ((bytes[8].toLong() and 0xFF) shl 24) or
            ((bytes[9].toLong() and 0xFF) shl 16) or
            ((bytes[10].toLong() and 0xFF) shl 8) or
            (bytes[11].toLong() and 0xFF)
        return FrameHeader(kind, channel, sender, keyId, seq, flags, version)
    }

    /**
     * Parses and validates a received frame (length bounds and `version == 1`, PROTOCOL.md 9.4).
     * Returns null for frames that must be discarded.
     */
    fun decode(bytes: ByteArray): AudioFrame? {
        if (bytes.size < MIN_FRAME_SIZE || bytes.size > MAX_FRAME_SIZE) return null
        val header = decodeHeader(bytes) ?: return null
        if (header.version != VERSION) return null
        return AudioFrame(header, bytes.copyOfRange(HEADER_SIZE, bytes.size))
    }
}
