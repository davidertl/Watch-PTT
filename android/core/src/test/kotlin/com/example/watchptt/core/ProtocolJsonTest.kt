package com.example.watchptt.core

import com.example.watchptt.core.api.ApiClient
import com.example.watchptt.core.api.ApiException
import com.example.watchptt.core.protocol.AuthResult
import com.example.watchptt.core.protocol.ClientInfo
import com.example.watchptt.core.protocol.ClientMessage
import com.example.watchptt.core.protocol.CreateInviteRequest
import com.example.watchptt.core.protocol.DeviceInfo
import com.example.watchptt.core.protocol.InviteSummary
import com.example.watchptt.core.protocol.Me
import com.example.watchptt.core.protocol.PairingPoll
import com.example.watchptt.core.protocol.PairingStatus
import com.example.watchptt.core.protocol.Platform
import com.example.watchptt.core.protocol.RedeemRequest
import com.example.watchptt.core.protocol.Role
import com.example.watchptt.core.protocol.ServerMessage
import com.example.watchptt.core.protocol.ServerStatus
import com.example.watchptt.core.protocol.Target
import com.example.watchptt.core.protocol.TargetKind
import com.example.watchptt.core.protocol.UpdateMeRequest
import com.example.watchptt.core.protocol.WatchPttJson
import com.example.watchptt.core.protocol.toJson
import kotlinx.serialization.encodeToString
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class ProtocolJsonTest {

    @Test
    fun clientMessagesMatchProtocol() {
        assertEquals(
            """{"type":"auth","token":"wpt_x","client":{"platform":"wearos","app":"1.0.0","protocol":1}}""",
            ClientMessage.Auth("wpt_x", ClientInfo(Platform.WEAROS, "1.0.0")).toJson(),
        )
        assertEquals("""{"type":"join","group":123}""", ClientMessage.Join(123).toJson())
        assertEquals("""{"type":"leave","group":123}""", ClientMessage.Leave(123).toJson())
        assertEquals("""{"type":"mute","group":123}""", ClientMessage.Mute(123).toJson())
        assertEquals("""{"type":"unmute","group":123}""", ClientMessage.Unmute(123).toJson())
        assertEquals("""{"type":"call_open","number":456}""", ClientMessage.CallOpen(456).toJson())
        assertEquals("""{"type":"call_close","number":456}""", ClientMessage.CallClose(456).toJson())
        assertEquals(
            """{"type":"tx_start","target":{"kind":"group","group":123}}""",
            ClientMessage.TxStart(Target.group(123)).toJson(),
        )
        assertEquals(
            """{"type":"tx_stop","target":{"kind":"private","number":456}}""",
            ClientMessage.TxStop(Target.call(456)).toJson(),
        )
        assertEquals("""{"type":"ping"}""", ClientMessage.Ping.toJson())
    }

    @Test
    fun parsesServerMessages() {
        val ok = ServerMessage.parse(
            """{"type":"auth_ok","sessionId":"s1","user":{"id":"u","displayName":"Anna","callNumber":123,"role":"moderator","createdAt":1766000000000},"audio":{"codec":"opus","sampleRate":48000,"channels":1,"frameMs":20,"bitrate":24000},"heartbeatMs":15000}""",
        ) as ServerMessage.AuthOk
        assertEquals("s1", ok.sessionId)
        assertEquals(Role.MODERATOR, ok.user.role)
        assertEquals(24000, ok.audio.bitrate)
        assertEquals(960, ok.audio.frameSamples)

        val joined = ServerMessage.parse("""{"type":"joined","group":123,"key":"AAAA","keyId":3,"listeners":2}""") as ServerMessage.Joined
        assertEquals(3, joined.keyId)
        assertEquals(2, joined.listeners)

        val ready = ServerMessage.parse("""{"type":"call_ready","number":456,"name":"Ben","online":true,"key":"AAAA","keyId":0}""") as ServerMessage.CallReady
        assertTrue(ready.online)

        val ack = ServerMessage.parse("""{"type":"tx_ack","target":{"kind":"private","number":456},"listeners":1}""") as ServerMessage.TxAck
        assertEquals(Target.call(456), ack.target)

        val rx = ServerMessage.parse("""{"type":"rx_start","kind":"group","group":123,"from":{"number":456,"name":"Ben"}}""") as ServerMessage.RxStart
        assertEquals(TargetKind.GROUP, rx.kind)
        assertEquals(456, rx.from.number)

        val rxp = ServerMessage.parse("""{"type":"rx_stop","kind":"private","from":{"number":456,"name":"Ben"}}""") as ServerMessage.RxStop
        assertNull(rxp.group)

        val err = ServerMessage.parse("""{"type":"error","op":"join","reason":"too_many_groups","group":555}""") as ServerMessage.Error
        assertEquals("too_many_groups", err.reason)
        assertEquals(555, err.group)

        assertEquals(ServerMessage.Kicked("replaced"), ServerMessage.parse("""{"type":"kicked","reason":"replaced"}"""))
        assertEquals(ServerMessage.Pong(5), ServerMessage.parse("""{"type":"pong","t":5}"""))
        assertEquals(ServerMessage.Unknown("future"), ServerMessage.parse("""{"type":"future","x":1}"""))
        assertNull(ServerMessage.parse("not json"))
        assertNull(ServerMessage.parse("""{"no":"type"}"""))
        assertNull(ServerMessage.parse("""{"type":"joined","group":"x"}"""))
    }

    @Test
    fun restBodies() {
        assertEquals(
            """{"code":"ABCD-1234-WXYZ","displayName":"Anna","callNumber":123,"policyVersion":"1.0","device":{"platform":"android","name":"Pixel 9"}}""",
            WatchPttJson.encodeToString(RedeemRequest("ABCD-1234-WXYZ", "Anna", 123, "1.0", DeviceInfo(Platform.ANDROID, "Pixel 9"))),
        )
        assertEquals("""{"displayName":"Anna"}""", WatchPttJson.encodeToString(UpdateMeRequest(displayName = "Anna")))
        assertEquals("""{"callNumber":321}""", WatchPttJson.encodeToString(UpdateMeRequest(callNumber = 321)))
        assertEquals("""{"role":"user","expiresInHours":72}""", WatchPttJson.encodeToString(CreateInviteRequest(Role.USER, 72)))
    }

    @Test
    fun envelopeParsing() {
        val status = ApiClient.parseEnvelope(
            200,
            """{"ok":true,"data":{"version":"0.1.0","protocol":1,"dsgvoEnabled":true,"debugMode":false,"retentionDays":2,"policyVersion":"1.0","audio":{"codec":"opus","sampleRate":48000,"channels":1,"frameMs":20,"bitrate":32000}}}""",
            ServerStatus.serializer(),
        )
        assertEquals(1, status.protocol)
        assertEquals("1.0", status.policyVersion)

        val me = ApiClient.parseEnvelope(
            200,
            """{"ok":true,"data":{"user":{"id":"u","displayName":"A","callNumber":100,"role":"admin","createdAt":0},"policy":{"version":"1.1","accepted":false},"audio":{"codec":"opus","sampleRate":48000,"channels":1,"frameMs":20,"bitrate":32000}}}""",
            Me.serializer(),
        )
        assertFalse(me.policy.accepted)

        val auth = ApiClient.parseEnvelope(
            200,
            """{"ok":true,"data":{"deviceToken":"wpt_abc","device":{"id":"d","platform":"wearos","name":"Galaxy Watch","createdAt":0,"lastUsedAt":0,"current":true},"user":{"id":"u","displayName":"A","callNumber":100,"role":"user","createdAt":0}}}""",
            AuthResult.serializer(),
        )
        assertEquals(Platform.WEAROS, auth.device.platform)

        try {
            ApiClient.parseEnvelope(409, """{"ok":false,"error":"conflict","message":"number_taken"}""", Me.serializer())
            fail()
        } catch (e: ApiException) {
            assertTrue(e.isNumberTaken)
            assertEquals(409, e.httpStatus)
        }
        try {
            ApiClient.parseEnvelope(502, "<html>bad gateway</html>", Me.serializer())
            fail()
        } catch (e: ApiException) {
            assertEquals("server_error", e.code)
        }
    }

    @Test
    fun pairingPollAndInviteStatus() {
        val pending = ApiClient.parseEnvelope(200, """{"ok":true,"data":{"status":"pending"}}""", PairingPoll.serializer())
        assertEquals(PairingStatus.PENDING, pending.status)
        assertNull(pending.authResult())
        val approved = ApiClient.parseEnvelope(
            200,
            """{"ok":true,"data":{"status":"approved","deviceToken":"wpt_t","device":{"id":"d","platform":"wearos","name":"W"},"user":{"id":"u","displayName":"A","callNumber":101}}}""",
            PairingPoll.serializer(),
        )
        assertEquals("wpt_t", approved.authResult()?.deviceToken)

        val now = 1_000_000L
        assertEquals(InviteSummary.Status.ACTIVE, InviteSummary("i", expiresAt = now + 1).status(now))
        assertEquals(InviteSummary.Status.EXPIRED, InviteSummary("i", expiresAt = now - 1).status(now))
        assertEquals(InviteSummary.Status.USED, InviteSummary("i", expiresAt = now + 1, usedAt = 5).status(now))
        assertEquals(InviteSummary.Status.REVOKED, InviteSummary("i", expiresAt = now + 1, revokedAt = 5).status(now))
    }

    @Test
    fun unknownEnumValuesAreTolerated() {
        val dev = ApiClient.parseEnvelope(
            200,
            """{"ok":true,"data":{"devices":[{"id":"d","platform":"tizen","name":"X"}]}}""",
            com.example.watchptt.core.protocol.DevicesResult.serializer(),
        )
        assertNull(dev.devices.single().platform)
    }
}
