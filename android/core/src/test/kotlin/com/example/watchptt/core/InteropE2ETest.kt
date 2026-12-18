package com.example.watchptt.core

import com.example.watchptt.core.api.ApiClient
import com.example.watchptt.core.api.ApiException
import com.example.watchptt.core.audio.FrameCodec
import com.example.watchptt.core.audio.FrameKind
import com.example.watchptt.core.audio.StreamKey
import com.example.watchptt.core.crypto.AudioCrypto
import com.example.watchptt.core.protocol.AudioProfile
import com.example.watchptt.core.protocol.AuthResult
import com.example.watchptt.core.protocol.ClientInfo
import com.example.watchptt.core.protocol.DeviceInfo
import com.example.watchptt.core.protocol.InviteSummary
import com.example.watchptt.core.protocol.PROTOCOL_VERSION
import com.example.watchptt.core.protocol.PairedDevice
import com.example.watchptt.core.protocol.PairingStatus
import com.example.watchptt.core.protocol.Peer
import com.example.watchptt.core.protocol.Platform
import com.example.watchptt.core.protocol.PolicyAcceptResult
import com.example.watchptt.core.protocol.RedeemRequest
import com.example.watchptt.core.protocol.Role
import com.example.watchptt.core.protocol.Target
import com.example.watchptt.core.protocol.TargetKind
import com.example.watchptt.core.radio.AudioFrameSink
import com.example.watchptt.core.radio.Backoff
import com.example.watchptt.core.radio.RadioClient
import com.example.watchptt.core.radio.RadioEvent
import com.example.watchptt.core.radio.RadioState
import com.example.watchptt.core.radio.StopReason
import com.example.watchptt.core.radio.TxStartResult
import com.example.watchptt.core.util.InviteCode
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import org.junit.After
import org.junit.AfterClass
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.BeforeClass
import org.junit.Test
import java.io.BufferedReader
import java.io.File
import java.io.InputStreamReader
import java.util.Base64
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * End-to-end interoperability test: the Kotlin `:core` clients ([ApiClient], [RadioClient]) against
 * the real Node.js backend (server/backend, started with test/interop/serve.js on a random port with
 * a temporary database). Covers the REST contract (PROTOCOL.md 3-7), the WebSocket radio protocol
 * (9.1-9.5) and the binary audio frames end to end, including the server's header rewrite.
 *
 * Opt-in: skipped unless the environment variable `WATCHPTT_E2E` is set (see core/build.gradle.kts).
 * A raw OkHttp WebSocket ("probe") checks the wire format independently of the client's parser.
 */
class InteropE2ETest {

    private data class ServerInfo(
        val url: String,
        val wsUrl: String,
        val adminToken: String,
        val policyVersion: String,
        val envFile: File,
    )

    companion object {
        private const val TIMEOUT_MS = 10_000L
        private val JSON_TYPE = "application/json; charset=utf-8".toMediaType()

        private var process: Process? = null
        private lateinit var info: ServerInfo
        private val http: OkHttpClient = OkHttpClient.Builder()
            .readTimeout(20, TimeUnit.SECONDS)
            .build()

        /** Call numbers handed out to the users of this run (100-999, unique per server). */
        private val numbers = AtomicInteger(400)

        @JvmStatic
        @BeforeClass
        fun startServer() {
            val flag = System.getProperty("watchptt.e2e").orEmpty()
            assumeTrue("set WATCHPTT_E2E=1 to run the interoperability test", flag.isNotEmpty() && flag != "0")
            val serverDir = File(requireNotNull(System.getProperty("watchptt.serverDir")))
            val node = System.getProperty("watchptt.node") ?: "node"
            val p = ProcessBuilder(node, "test/interop/serve.js")
                .directory(serverDir)
                .redirectError(ProcessBuilder.Redirect.INHERIT)
                .start()
            process = p
            val line = BufferedReader(InputStreamReader(p.inputStream)).readLine()
                ?: error("interop server did not start (is `npm ci` done in ${serverDir.path}?)")
            val obj = Json.parseToJsonElement(line).jsonObject
            info = ServerInfo(
                url = obj.str("url"),
                wsUrl = obj.str("wsUrl"),
                adminToken = obj.str("adminToken"),
                policyVersion = obj.str("policyVersion"),
                envFile = File(obj.str("envFile")),
            )
        }

        @JvmStatic
        @AfterClass
        fun stopServer() {
            val p = process ?: return
            runCatching { p.outputStream.close() } // serve.js exits when stdin closes
            if (!p.waitFor(10, TimeUnit.SECONDS)) p.destroyForcibly()
        }

        private fun JsonObject.str(key: String): String = getValue(key).jsonPrimitive.content
        private fun JsonObject.num(key: String): Int = getValue(key).jsonPrimitive.int
        private fun JsonObject.obj(key: String): JsonObject = getValue(key).jsonObject
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val radios = CopyOnWriteArrayList<Radio>()
    private val peers = CopyOnWriteArrayList<RawPeer>()
    private val crypto = AudioCrypto()

    @After
    fun tearDown() {
        radios.forEach { it.client.stop() }
        peers.forEach { it.ws.cancel() }
        scope.cancel()
    }

    // ------------------------------------------------------------------ helpers

    private fun nextNumber(): Int = numbers.incrementAndGet().also { check(it <= 999) }

    private fun publicApi() = ApiClient(info.url, http, "WatchPTT-Interop")

    private fun api(token: String) = ApiClient(info.url, http, "WatchPTT-Interop") { token }

    /** Admin API (x-admin-token, loopback). Returns `data`. */
    private fun admin(method: String, path: String, body: String? = null): JsonObject {
        val request = Request.Builder()
            .url(info.url + path)
            .header("x-admin-token", info.adminToken)
            .method(method, (body ?: if (method == "GET") null else "{}")?.toRequestBody(JSON_TYPE))
            .build()
        http.newCall(request).execute().use { response ->
            val text = response.body.string()
            assertEquals("admin $method $path: $text", 200, response.code)
            return Json.parseToJsonElement(text).jsonObject.obj("data")
        }
    }

    private fun adminInvite(role: String): String =
        admin("POST", "/admin/invites", """{"role":"$role"}""").obj("invite").str("code")

    private suspend fun register(name: String, role: String = "user", platform: Platform = Platform.ANDROID): AuthResult {
        val code = adminInvite(role)
        val number = nextNumber()
        return publicApi().redeem(RedeemRequest(code, name, number, info.policyVersion, DeviceInfo(platform, "$name phone")))
    }

    /** Automatic watch enrolment (PROTOCOL.md 5.1) of a phone's user. */
    private suspend fun enrollWatch(phone: AuthResult, name: String = "Watch"): AuthResult {
        val code = api(phone.deviceToken).createEnrollCode()
        return publicApi().enroll(code.enrollCode, DeviceInfo(Platform.WEAROS, name))
    }

    private suspend fun assertApiError(status: Int, code: String, block: suspend () -> Unit): ApiException {
        try {
            block()
        } catch (e: ApiException) {
            assertEquals("HTTP status for $code (${e.message})", status, e.httpStatus)
            assertEquals(code, e.code)
            return e
        }
        throw AssertionError("expected ApiException $status $code")
    }

    private fun <T> await(what: String, timeoutMs: Long = TIMEOUT_MS, supplier: () -> T?): T {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            supplier()?.let { return it }
            Thread.sleep(10)
        }
        throw AssertionError("timed out waiting for $what")
    }

    private fun opusPacket(i: Int): ByteArray = byteArrayOf(0xFC.toByte(), i.toByte(), 0x11, 0x22, 0x33, (i * 7).toByte())

    /** A [RadioClient] with recorded events and decrypted audio. */
    private inner class Radio(token: String, val label: String, protocol: Int = PROTOCOL_VERSION) {
        val events = CopyOnWriteArrayList<RadioEvent>()
        val audio = CopyOnWriteArrayList<Triple<StreamKey, Long, ByteArray>>()
        val client = RadioClient(
            serverUrl = info.url,
            tokenProvider = { token },
            clientInfo = ClientInfo(Platform.WEAROS, "interop", protocol),
            httpClient = http,
            scope = scope,
            backoff = Backoff(initialMs = 200, maxMs = 1_000, jitter = 0.0),
        )

        init {
            radios += this
            client.audioSink = AudioFrameSink { stream, seq, opus -> audio += Triple(stream, seq, opus) }
            scope.launch(start = CoroutineStart.UNDISPATCHED) { client.events.collect { events += it } }
        }

        fun connected(): RadioState.Connected = await("$label connected") { client.state.value as? RadioState.Connected }

        fun joined(group: Int) = await("$label joined $group") { client.groups.value[group]?.takeIf { it.joined } }

        fun stopped(): StopReason = await("$label stopped") { (client.state.value as? RadioState.Stopped)?.reason }

        inline fun <reified T : RadioEvent> event(what: String, crossinline match: (T) -> Boolean = { true }): T =
            await("$label: $what") { events.firstOrNull { it is T && match(it) } as T? }

        fun audioFrom(stream: StreamKey, count: Int): List<Triple<StreamKey, Long, ByteArray>> =
            await("$label: $count frames of $stream") { audio.filter { it.first == stream }.takeIf { it.size >= count } }

        fun clear() {
            events.clear()
            audio.clear()
        }
    }

    /** Raw WebSocket client: checks the JSON and binary wire format without the client's parser. */
    private inner class RawPeer(private val token: String, val label: String) : WebSocketListener() {
        val texts = CopyOnWriteArrayList<JsonObject>()
        val frames = CopyOnWriteArrayList<ByteArray>()

        @Volatile
        var closeCode: Int? = null
        val ws: WebSocket = http.newWebSocket(Request.Builder().url(info.wsUrl).build(), this)

        init {
            peers += this
        }

        override fun onOpen(webSocket: WebSocket, response: Response) {
            webSocket.send("""{"type":"auth","token":"$token","client":{"platform":"wearos","app":"probe","protocol":1}}""")
        }

        override fun onMessage(webSocket: WebSocket, text: String) {
            texts += Json.parseToJsonElement(text).jsonObject
        }

        override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
            frames += bytes.toByteArray()
        }

        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
            closeCode = code
            webSocket.close(1000, null)
        }

        override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
            if (closeCode == null) closeCode = code
        }

        override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
            if (closeCode == null) closeCode = -1
        }

        fun send(json: String) = assertTrue(ws.send(json))

        fun message(type: String, match: (JsonObject) -> Boolean = { true }): JsonObject =
            await("$label: $type") { texts.firstOrNull { it.str("type") == type && match(it) } }

        fun clear() {
            texts.clear()
            frames.clear()
        }
    }

    // ------------------------------------------------------------------ tests

    @Test
    fun restRegistrationProfileAndInvites(): Unit = runBlocking {
        val pub = publicApi()
        val status = pub.serverStatus()
        assertEquals(PROTOCOL_VERSION, status.protocol)
        assertEquals(AudioProfile(codec = "opus", sampleRate = 48_000, channels = 1, frameMs = 20, bitrate = 32_000), status.audio)
        assertEquals(info.policyVersion, status.policyVersion)
        assertFalse(status.dsgvoEnabled)
        assertTrue(status.retentionDays > 0)
        val policy = pub.privacyPolicy()
        assertEquals(info.policyVersion, policy.version)
        assertTrue(policy.text.isNotBlank())

        // Registration with an admin invite (check-number, redeem, error codes of section 4).
        val adminCode = adminInvite("admin")
        val n1 = nextNumber()
        val check = pub.checkNumber(adminCode, n1)
        assertEquals(n1, check.callNumber)
        assertTrue(check.available)
        assertApiError(404, "invalid_code") { pub.checkNumber("ZZZZ-ZZZZ-ZZZZ", n1) }
        assertApiError(403, "policy_required") {
            pub.redeem(RedeemRequest(adminCode, "Admin", n1, "0.0-old", DeviceInfo(Platform.ANDROID, "Pixel 9")))
        }
        // Input normalization as in PROTOCOL.md 1: lower case, no dashes, O -> 0, I/L -> 1.
        val sloppy = adminCode.lowercase().replace("-", " ").replace('0', 'o').replace('1', 'l')
        val adminAcc = pub.redeem(RedeemRequest(sloppy, "  Admin  ", n1, info.policyVersion, DeviceInfo(Platform.ANDROID, "Pixel 9")))
        assertTrue(adminAcc.deviceToken.matches(Regex("^wpt_[A-Za-z0-9_-]{43}$")))
        assertEquals("Admin", adminAcc.user.displayName)
        assertEquals(n1, adminAcc.user.callNumber)
        assertEquals(Role.ADMIN, adminAcc.user.role)
        assertTrue(adminAcc.user.createdAt > 0)
        assertEquals(Platform.ANDROID, adminAcc.device.platform)
        assertEquals("Pixel 9", adminAcc.device.name)
        assertTrue(adminAcc.device.current)
        assertApiError(410, "code_used") {
            pub.redeem(RedeemRequest(adminCode, "Again", nextNumber(), info.policyVersion, DeviceInfo(Platform.IOS, "iPhone")))
        }

        val adminApi = api(adminAcc.deviceToken)
        val me = adminApi.me()
        assertEquals(adminAcc.user, me.user)
        assertTrue(me.policy.accepted)
        assertEquals(info.policyVersion, me.policy.version)
        assertEquals(status.audio, me.audio)
        assertEquals("Admina", adminApi.updateMe(displayName = "Admina").displayName)
        assertEquals(PolicyAcceptResult(info.policyVersion, true), adminApi.acceptPolicy(info.policyVersion))
        assertApiError(400, "bad_request") { adminApi.acceptPolicy("0.0-old") }

        // Invites (section 7): rank rule, list fields, revoke.
        val invite = adminApi.createInvite(Role.USER, expiresInHours = 2, note = "interop")
        assertEquals(Role.USER, invite.role)
        assertEquals("interop", invite.note)
        assertEquals(2 * 3_600_000L, invite.expiresAt - invite.createdAt)
        assertEquals(invite.code, InviteCode.normalizeForDisplay(invite.code))
        assertFalse(pub.checkNumber(invite.code, n1).available)
        val taken = assertApiError(409, "number_taken") {
            pub.redeem(RedeemRequest(invite.code, "Ulf", n1, info.policyVersion, DeviceInfo(Platform.IOS, "iPhone")))
        }
        assertTrue(taken.isNumberTaken)
        val n2 = nextNumber()
        val userAcc = pub.redeem(RedeemRequest(invite.code, "Ulf", n2, info.policyVersion, DeviceInfo(Platform.IOS, "iPhone")))
        assertEquals(Role.USER, userAcc.user.role)
        assertEquals(Platform.IOS, userAcc.device.platform)
        val now = System.currentTimeMillis()
        val used = adminApi.invites().first { it.id == invite.id }
        assertEquals(InviteSummary.Status.USED, used.status(now))
        assertEquals("Ulf", used.usedByName)
        assertEquals("Admina", used.createdByName)
        assertNotNull(used.usedAt)
        assertNull(used.revokedAt)
        val moderatorInvite = adminApi.createInvite(Role.MODERATOR)
        assertEquals(72 * 3_600_000L, moderatorInvite.expiresAt - moderatorInvite.createdAt)
        assertNull(moderatorInvite.note)
        assertTrue(adminApi.revokeInvite(moderatorInvite.id))
        assertEquals(InviteSummary.Status.REVOKED, adminApi.invites().first { it.id == moderatorInvite.id }.status(now))
        assertApiError(404, "invalid_code") {
            pub.checkNumber(moderatorInvite.code, nextNumber())
        }
        assertApiError(404, "not_found") { adminApi.revokeInvite("00000000-0000-0000-0000-000000000000") }

        val userApi = api(userAcc.deviceToken)
        assertApiError(403, "forbidden") { userApi.createInvite(Role.USER) }
        assertApiError(403, "forbidden") { userApi.invites() }
        assertApiError(409, "number_taken") { userApi.updateMe(callNumber = n1) }
        val n3 = nextNumber()
        assertEquals(n3, userApi.updateMe(callNumber = n3).callNumber)
        assertApiError(400, "bad_request") { userApi.updateMe(callNumber = 1000) }

        // Directory and devices (section 6).
        val entry = userApi.directory(n1)
        assertEquals(n1, entry.callNumber)
        assertEquals("Admina", entry.displayName)
        assertFalse(entry.online)
        assertApiError(404, "not_found") { userApi.directory(999) }
        val devices = adminApi.devices()
        assertEquals(1, devices.size)
        assertTrue(devices.single().current)
        assertEquals(adminAcc.device.id, devices.single().id)
        assertTrue(devices.single().lastUsedAt >= devices.single().createdAt)

        // Account deletion: the token is gone afterwards.
        assertTrue(userApi.deleteAccount())
        assertApiError(401, "unauthorized") { userApi.me() }
    }

    @Test
    fun watchEnrollmentAndPairing(): Unit = runBlocking {
        val pub = publicApi()
        val phone = register("Pia")
        val phoneApi = api(phone.deviceToken)

        // 5.1 enroll code
        val code = phoneApi.createEnrollCode()
        assertTrue(code.enrollCode.matches(Regex("^[A-Za-z0-9_-]{43}$")))
        assertTrue(code.expiresAt > System.currentTimeMillis())
        val watch = pub.enroll(code.enrollCode, DeviceInfo(Platform.WEAROS, "Galaxy Watch"))
        assertEquals(phone.user.id, watch.user.id)
        assertEquals(Platform.WEAROS, watch.device.platform)
        assertEquals("Galaxy Watch", watch.device.name)
        assertNotEquals(phone.deviceToken, watch.deviceToken)
        assertApiError(410, "code_used") { pub.enroll(code.enrollCode, DeviceInfo(Platform.WEAROS, "Galaxy Watch")) }
        assertApiError(404, "invalid_code") { pub.enroll("A".repeat(43), DeviceInfo(Platform.WEAROS, "Galaxy Watch")) }
        assertEquals(phone.user.callNumber, api(watch.deviceToken).me().user.callNumber)

        // 5.2 pairing code
        val start = pub.startPairing(DeviceInfo(Platform.WATCHOS, "Apple Watch"))
        assertTrue(start.code.matches(Regex("^[0-9]{6}$")))
        assertEquals(2_000L, start.pollIntervalMs)
        assertTrue(start.expiresAt > System.currentTimeMillis())
        assertEquals(PairingStatus.PENDING, pub.pollPairing(start.pairingId).status)
        val wrong = ((start.code.toInt() + 1) % 1_000_000).toString().padStart(6, '0')
        assertApiError(404, "invalid_code") { phoneApi.confirmPairing(wrong) }
        assertEquals(PairedDevice(Platform.WATCHOS, "Apple Watch"), phoneApi.confirmPairing(start.code).device)
        val approved = pub.pollPairing(start.pairingId)
        assertEquals(PairingStatus.APPROVED, approved.status)
        val paired = requireNotNull(approved.authResult())
        assertEquals(phone.user.id, paired.user.id)
        assertEquals(Platform.WATCHOS, paired.device.platform)
        // Exactly once; afterwards the pairing is gone.
        assertEquals(PairingStatus.EXPIRED, pub.pollPairing(start.pairingId).status)

        val devices = phoneApi.devices()
        assertEquals(setOf(phone.device.id, watch.device.id, paired.device.id), devices.map { it.id }.toSet())
        assertEquals(listOf(phone.device.id), devices.filter { it.current }.map { it.id })

        assertTrue(phoneApi.revokeDevice(paired.device.id))
        assertApiError(401, "unauthorized") { api(paired.deviceToken).me() }
        assertApiError(404, "not_found") { phoneApi.revokeDevice(paired.device.id) }
    }

    @Test
    fun radioGroupPrivateKeysAndKicks() {
        val a: AuthResult
        val aw: AuthResult
        val b: AuthResult
        val bw: AuthResult
        val c: AuthResult
        val d: AuthResult
        runBlocking {
            a = register("Anna")
            aw = enrollWatch(a, "Anna Watch")
            b = register("Ben")
            bw = enrollWatch(b, "Ben Watch")
            c = register("Cleo")
            d = register("Dora")
        }
        val na = a.user.callNumber
        val nb = b.user.callNumber
        val group = 512

        val ra = Radio(aw.deviceToken, "A")
        val rb = Radio(bw.deviceToken, "B")
        val rc = Radio(c.deviceToken, "C")
        for (r in listOf(ra, rb, rc)) {
            r.client.join(group)
            r.client.start()
        }
        val connected = ra.connected()
        assertEquals(a.user.id, connected.user.id)
        assertEquals(AudioProfile(), connected.audio)
        listOf(ra, rb, rc).forEach { it.joined(group) }

        // Raw probe: auth_ok and joined as specified in PROTOCOL.md 9.1/9.3.
        val probe = RawPeer(d.deviceToken, "probe")
        val authOk = probe.message("auth_ok")
        assertTrue(authOk.str("sessionId").isNotEmpty())
        assertEquals(d.user.callNumber, authOk.obj("user").num("callNumber"))
        assertEquals(15_000, authOk.num("heartbeatMs"))
        assertEquals("opus", authOk.obj("audio").str("codec"))
        probe.send("""{"type":"join","group":$group}""")
        val joined = probe.message("joined")
        assertEquals(4, joined.num("listeners"))
        val key0 = Base64.getDecoder().decode(joined.str("key"))
        assertEquals(32, key0.size)
        val keyId0 = joined.num("keyId")
        await("A sees 4 listeners") { ra.client.groups.value[group]?.takeIf { it.listeners == 4 } }
        probe.send("""{"type":"ping"}""")
        assertTrue(probe.message("pong").getValue("t").jsonPrimitive.long > 0)

        runBlocking { assertTrue(api(b.deviceToken).directory(na).online) }

        // --- Group transmission A -> B, C, probe
        assertEquals(TxStartResult.STARTED, ra.client.startTx(Target.group(group)))
        val ack = ra.event<RadioEvent.TxAck>("tx_ack")
        assertEquals(Target.group(group), ack.target)
        assertEquals(3, ack.listeners)
        val fromA = Peer(na, "Anna")
        for (r in listOf(rb, rc)) {
            r.event<RadioEvent.RxStart>("rx_start") { it.kind == TargetKind.GROUP && it.group == group && it.from == fromA }
        }
        val rxStart = probe.message("rx_start")
        assertEquals("group", rxStart.str("kind"))
        assertEquals(group, rxStart.num("group"))
        assertEquals(na, rxStart.obj("from").num("number"))
        assertEquals("Anna", rxStart.obj("from").str("name"))
        val packets = (0 until 5).map { opusPacket(it) }
        packets.forEach { assertTrue(ra.client.sendAudio(it)) }
        val groupStream = StreamKey(FrameKind.GROUP, group, na)
        for (r in listOf(rb, rc)) {
            val got = r.audioFrom(groupStream, packets.size)
            assertEquals((0L until packets.size).toList(), got.map { it.second })
            got.forEachIndexed { i, (_, _, opus) -> assertArrayEquals(packets[i], opus) }
        }
        // Server -> client header: channel = group, sender = sender number, AAD bytes unchanged.
        val raw = await("probe frames") { probe.frames.takeIf { it.size >= packets.size }?.toList() }
        raw.forEachIndexed { i, bytes ->
            assertEquals(1, bytes[0].toInt())
            val frame = requireNotNull(FrameCodec.decode(bytes))
            assertEquals(FrameKind.GROUP, frame.header.kind)
            assertEquals(group, frame.header.channel)
            assertEquals(na, frame.header.sender)
            assertEquals(keyId0, frame.header.keyId)
            assertEquals(0, frame.header.flags)
            assertEquals(i.toLong(), frame.header.seq)
            assertArrayEquals(packets[i], crypto.open(key0, frame))
        }
        ra.client.stopTx()
        rb.event<RadioEvent.RxStop>("rx_stop") { it.kind == TargetKind.GROUP && it.group == group && it.from == fromA }
        assertEquals(group, probe.message("rx_stop").num("group"))
        // KRT parity: listeners after every rx_stop.
        assertEquals(4, probe.message("listeners") { it.num("group") == group }.num("count"))
        assertTrue("no echo to the sender", ra.audio.isEmpty())

        // --- Server-side mute (KRT parity)
        rc.client.setMuted(group, true)
        await("C muted") { rc.client.groups.value[group]?.takeIf { it.muted } }
        listOf(ra, rb, rc).forEach { it.clear() }
        assertEquals(TxStartResult.STARTED, ra.client.startTx(Target.group(group)))
        assertTrue(ra.client.sendAudio(opusPacket(9)))
        assertEquals(2, ra.event<RadioEvent.TxAck>("tx_ack while C muted").listeners)
        rb.audioFrom(groupStream, 1)
        ra.client.stopTx()
        rb.event<RadioEvent.RxStop>("rx_stop while C muted")
        Thread.sleep(300)
        assertTrue("muted session receives nothing", rc.events.none { it is RadioEvent.RxStart } && rc.audio.isEmpty())
        rc.client.setMuted(group, false)
        await("C unmuted") { rc.client.groups.value[group]?.takeIf { !it.muted } }

        // --- Private call A -> B (call_open, call_ready to both sides, frames with channel = sender)
        listOf(ra, rb, rc).forEach { it.clear() }
        probe.clear()
        assertEquals(TxStartResult.NO_CHANNEL, ra.client.startTx(Target.call(nb)))
        ra.client.openCall(nb)
        val callA = await("A call ready") { ra.client.calls.value[nb]?.takeIf { it.ready && it.outgoing } }
        assertEquals("Ben", callA.name)
        assertTrue(callA.online)
        val incoming = rb.event<RadioEvent.IncomingCall>("incoming call_ready") { it.number == na }
        assertEquals("Anna", incoming.name)
        assertTrue(incoming.online)
        assertTrue(rb.client.calls.value[na]!!.ready)
        assertEquals(TxStartResult.STARTED, ra.client.startTx(Target.call(nb)))
        assertEquals(1, ra.event<RadioEvent.TxAck>("private tx_ack").listeners)
        rb.event<RadioEvent.RxStart>("private rx_start") { it.kind == TargetKind.PRIVATE && it.group == null && it.from == fromA }
        val privatePackets = (20 until 23).map { opusPacket(it) }
        privatePackets.forEach { assertTrue(ra.client.sendAudio(it)) }
        val got = rb.audioFrom(StreamKey(FrameKind.PRIVATE, na, na), privatePackets.size)
        got.forEachIndexed { i, (_, seq, opus) ->
            assertEquals(i.toLong(), seq)
            assertArrayEquals(privatePackets[i], opus)
        }
        ra.client.stopTx()
        rb.event<RadioEvent.RxStop>("private rx_stop") { it.kind == TargetKind.PRIVATE && it.from == fromA }
        Thread.sleep(200)
        assertTrue("private audio only to the callee", rc.audio.isEmpty() && probe.frames.isEmpty())

        // Reply B -> A needs B's own call_open.
        assertEquals(TxStartResult.NO_CHANNEL, rb.client.startTx(Target.call(na)))
        rb.client.openCall(na)
        await("B call ready") { rb.client.calls.value[na]?.takeIf { it.ready && it.outgoing } }
        assertEquals(TxStartResult.STARTED, rb.client.startTx(Target.call(na)))
        assertTrue(rb.client.sendAudio(opusPacket(30)))
        val reply = ra.audioFrom(StreamKey(FrameKind.PRIVATE, nb, nb), 1).single()
        assertArrayEquals(opusPacket(30), reply.third)
        rb.client.stopTx()

        // --- Error messages (PROTOCOL.md 9.3)
        ra.client.openCall(na)
        val self = ra.event<RadioEvent.ServerError>("error self") { it.op == "call_open" && it.number == na }
        assertEquals("self", self.reason)
        ra.client.openCall(999)
        assertEquals("unknown_number", ra.event<RadioEvent.ServerError>("error unknown_number") { it.number == 999 }.reason)
        await("failed calls dropped") { ra.client.calls.value.takeIf { na !in it && 999 !in it } }
        probe.send("""{"type":"tx_start","target":{"kind":"group","group":777}}""")
        val notJoined = probe.message("error") { it.str("reason") == "not_joined" }
        assertEquals("tx_start", notJoined.str("op"))
        assertEquals(777, notJoined.num("group"))
        probe.send("not json")
        val bad = probe.message("error") { it.str("reason") == "bad_message" }
        assertEquals(JsonNull, bad["op"])
        probe.send("""{"type":"call_close","number":$na}""")
        assertEquals("no_call", probe.message("error") { it.str("op") == "call_close" }.str("reason"))
        // call_close -> call_closed; the key stays (the peer may still call us), the channel is no longer ours.
        ra.client.closeCall(nb)
        await("A call closed") { ra.client.calls.value[nb]?.takeIf { !it.outgoing } }
        assertEquals(TxStartResult.NO_CHANNEL, ra.client.startTx(Target.call(nb)))

        // --- Revoke B's watch: kicked(revoked), remaining members get a new group key (group_key)
        probe.clear()
        listOf(ra, rc).forEach { it.clear() }
        runBlocking { assertTrue(api(b.deviceToken).revokeDevice(bw.device.id)) }
        assertEquals(StopReason.Kicked("revoked"), rb.stopped())
        val groupKey = probe.message("group_key")
        assertEquals(group, groupKey.num("group"))
        val keyId1 = groupKey.num("keyId")
        assertEquals((keyId0 + 1) and 0xFF, keyId1)
        val key1 = Base64.getDecoder().decode(groupKey.str("key"))
        assertEquals(group, probe.message("listeners") { it.num("count") == 3 }.num("group"))
        Thread.sleep(200) // let A process its group_key as well (sent right after the probe's)
        assertEquals(TxStartResult.STARTED, ra.client.startTx(Target.group(group)))
        assertTrue(ra.client.sendAudio(opusPacket(40)))
        val rotated = requireNotNull(FrameCodec.decode(await("frame after rotation") { probe.frames.firstOrNull() }))
        assertEquals("sender uses the rotated key", keyId1, rotated.header.keyId)
        assertArrayEquals(opusPacket(40), crypto.open(key1, rotated))
        assertArrayEquals(opusPacket(40), rc.audioFrom(groupStream, 1).single().third)
        ra.client.stopTx()

        // --- Same device connects again: the old session gets kicked(replaced) + close 4009
        val duplicate = RawPeer(aw.deviceToken, "duplicate")
        duplicate.message("auth_ok")
        // A reconnects (one replacement is not fatal) and thereby replaces the duplicate.
        assertEquals("replaced", duplicate.message("kicked").str("reason"))
        await("duplicate closed 4009") { duplicate.closeCode?.takeIf { it == 4009 } }
        ra.connected()
        ra.joined(group)

        // --- Ban (admin API): kicked(banned); a new session gets auth_error(banned)
        val ban = admin("POST", "/admin/ban", """{"userId":"${c.user.id}","reason":"interop"}""")
        assertTrue(ban.getValue("banned").jsonPrimitive.boolean)
        assertEquals(StopReason.Kicked("banned"), rc.stopped())
        runBlocking { assertApiError(403, "banned") { api(c.deviceToken).me() } }
        assertEquals(StopReason.AuthFailed("banned"), Radio(c.deviceToken, "C2").also { it.client.start() }.stopped())

        // --- Account deletion: kicked(deleted)
        runBlocking { assertTrue(api(a.deviceToken).deleteAccount()) }
        assertEquals(StopReason.Kicked("deleted"), ra.stopped())
    }

    @Test
    fun radioAuthErrors() {
        val e: AuthResult
        val watches: List<AuthResult>
        runBlocking {
            e = register("Emil")
            watches = (1..3).map { enrollWatch(e, "Watch $it") }
        }
        val bogus = Radio("wpt_" + "A".repeat(43), "bogus")
        bogus.client.start()
        assertEquals(StopReason.AuthFailed("invalid_token"), bogus.stopped())

        val future = Radio(e.deviceToken, "protocol 2", protocol = 2)
        future.client.start()
        assertEquals(StopReason.AuthFailed("protocol_unsupported"), future.stopped())

        // Max. 3 sessions per user: the 4th gets auth_error(too_many_sessions) and keeps retrying.
        val first = listOf(Radio(e.deviceToken, "E phone"), Radio(watches[0].deviceToken, "E w1"), Radio(watches[1].deviceToken, "E w2"))
        first.forEach { it.client.start() }
        first.forEach { it.connected() }
        val fourth = Radio(watches[2].deviceToken, "E w3")
        fourth.client.start()
        val retry = await("too_many_sessions") { fourth.client.state.value as? RadioState.Reconnecting }
        assertEquals("too_many_sessions", retry.reason)
        // A session ends: the 4th gets in on its next attempt.
        first[0].client.stop()
        fourth.connected()
    }

    @Test
    fun policyRequired() {
        val u: AuthResult
        val w: AuthResult
        runBlocking {
            u = register("Paula")
            w = enrollWatch(u, "Paula Watch")
        }
        val original = info.policyVersion
        info.envFile.writeText("POLICY_VERSION=2.0-interop\n")
        try {
            assertEquals("2.0-interop", admin("POST", "/admin/reload").str("policyVersion"))
            runBlocking {
                assertEquals("2.0-interop", publicApi().serverStatus().policyVersion)
                val me = api(u.deviceToken).me()
                assertFalse(me.policy.accepted)
                assertEquals("2.0-interop", me.policy.version)
                assertApiError(403, "policy_required") { api(u.deviceToken).devices() }
                assertApiError(403, "policy_required") { api(w.deviceToken).createEnrollCode() }
            }
            val blocked = Radio(w.deviceToken, "policy")
            blocked.client.start()
            assertEquals(StopReason.AuthFailed("policy_required"), blocked.stopped())

            runBlocking {
                assertApiError(400, "bad_request") { api(u.deviceToken).acceptPolicy(original) }
                assertTrue(api(u.deviceToken).acceptPolicy("2.0-interop").accepted)
                assertEquals(2, api(u.deviceToken).devices().size)
            }
            val ok = Radio(w.deviceToken, "accepted")
            ok.client.start()
            ok.connected()
        } finally {
            info.envFile.writeText("POLICY_VERSION=$original\n")
            admin("POST", "/admin/reload")
        }
    }
}
