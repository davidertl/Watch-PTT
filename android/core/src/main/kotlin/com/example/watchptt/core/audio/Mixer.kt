package com.example.watchptt.core.audio

/** Sums 16 bit PCM frames with a gain and hard limiting. */
object Mixer {
    /**
     * Mixes [frames] (all of length [length]) into a new frame. Returns silence for an empty list.
     * @param gain linear gain applied to the sum (1.0 = unchanged)
     */
    fun mix(frames: List<ShortArray>, length: Int, gain: Float = 1f): ShortArray {
        val out = ShortArray(length)
        if (frames.isEmpty()) return out
        for (i in 0 until length) {
            var sum = 0
            for (f in frames) {
                if (i < f.size) sum += f[i]
            }
            out[i] = clamp(sum * gain)
        }
        return out
    }

    fun clamp(v: Float): Short = when {
        v > Short.MAX_VALUE -> Short.MAX_VALUE
        v < Short.MIN_VALUE -> Short.MIN_VALUE
        else -> v.toInt().toShort()
    }
}

/** Decodes one 20 ms Opus packet to PCM. Implemented by the native Opus wrapper on Android. */
interface PcmDecoder : AutoCloseable {
    /**
     * @param packet the Opus packet, or null for packet loss concealment
     * @param fec decode the in-band FEC data of [packet] (which is the packet *after* the lost one)
     * @return exactly one frame of PCM samples
     */
    fun decode(packet: ByteArray?, fec: Boolean): ShortArray
}

/**
 * Receive side mixer: one [JitterBuffer] and one [PcmDecoder] per stream (PROTOCOL.md 9.4); all
 * active streams are mixed (several speakers at once are allowed). Thread-safe: [push] is called
 * by the network thread, [pull] by the playback thread every 20 ms.
 *
 * @param clock monotonic clock in milliseconds (stream timeout and jitter buffer timing)
 */
class RxMixer(
    private val decoderFactory: () -> PcmDecoder,
    private val frameSamples: Int = 960,
    private val clock: () -> Long = { System.nanoTime() / 1_000_000 },
    private val streamTimeoutMs: Long = 3_000,
    private val jitterFactory: () -> JitterBuffer = { JitterBuffer(clockMs = clock) },
) {
    private class Stream(val jitter: JitterBuffer, val decoder: PcmDecoder) {
        var lastPacketAt = 0L
    }

    private val streams = HashMap<StreamKey, Stream>()
    private val tones = ArrayDeque<ShortArray>()
    private var tonePos = 0

    @Synchronized
    fun push(key: StreamKey, seq: Long, opus: ByteArray) {
        val stream = streams.getOrPut(key) { Stream(jitterFactory(), decoderFactory()) }
        stream.lastPacketAt = clock()
        stream.jitter.push(seq, opus)
    }

    /** Marks all streams of a sender as ended (on `rx_stop`). */
    @Synchronized
    fun markEnded(kind: FrameKind, channel: Int, sender: Int) {
        streams[StreamKey(kind, channel, sender)]?.jitter?.markEnded()
    }

    /** Queues a locally generated tone (beep) that is mixed into the output. */
    @Synchronized
    fun playTone(pcm: ShortArray) {
        if (pcm.isNotEmpty()) tones.addLast(pcm)
    }

    /** True if streams or tones are pending. */
    @Synchronized
    fun hasActivity(): Boolean = tones.isNotEmpty() || streams.values.any { it.jitter.isActive }

    @Synchronized
    fun activeStreams(): Set<StreamKey> = streams.filterValues { it.jitter.isActive }.keys

    /**
     * Produces the next 20 ms output frame, or null if nothing is playing.
     * @param gain linear output gain for received speech
     */
    @Synchronized
    fun pull(gain: Float = 1f): ShortArray? {
        val frames = ArrayList<ShortArray>(streams.size)
        val now = clock()
        val iterator = streams.entries.iterator()
        while (iterator.hasNext()) {
            val (_, stream) = iterator.next()
            val pcm = when (val p = stream.jitter.pull()) {
                is JitterBuffer.Pull.Packet -> safeDecode(stream.decoder, p.data, false)
                is JitterBuffer.Pull.Fec -> safeDecode(stream.decoder, p.nextData, true)
                JitterBuffer.Pull.Conceal -> safeDecode(stream.decoder, null, false)
                JitterBuffer.Pull.None -> null
            }
            if (pcm != null) frames.add(pcm)
            if (!stream.jitter.isActive && now - stream.lastPacketAt > streamTimeoutMs) {
                stream.decoder.close()
                iterator.remove()
            }
        }
        val tone = nextToneFrame()
        if (frames.isEmpty() && tone == null) return null
        val speech = Mixer.mix(frames, frameSamples, gain)
        if (tone == null) return speech
        return Mixer.mix(listOf(speech, tone), frameSamples, 1f)
    }

    @Synchronized
    fun clear() {
        streams.values.forEach { it.decoder.close() }
        streams.clear()
        tones.clear()
        tonePos = 0
    }

    private fun safeDecode(decoder: PcmDecoder, packet: ByteArray?, fec: Boolean): ShortArray? = try {
        decoder.decode(packet, fec)
    } catch (e: RuntimeException) {
        null
    }

    private fun nextToneFrame(): ShortArray? {
        val current = tones.firstOrNull() ?: return null
        val out = ShortArray(frameSamples)
        var written = 0
        var tone: ShortArray? = current
        while (tone != null && written < frameSamples) {
            val n = minOf(frameSamples - written, tone.size - tonePos)
            tone.copyInto(out, written, tonePos, tonePos + n)
            written += n
            tonePos += n
            if (tonePos >= tone.size) {
                tones.removeFirst()
                tonePos = 0
                tone = tones.firstOrNull()
            }
        }
        return out
    }
}
