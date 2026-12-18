package com.example.watchptt.core.audio

import java.util.TreeMap

/** Identifies one received audio stream: (`kind`, `channel`, `sender`) as in PROTOCOL.md 9.4. */
data class StreamKey(val kind: FrameKind, val channel: Int, val sender: Int)

/**
 * Per-stream jitter buffer working in 20 ms frame units (PROTOCOL.md 9.4: target 60 ms, max 200 ms).
 *
 * The playout side calls [pull] once per 20 ms tick. Packets are ordered by their unsigned 32 bit
 * sequence number (wrap-around aware). Missing packets are reported as [Pull.Fec] when the next
 * packet is available (Opus in-band FEC) or [Pull.Conceal] (decoder packet loss concealment).
 *
 * Buffering is measured in real time, not in [pull] calls: playout starts once [targetFrames]
 * frames are buffered or [targetFrames] x [frameMs] have passed since the first packet arrived.
 * The first pulls after an output device starts are not paced (a fresh `AudioTrack` accepts
 * writes immediately until its buffer is full), so counting ticks would start playout with a
 * single packet and then drop the following ones as late.
 * Not thread-safe; callers synchronize.
 *
 * @param clockMs monotonic clock in milliseconds
 */
class JitterBuffer(
    private val targetFrames: Int = 3,
    private val maxFrames: Int = 10,
    private val maxConcealFrames: Int = 3,
    private val restartThreshold: Int = 50,
    private val frameMs: Long = 20,
    private val clockMs: () -> Long = { System.nanoTime() / 1_000_000 },
) {
    init {
        require(targetFrames in 1..maxFrames)
        require(frameMs > 0)
    }

    sealed interface Pull {
        /** Decode this packet normally. */
        class Packet(val data: ByteArray) : Pull

        /** The expected packet is missing; decode the FEC data embedded in the following packet. */
        class Fec(val nextData: ByteArray) : Pull

        /** The expected packet is missing; run packet loss concealment. */
        data object Conceal : Pull

        /** Nothing to play (idle or still buffering). */
        data object None : Pull
    }

    private enum class Phase { IDLE, BUFFERING, PLAYING }

    private var phase = Phase.IDLE

    /** Next sequence number to play, unwrapped to 64 bit. */
    private var next = 0L
    private val packets = TreeMap<Long, ByteArray>()

    /** Arrival time of the packet that started the current buffering phase. */
    private var bufferingSince = 0L
    private var missing = 0
    private var ended = false

    /** True while the stream buffers or plays. */
    val isActive: Boolean get() = phase != Phase.IDLE

    /** Number of buffered packets (for tests/diagnostics). */
    val size: Int get() = packets.size

    fun push(seq: Long, data: ByteArray) {
        val s = seq and MASK
        if (phase == Phase.IDLE) {
            startAt(s)
        } else {
            val diff = wrapDiff(s, next and MASK)
            if (diff < 0 && phase == Phase.BUFFERING && diff >= -maxFrames) {
                next += diff // reordered packet before playout started: begin earlier
            } else if (diff < 0) {
                if (diff < -restartThreshold) startAt(s) else return // late duplicate / too late
            } else if (diff > restartThreshold + maxFrames) {
                startAt(s) // large jump: sender restarted or long gap
            }
        }
        ended = false
        val unwrapped = next + wrapDiff(s, next and MASK)
        packets[unwrapped] = data
        trimOverflow()
    }

    fun pull(): Pull {
        when (phase) {
            Phase.IDLE -> return Pull.None
            Phase.BUFFERING -> {
                val buffered = if (packets.isEmpty()) 0 else (packets.lastKey() - next + 1).toInt()
                val waitedMs = clockMs() - bufferingSince
                if (buffered >= targetFrames || waitedMs >= targetFrames * frameMs || ended) {
                    phase = Phase.PLAYING
                } else {
                    return Pull.None
                }
            }
            Phase.PLAYING -> Unit
        }
        trimOverflow()
        val packet = packets.remove(next)
        if (packet != null) {
            next++
            missing = 0
            return Pull.Packet(packet)
        }
        if (packets.isEmpty()) {
            missing++
            if (ended || missing > maxConcealFrames) {
                reset()
                return Pull.None
            }
            next++
            return Pull.Conceal
        }
        // Gap with later packets available.
        val following = packets[next + 1]
        next++
        return if (following != null) Pull.Fec(following) else Pull.Conceal
    }

    /** The sender stopped (`rx_stop`): play out what is buffered, then go idle without concealment. */
    fun markEnded() {
        ended = true
        if (phase != Phase.IDLE && packets.isEmpty() && phase == Phase.BUFFERING) reset()
    }

    fun reset() {
        phase = Phase.IDLE
        packets.clear()
        missing = 0
        ended = false
    }

    private fun startAt(seq: Long) {
        packets.clear()
        next = seq
        phase = Phase.BUFFERING
        bufferingSince = clockMs()
        missing = 0
    }

    /** Drops the oldest audio if more than [maxFrames] are buffered. */
    private fun trimOverflow() {
        if (packets.isEmpty()) return
        val last = packets.lastKey()
        val minNext = last - maxFrames + 1
        if (next < minNext) {
            next = minNext
            while (packets.isNotEmpty() && packets.firstKey() < next) packets.pollFirstEntry()
        }
    }

    companion object {
        private const val MASK = 0xFFFF_FFFFL

        /** Signed distance a - b on the 32 bit sequence circle. */
        fun wrapDiff(a: Long, b: Long): Int = ((a - b) and MASK).toInt()
    }
}
