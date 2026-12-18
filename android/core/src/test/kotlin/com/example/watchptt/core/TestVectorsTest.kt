package com.example.watchptt.core

import com.example.watchptt.core.audio.FrameCodec
import com.example.watchptt.core.audio.FrameHeader
import com.example.watchptt.core.audio.FrameKind
import com.example.watchptt.core.crypto.AudioCrypto
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Reproduces docs/test-vectors.json byte for byte (binding for all implementations). */
class TestVectorsTest {

    private data class Case(
        val name: String,
        val kind: Int,
        val channel: Int,
        val sender: Int,
        val keyId: Int,
        val seq: Long,
        val nonce: ByteArray,
        val opus: ByteArray,
        val header: ByteArray,
        val aad: ByteArray,
        val ciphertext: ByteArray,
        val tag: ByteArray,
        val frame: ByteArray,
    )

    private val vectors = run {
        val path = System.getProperty("watchptt.testVectors") ?: "../../docs/test-vectors.json"
        val file = File(path)
        assertTrue("test vectors not found at $path", file.isFile)
        Json.parseToJsonElement(file.readText()).jsonObject
    }

    private val key: ByteArray = hex(vectors["keyHex"]!!.jsonPrimitive.content)

    private val cases: List<Case> = vectors["cases"]!!.jsonArray.map { e ->
        val o = e.jsonObject
        fun s(k: String) = o[k]!!.jsonPrimitive.content
        Case(
            name = s("name"),
            kind = o["kind"]!!.jsonPrimitive.int,
            channel = o["channel"]!!.jsonPrimitive.int,
            sender = o["sender"]!!.jsonPrimitive.int,
            keyId = o["keyId"]!!.jsonPrimitive.int,
            seq = o["seq"]!!.jsonPrimitive.long,
            nonce = hex(s("nonceHex")),
            opus = hex(s("opusHex")),
            header = hex(s("headerHex")),
            aad = hex(s("aadHex")),
            ciphertext = hex(s("ciphertextHex")),
            tag = hex(s("tagHex")),
            frame = hex(s("frameHex")),
        )
    }

    private fun headerOf(c: Case) = FrameHeader(
        kind = FrameKind.fromCode(c.kind)!!,
        channel = c.channel,
        sender = c.sender,
        keyId = c.keyId,
        seq = c.seq,
    )

    @Test
    fun allCasesPresent() {
        assertEquals(4, cases.size)
        assertEquals(32, key.size)
    }

    @Test
    fun headerEncoding() {
        for (c in cases) {
            assertArrayEquals(c.name, c.header, FrameCodec.encodeHeader(headerOf(c)))
        }
    }

    @Test
    fun aadEncoding() {
        for (c in cases) {
            assertArrayEquals(c.name, c.aad, FrameCodec.aad(headerOf(c)))
        }
    }

    @Test
    fun encryptionProducesExactFrame() {
        val crypto = AudioCrypto()
        for (c in cases) {
            val frame = crypto.seal(key, headerOf(c), c.opus, c.nonce)
            assertArrayEquals(c.name, c.frame, frame)
            val payload = frame.copyOfRange(FrameCodec.HEADER_SIZE, frame.size)
            assertArrayEquals(c.name, c.nonce, payload.copyOfRange(0, 12))
            assertArrayEquals(c.name, c.ciphertext, payload.copyOfRange(12, 12 + c.opus.size))
            assertArrayEquals(c.name, c.tag, payload.copyOfRange(12 + c.opus.size, payload.size))
        }
    }

    @Test
    fun decodeAndDecrypt() {
        val crypto = AudioCrypto()
        for (c in cases) {
            val frame = FrameCodec.decode(c.frame)
            assertNotNull(c.name, frame)
            val h = frame!!.header
            assertEquals(c.name, 1, h.version)
            assertEquals(c.name, c.kind, h.kind.code)
            assertEquals(c.name, c.channel, h.channel)
            assertEquals(c.name, c.sender, h.sender)
            assertEquals(c.name, c.keyId, h.keyId)
            assertEquals(c.name, 0, h.flags)
            assertEquals(c.name, c.seq, h.seq)
            assertArrayEquals(c.name, c.opus, crypto.open(key, frame))
        }
    }

    @Test
    fun serverRewrittenFieldsDoNotBreakAuthentication() {
        // The server rewrites channel/sender (not part of the AAD); decryption must still succeed.
        val crypto = AudioCrypto()
        val clientFrame = cases.first { it.name == "private_client_to_server" }.frame
        val serverFrame = cases.first { it.name == "private_server_to_client" }.frame
        assertArrayEquals(
            crypto.open(key, FrameCodec.decode(clientFrame)!!),
            crypto.open(key, FrameCodec.decode(serverFrame)!!),
        )
    }

    @Test
    fun tamperedFramesAreRejected() {
        val crypto = AudioCrypto()
        for (c in cases) {
            // Flip a ciphertext bit.
            val bad = c.frame.copyOf().also { it[FrameCodec.HEADER_SIZE + 12] = (it[FrameCodec.HEADER_SIZE + 12].toInt() xor 1).toByte() }
            assertNull(c.name, crypto.open(key, FrameCodec.decode(bad)!!))
            // Change keyId (part of the AAD).
            val badKeyId = c.frame.copyOf().also { it[6] = (it[6] + 1).toByte() }
            assertNull(c.name, crypto.open(key, FrameCodec.decode(badKeyId)!!))
            // Change seq (part of the AAD).
            val badSeq = c.frame.copyOf().also { it[11] = (it[11] + 1).toByte() }
            assertNull(c.name, crypto.open(key, FrameCodec.decode(badSeq)!!))
            // Wrong key.
            assertNull(c.name, crypto.open(ByteArray(32), FrameCodec.decode(c.frame)!!))
        }
    }

    @Test
    fun frameBoundsAndVersion() {
        assertNull(FrameCodec.decode(ByteArray(FrameCodec.MIN_FRAME_SIZE - 1)))
        assertNull(FrameCodec.decode(ByteArray(FrameCodec.MAX_FRAME_SIZE + 1)))
        val wrongVersion = cases[0].frame.copyOf().also { it[0] = 2 }
        assertNull(FrameCodec.decode(wrongVersion))
        val unknownKind = cases[0].frame.copyOf().also { it[1] = 3 }
        assertNull(FrameCodec.decode(unknownKind))
    }

    @Test
    fun randomNoncesRoundTrip() {
        val crypto = AudioCrypto()
        val header = FrameHeader(FrameKind.GROUP, 500, 0, 9, 42)
        val opus = ByteArray(80) { it.toByte() }
        val a = crypto.seal(key, header, opus)
        val b = crypto.seal(key, header, opus)
        assertTrue(!a.contentEquals(b))
        assertArrayEquals(opus, crypto.open(key, FrameCodec.decode(a)!!))
        assertArrayEquals(opus, crypto.open(key, FrameCodec.decode(b)!!))
    }

    companion object {
        fun hex(s: String): ByteArray = ByteArray(s.length / 2) { i -> s.substring(2 * i, 2 * i + 2).toInt(16).toByte() }
    }
}
