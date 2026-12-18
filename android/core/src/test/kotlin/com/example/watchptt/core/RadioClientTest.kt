package com.example.watchptt.core

import com.example.watchptt.core.audio.FrameCodec
import com.example.watchptt.core.audio.FrameHeader
import com.example.watchptt.core.audio.FrameKind
import com.example.watchptt.core.audio.StreamKey
import com.example.watchptt.core.crypto.AudioCrypto
import com.example.watchptt.core.protocol.ClientInfo
import com.example.watchptt.core.protocol.Platform
import com.example.watchptt.core.protocol.Target
import com.example.watchptt.core.protocol.TargetKind
import com.example.watchptt.core.radio.Backoff
import com.example.watchptt.core.radio.RadioClient
import com.example.watchptt.core.radio.RadioEvent
import com.example.watchptt.core.radio.RadioState
import com.example.watchptt.core.radio.StopReason
import com.example.watchptt.core.radio.TxStartResult
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import okhttp3.OkHttpClient
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import okio.ByteString.Companion.toByteString
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.util.Base64
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.random.Random

class RadioClientTest {

    /** Server side of one WebSocket connection. */
    private class ServerPeer : WebSocketListener() {
        val inbox = LinkedBlockingQueue<Any>()
        @Volatile var socket: WebSocket? = null
        val opened = java.util.concurrent.CountDownLatch(1)

        override fun onOpen(webSocket: WebSocket, response: Response) {
            socket = webSocket
            opened.countDown()
        }

        override fun onMessage(webSocket: WebSocket, text: String) {
            inbox.add(text)
        }

        override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
            inbox.add(bytes)
        }

        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
            webSocket.close(code, null)
        }

        fun nextJson(): JsonObject {
            val m = inbox.poll(5, TimeUnit.SECONDS)
            assertNotNull("expected a text message", m)
            assertTrue("expected text but got $m", m is String)
            return Json.parseToJsonElement(m as String).jsonObject
        }

        /** Next text message that is not a ping. */
        fun nextControl(): JsonObject {
            while (true) {
                val j = nextJson()
                if (j["type"]!!.jsonPrimitive.content != "ping") return j
            }
        }

        fun nextBinary(): ByteArray {
            while (true) {
                val m = inbox.poll(5, TimeUnit.SECONDS)
                assertNotNull("expected a binary message", m)
                if (m is ByteString) return m.toByteArray()
            }
        }

        fun send(json: String) {
            assertTrue(socket!!.send(json))
        }
    }

    private val server = MockWebServer()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val key = Random(1).nextBytes(32)
    private val keyB64 = Base64.getEncoder().encodeToString(key)
    private val crypto = AudioCrypto()

    @Before
    fun setUp() {
        server.start()
    }

    @After
    fun tearDown() {
        scope.cancel()
        server.close()
    }

    private fun peer(): ServerPeer {
        val p = ServerPeer()
        server.enqueue(MockResponse.Builder().webSocketUpgrade(p).build())
        return p
    }

    private fun client(token: String? = "wpt_test") = RadioClient(
        serverUrl = server.url("/").toString().trimEnd('/'),
        tokenProvider = { token },
        clientInfo = ClientInfo(Platform.WEAROS, "1.0.0-test"),
        httpClient = OkHttpClient(),
        scope = scope,
        backoff = Backoff(initialMs = 50, maxMs = 200, jitter = 0.0),
    )

    private fun <T> awaitValue(timeoutMs: Long = 5_000, supplier: () -> T?): T {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            supplier()?.let { return it }
            Thread.sleep(10)
        }
        throw AssertionError("condition not met within $timeoutMs ms")
    }

    private val authOk =
        """{"type":"auth_ok","sessionId":"s1","user":{"id":"u1","displayName":"Anna","callNumber":123,"role":"user","createdAt":0},"audio":{"codec":"opus","sampleRate":48000,"channels":1,"frameMs":20,"bitrate":32000},"heartbeatMs":15000}"""

    @Test
    fun authJoinTransmitAndReceive() {
        val p = peer()
        val c = client()
        val received = CopyOnWriteArrayList<Triple<StreamKey, Long, ByteArray>>()
        c.audioSink = com.example.watchptt.core.radio.AudioFrameSink { s, seq, opus -> received += Triple(s, seq, opus) }
        val events = CopyOnWriteArrayList<RadioEvent>()
        scope.launch { c.events.collect { events += it } }

        c.join(321)
        c.start()

        val auth = p.nextJson()
        assertEquals("auth", auth["type"]!!.jsonPrimitive.content)
        assertEquals("wpt_test", auth["token"]!!.jsonPrimitive.content)
        assertEquals(1, auth["client"]!!.jsonObject["protocol"]!!.jsonPrimitive.int)
        assertEquals("wearos", auth["client"]!!.jsonObject["platform"]!!.jsonPrimitive.content)

        p.send(authOk)
        val join = p.nextControl()
        assertEquals("join", join["type"]!!.jsonPrimitive.content)
        assertEquals(321, join["group"]!!.jsonPrimitive.int)
        awaitValue { c.state.value as? RadioState.Connected }

        // Not joined yet -> cannot transmit.
        assertEquals(TxStartResult.NO_CHANNEL, c.startTx(Target.group(321)))

        p.send("""{"type":"joined","group":321,"key":"$keyB64","keyId":5,"listeners":2}""")
        awaitValue { c.groups.value[321]?.takeIf { it.joined } }
        assertEquals(2, c.groups.value[321]!!.listeners)

        assertEquals(TxStartResult.STARTED, c.startTx(Target.group(321)))
        val txStart = p.nextControl()
        assertEquals("tx_start", txStart["type"]!!.jsonPrimitive.content)
        assertEquals("group", txStart["target"]!!.jsonObject["kind"]!!.jsonPrimitive.content)

        val opus0 = byteArrayOf(1, 2, 3, 4, 5)
        val opus1 = byteArrayOf(6, 7, 8)
        assertTrue(c.sendAudio(opus0))
        assertTrue(c.sendAudio(opus1))
        val f0 = FrameCodec.decode(p.nextBinary())!!
        val f1 = FrameCodec.decode(p.nextBinary())!!
        assertEquals(FrameKind.GROUP, f0.header.kind)
        assertEquals(321, f0.header.channel)
        assertEquals(0, f0.header.sender)
        assertEquals(5, f0.header.keyId)
        assertEquals(0L, f0.header.seq)
        assertEquals(1L, f1.header.seq)
        assertArrayEquals(opus0, crypto.open(key, f0))
        assertArrayEquals(opus1, crypto.open(key, f1))

        c.stopTx()
        assertEquals("tx_stop", p.nextControl()["type"]!!.jsonPrimitive.content)

        // Server -> client audio and rx events.
        p.send("""{"type":"rx_start","kind":"group","group":321,"from":{"number":456,"name":"Ben"}}""")
        val incoming = byteArrayOf(9, 9, 9)
        val frame = crypto.seal(key, FrameHeader(FrameKind.GROUP, 321, 456, 5, 77), incoming)
        assertTrue(p.socket!!.send(frame.toByteString()))
        // Frame with unknown keyId is dropped.
        assertTrue(p.socket!!.send(crypto.seal(key, FrameHeader(FrameKind.GROUP, 321, 456, 6, 78), incoming).toByteString()))
        val got = awaitValue { received.firstOrNull() }
        assertEquals(StreamKey(FrameKind.GROUP, 321, 456), got.first)
        assertEquals(77L, got.second)
        assertArrayEquals(incoming, got.third)
        val rx = awaitValue { events.filterIsInstance<RadioEvent.RxStart>().firstOrNull() }
        assertEquals(456, rx.from.number)
        Thread.sleep(100)
        assertEquals(1, received.size)

        c.stop()
        assertEquals(RadioState.Idle, c.state.value)
    }

    @Test
    fun privateCallKeyAndIncomingCall() {
        val p = peer()
        val c = client()
        val received = CopyOnWriteArrayList<StreamKey>()
        c.audioSink = com.example.watchptt.core.radio.AudioFrameSink { s, _, _ -> received += s }
        val events = CopyOnWriteArrayList<RadioEvent>()
        scope.launch { c.events.collect { events += it } }
        c.start()
        p.nextJson()
        p.send(authOk)
        awaitValue { c.state.value as? RadioState.Connected }

        // Someone opens a call to us: we get the pair key and can receive.
        p.send("""{"type":"call_ready","number":456,"name":"Ben","online":true,"key":"$keyB64","keyId":2}""")
        val incoming = awaitValue { events.filterIsInstance<RadioEvent.IncomingCall>().firstOrNull() }
        assertEquals(456, incoming.number)
        assertEquals(TxStartResult.NO_CHANNEL, c.startTx(Target.call(456))) // not opened by us
        p.socket!!.send(crypto.seal(key, FrameHeader(FrameKind.PRIVATE, 456, 456, 2, 0), byteArrayOf(1)).toByteString())
        awaitValue { received.firstOrNull() }

        c.openCall(456)
        val open = p.nextControl()
        assertEquals("call_open", open["type"]!!.jsonPrimitive.content)
        assertEquals(456, open["number"]!!.jsonPrimitive.int)
        p.send("""{"type":"call_ready","number":456,"name":"Ben","online":true,"key":"$keyB64","keyId":2}""")
        awaitValue { c.calls.value[456]?.takeIf { it.outgoing && it.ready } }
        assertEquals(TxStartResult.STARTED, c.startTx(Target.call(456)))
        val tx = p.nextControl()
        assertEquals("private", tx["target"]!!.jsonObject["kind"]!!.jsonPrimitive.content)
        assertTrue(c.sendAudio(byteArrayOf(3, 3)))
        val f = FrameCodec.decode(p.nextBinary())!!
        assertEquals(FrameKind.PRIVATE, f.header.kind)
        assertEquals(456, f.header.channel)
        assertEquals(2, f.header.keyId)

        // Server rejects -> transmission interrupted.
        p.send("""{"type":"error","op":"tx_start","reason":"no_call","number":456}""")
        awaitValue { events.filterIsInstance<RadioEvent.TxInterrupted>().firstOrNull() }
        assertTrue(!c.isTransmitting)
        c.stop()
    }

    @Test
    fun reconnectsAndRejoinsAfterConnectionLoss() {
        val p1 = peer()
        val p2 = peer()
        val c = client()
        c.join(100)
        c.join(999)
        c.setMuted(999, true)
        c.openCall(456)
        c.start()
        p1.nextJson()
        p1.send(authOk)
        val first = List(4) { p1.nextControl()["type"]!!.jsonPrimitive.content }
        assertEquals(listOf("join", "join", "mute", "call_open"), first)
        p1.send("""{"type":"joined","group":100,"key":"$keyB64","keyId":0,"listeners":1}""")
        awaitValue { c.groups.value[100]?.takeIf { it.joined } }

        assertEquals(TxStartResult.STARTED, c.startTx(Target.group(100)))
        p1.nextControl()
        val events = CopyOnWriteArrayList<RadioEvent>()
        scope.launch { c.events.collect { events += it } }
        Thread.sleep(50)

        // Server ends the session (4000 = timeout); the client must reconnect.
        p1.socket!!.close(4000, "timeout")
        awaitValue { c.state.value as? RadioState.Reconnecting }
        awaitValue { events.filterIsInstance<RadioEvent.TxInterrupted>().firstOrNull() }
        assertTrue(!c.isTransmitting)
        assertTrue(c.groups.value[100]?.joined == false)

        val auth = p2.nextJson()
        assertEquals("auth", auth["type"]!!.jsonPrimitive.content)
        p2.send(authOk)
        val again = List(4) { p2.nextControl() }
        assertEquals(listOf("join", "join", "mute", "call_open"), again.map { it["type"]!!.jsonPrimitive.content })
        assertEquals(listOf(100, 999), again.take(2).map { it["group"]!!.jsonPrimitive.int })
        awaitValue { c.state.value as? RadioState.Connected }
        c.stop()
    }

    @Test
    fun kickedStopsWithoutReconnect() {
        val p = peer()
        val c = client()
        c.start()
        p.nextJson()
        p.send(authOk)
        awaitValue { c.state.value as? RadioState.Connected }
        p.send("""{"type":"kicked","reason":"revoked"}""")
        val stopped = awaitValue { c.state.value as? RadioState.Stopped }
        assertEquals(StopReason.Kicked("revoked"), stopped.reason)
        Thread.sleep(300)
        assertEquals(1, server.requestCount)
    }

    @Test
    fun replacedReconnectsAndStopsOnlyWhenRepeated() {
        val peers = List(3) { peer() }
        val c = client()
        c.join(100)
        c.start()

        // 1st replacement: kicked message (+ close 4009) -> reconnect and re-join.
        peers[0].nextJson()
        peers[0].send(authOk)
        assertEquals("join", peers[0].nextControl()["type"]!!.jsonPrimitive.content)
        awaitValue { c.state.value as? RadioState.Connected }
        peers[0].send("""{"type":"kicked","reason":"replaced"}""")
        peers[0].socket!!.close(4009, "replaced")

        // 2nd replacement: close code 4009 only -> reconnect again.
        assertEquals("auth", peers[1].nextJson()["type"]!!.jsonPrimitive.content)
        peers[1].send(authOk)
        assertEquals("join", peers[1].nextControl()["type"]!!.jsonPrimitive.content)
        awaitValue { c.state.value as? RadioState.Connected }
        peers[1].socket!!.close(4009, "replaced")

        // 3rd replacement within 60 s: another client really uses this token -> stop.
        assertEquals("auth", peers[2].nextJson()["type"]!!.jsonPrimitive.content)
        peers[2].send(authOk)
        awaitValue { c.state.value as? RadioState.Connected }
        peers[2].send("""{"type":"kicked","reason":"replaced"}""")
        val stopped = awaitValue { c.state.value as? RadioState.Stopped }
        assertEquals(StopReason.Kicked("replaced"), stopped.reason)
        Thread.sleep(300)
        assertEquals(3, server.requestCount)
    }

    @Test
    fun authErrorStopsAndMissingTokenStops() {
        val p = peer()
        val c = client()
        c.start()
        p.nextJson()
        p.send("""{"type":"auth_error","reason":"invalid_token"}""")
        val stopped = awaitValue { c.state.value as? RadioState.Stopped }
        assertEquals(StopReason.AuthFailed("invalid_token"), stopped.reason)

        val noToken = client(token = null)
        noToken.start()
        assertEquals(RadioState.Stopped(StopReason.NoToken), noToken.state.value)
    }

    @Test
    fun rejectsInvalidNumbers() {
        val c = client()
        assertTrue(!c.join(99))
        assertTrue(!c.join(1000))
        assertTrue(!c.openCall(0))
        assertTrue(c.join(100))
        assertEquals(setOf(100), c.groups.value.keys)
        assertEquals(TargetKind.GROUP, Target.group(100).kind)
    }
}
