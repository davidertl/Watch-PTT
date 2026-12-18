package com.example.watchptt.core

import com.example.watchptt.core.audio.FrameKind
import com.example.watchptt.core.audio.JitterBuffer
import com.example.watchptt.core.audio.Mixer
import com.example.watchptt.core.audio.PcmDecoder
import com.example.watchptt.core.audio.RxMixer
import com.example.watchptt.core.audio.StreamKey
import com.example.watchptt.core.audio.Tones
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class JitterBufferTest {

    private fun p(n: Int) = byteArrayOf(n.toByte())

    private fun JitterBuffer.Pull.describe(): String = when (this) {
        is JitterBuffer.Pull.Packet -> "P${data[0]}"
        is JitterBuffer.Pull.Fec -> "F${nextData[0]}"
        JitterBuffer.Pull.Conceal -> "C"
        JitterBuffer.Pull.None -> "-"
    }

    @Test
    fun buffersToTargetThenPlaysInOrder() {
        val jb = JitterBuffer(targetFrames = 3)
        jb.push(0, p(0))
        assertEquals("-", jb.pull().describe())
        jb.push(1, p(1))
        assertEquals("-", jb.pull().describe())
        jb.push(2, p(2))
        assertEquals("P0", jb.pull().describe())
        assertEquals("P1", jb.pull().describe())
        assertEquals("P2", jb.pull().describe())
    }

    @Test
    fun reordersPackets() {
        val jb = JitterBuffer(targetFrames = 3)
        jb.push(1, p(1)); jb.push(0, p(0)); jb.push(3, p(3)); jb.push(2, p(2))
        assertEquals(listOf("P0", "P1", "P2", "P3"), List(4) { jb.pull().describe() })
    }

    @Test
    fun lossUsesFecWhenNextPacketPresentOtherwiseConceals() {
        val jb = JitterBuffer(targetFrames = 1, maxFrames = 10)
        jb.push(0, p(0))
        jb.push(2, p(2))
        jb.push(5, p(5))
        val out = List(6) { jb.pull().describe() }
        // 0 ok, 1 lost but 2 present -> FEC from 2, 2 ok, 3 lost (4 missing too) -> conceal, 4 lost, 5 present -> FEC, 5 ok
        assertEquals(listOf("P0", "F2", "P2", "C", "F5", "P5"), out)
    }

    @Test
    fun underrunConcealsBrieflyThenGoesIdle() {
        val jb = JitterBuffer(targetFrames = 1, maxConcealFrames = 3)
        jb.push(0, p(0))
        assertEquals("P0", jb.pull().describe())
        assertEquals(listOf("C", "C", "C", "-"), List(4) { jb.pull().describe() })
        assertFalse(jb.isActive)
    }

    @Test
    fun endedStreamDrainsWithoutConcealment() {
        val jb = JitterBuffer(targetFrames = 3)
        jb.push(0, p(0)); jb.push(1, p(1))
        jb.markEnded()
        assertEquals(listOf("P0", "P1", "-"), List(3) { jb.pull().describe() })
        assertFalse(jb.isActive)
    }

    @Test
    fun dropsLatePacketsAndTrimsOverflow() {
        val jb = JitterBuffer(targetFrames = 1, maxFrames = 4)
        jb.push(0, p(0))
        assertEquals("P0", jb.pull().describe())
        jb.push(0, p(0)) // duplicate/late
        for (i in 1..9) jb.push(i.toLong(), p(i))
        // Only the newest 4 frames are kept (max 200 ms equivalent).
        assertEquals(listOf("P6", "P7", "P8", "P9"), List(4) { jb.pull().describe() })
    }

    @Test
    fun restartsOnNewTransmission() {
        val jb = JitterBuffer(targetFrames = 1)
        for (i in 500..502) jb.push(i.toLong(), p(i))
        jb.pull()
        jb.push(0, p(100)) // new tx_start resets seq to 0
        assertEquals("P100", jb.pull().describe())
    }

    @Test
    fun handlesSequenceWrapAround() {
        val jb = JitterBuffer(targetFrames = 2)
        jb.push(0xFFFF_FFFFL, p(1))
        jb.push(0, p(2))
        assertEquals(listOf("P1", "P2"), List(2) { jb.pull().describe() })
        assertEquals(-1, JitterBuffer.wrapDiff(0xFFFF_FFFFL, 0))
        assertEquals(1, JitterBuffer.wrapDiff(0, 0xFFFF_FFFFL))
    }

    @Test
    fun buffersByTimeNotByPullCount() {
        var now = 0L
        val jb = JitterBuffer(targetFrames = 3, clockMs = { now })
        jb.push(0, p(0))
        // Unpaced pulls (a fresh AudioTrack accepts writes immediately) must not start playout.
        assertEquals(listOf("-", "-", "-", "-", "-"), List(5) { jb.pull().describe() })
        now = 40
        assertEquals("-", jb.pull().describe())
        // 60 ms after the first packet playout starts, even with a single packet.
        now = 60
        assertEquals("P0", jb.pull().describe())
    }

    /**
     * Model of the playback loop in the Wear OS AudioEngine: every [RxMixer.pull] result is written
     * with WRITE_BLOCKING into an AudioTrack holding [capFrames] frames. A write only blocks while
     * that buffer is full; after play() the track consumes one frame per 20 ms. One sender delivers
     * [packets] packets every 20 ms (no network jitter, no loss), then `rx_stop`.
     */
    private fun simulatePlayout(capFrames: Int, tone: Boolean, packets: Int = 50): List<String> {
        var now = 0L
        val decoded = mutableListOf<String>()
        val decoder = object : PcmDecoder {
            override fun decode(packet: ByteArray?, fec: Boolean): ShortArray {
                decoded += when {
                    packet == null -> "PLC"
                    fec -> "F${packet[0]}"
                    else -> "P${packet[0]}"
                }
                return ShortArray(960)
            }

            override fun close() = Unit
        }
        val mixer = RxMixer(decoderFactory = { decoder }, frameSamples = 960, clock = { now })
        val key = StreamKey(FrameKind.GROUP, 123, 456)
        if (tone) mixer.playTone(Tones.rxStart(48_000)) // rx_start beep, audio follows ~30 ms later
        val firstAt = if (tone) 30L else 0L
        var nextPacket = 0
        var ended = false
        var trackOpen = false
        var trackStart = 0L
        var written = 0L
        while (now < 2_000) {
            while (nextPacket < packets && firstAt + 20L * nextPacket <= now) {
                mixer.push(key, nextPacket.toLong(), p(nextPacket))
                nextPacket++
            }
            if (nextPacket == packets && !ended && now >= firstAt + 20L * packets) {
                mixer.markEnded(FrameKind.GROUP, 123, 456)
                ended = true
            }
            val frame = mixer.pull()
            if (frame == null && !mixer.hasActivity() && !trackOpen) {
                // The playback thread sleeps until the next packet arrives.
                now = maxOf(now + 1, if (nextPacket < packets) firstAt + 20L * nextPacket else 2_000)
                continue
            }
            if (!trackOpen) {
                trackOpen = true
                trackStart = now
                written = 0
            }
            val consumed = (now - trackStart) / 20
            if (written - consumed >= capFrames) now = maxOf(now, trackStart + 20L * (written - capFrames + 1))
            written++
        }
        return decoded
    }

    @Test
    fun freshOutputBufferDoesNotCauseLossAtStartOfReception() {
        val expected = List(50) { "P$it" }
        for (cap in listOf(4, 6, 8, 16)) {
            assertEquals("cap=$cap without tone", expected, simulatePlayout(cap, tone = false))
            assertEquals("cap=$cap with tone", expected, simulatePlayout(cap, tone = true))
        }
    }

    private class FakeDecoder(private val value: Short) : PcmDecoder {
        val calls = mutableListOf<String>()
        var closed = false
        override fun decode(packet: ByteArray?, fec: Boolean): ShortArray {
            calls += when {
                packet == null -> "plc"
                fec -> "fec"
                else -> "pkt"
            }
            return ShortArray(4) { value }
        }

        override fun close() {
            closed = true
        }
    }

    @Test
    fun rxMixerMixesStreamsAndTones() {
        var now = 0L
        val decoders = mutableListOf<FakeDecoder>()
        val mixer = RxMixer(
            decoderFactory = { FakeDecoder(if (decoders.isEmpty()) 1000 else 2000).also { decoders += it } },
            frameSamples = 4,
            clock = { now },
            streamTimeoutMs = 100,
            jitterFactory = { JitterBuffer(targetFrames = 1) },
        )
        assertNull(mixer.pull())
        val a = StreamKey(FrameKind.GROUP, 123, 456)
        val b = StreamKey(FrameKind.PRIVATE, 789, 789)
        mixer.push(a, 0, p(0))
        mixer.push(b, 0, p(0))
        assertEquals(setOf(a, b), mixer.activeStreams())
        val out = mixer.pull()
        assertNotNull(out)
        assertArrayEquals(ShortArray(4) { 3000 }, out)

        mixer.playTone(ShortArray(6) { 10 })
        mixer.markEnded(FrameKind.GROUP, 123, 456)
        mixer.markEnded(FrameKind.PRIVATE, 789, 789)
        // Both streams ended -> only the tone is left (4 + 2 samples).
        assertArrayEquals(ShortArray(4) { 10 }, mixer.pull())
        assertArrayEquals(shortArrayOf(10, 10, 0, 0), mixer.pull())
        now = 1_000
        assertNull(mixer.pull())
        assertTrue(decoders.all { it.closed })
        assertFalse(mixer.hasActivity())
    }

    @Test
    fun mixerClamps() {
        val out = Mixer.mix(listOf(shortArrayOf(30000, -30000), shortArrayOf(30000, -30000)), 2)
        assertArrayEquals(shortArrayOf(Short.MAX_VALUE, Short.MIN_VALUE), out)
        assertArrayEquals(shortArrayOf(50, 0), Mixer.mix(listOf(shortArrayOf(100, 0)), 2, 0.5f))
    }

    @Test
    fun tonesHaveExpectedLength() {
        assertEquals(4800, Tones.txStart().size)
        assertEquals(4800, Tones.rxStart().size)
        assertEquals(4800, Tones.rxEnd().size)
        assertEquals(12000, Tones.txEnd().size)
        assertTrue(Tones.txStart().any { it != 0.toShort() })
    }
}
