package com.example.watchptt.core

import com.example.watchptt.core.api.ApiClient
import com.example.watchptt.core.api.ApiException
import com.example.watchptt.core.protocol.DeviceInfo
import com.example.watchptt.core.protocol.Platform
import com.example.watchptt.core.protocol.RedeemRequest
import com.example.watchptt.core.protocol.Role
import kotlinx.coroutines.runBlocking
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import okhttp3.OkHttpClient
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test

class ApiClientTest {
    private val server = MockWebServer()
    private lateinit var api: ApiClient
    private var token: String? = "wpt_token"

    @Before
    fun setUp() {
        server.start()
        api = ApiClient(server.url("/").toString().trimEnd('/'), OkHttpClient(), "WatchPTT-test", { token })
    }

    @After
    fun tearDown() {
        server.close()
    }

    private fun ok(data: String) = MockResponse.Builder().code(200).addHeader("Content-Type", "application/json").body("""{"ok":true,"data":$data}""").build()

    private fun err(code: Int, error: String, message: String? = null) = MockResponse.Builder().code(code)
        .body("""{"ok":false,"error":"$error"${message?.let { ",\"message\":\"$it\"" } ?: ""}}""").build()

    @Test
    fun redeemSendsBodyWithoutAuth() = runBlocking {
        server.enqueue(ok("""{"deviceToken":"wpt_new","device":{"id":"d1","platform":"android","name":"Pixel","createdAt":1,"lastUsedAt":1,"current":true},"user":{"id":"u1","displayName":"Anna","callNumber":123,"role":"user","createdAt":1}}"""))
        val result = api.redeem(RedeemRequest("ABCD-1234-WXYZ", "Anna", 123, "1.0", DeviceInfo(Platform.ANDROID, "Pixel")))
        assertEquals("wpt_new", result.deviceToken)
        val req = server.takeRequest()
        assertEquals("POST", req.method)
        assertEquals("/v1/auth/redeem", req.url.encodedPath)
        assertNull(req.headers["Authorization"])
        assertNull(req.headers["Origin"])
        assertTrue(req.body!!.utf8().contains("\"callNumber\":123"))
    }

    @Test
    fun authenticatedCallsSendBearerToken() = runBlocking {
        server.enqueue(ok("""{"devices":[{"id":"d1","platform":"wearos","name":"Watch","createdAt":1,"lastUsedAt":2,"current":false}]}"""))
        server.enqueue(ok("""{"revoked":true}"""))
        server.enqueue(ok("""{"user":{"id":"u1","displayName":"Neu","callNumber":124,"role":"user","createdAt":1}}"""))
        server.enqueue(ok("""{"callNumber":124,"displayName":"Neu","online":true}"""))
        val devices = api.devices()
        assertEquals(Platform.WEAROS, devices.single().platform)
        assertTrue(api.revokeDevice("d1"))
        assertEquals(124, api.updateMe(callNumber = 124).callNumber)
        assertTrue(api.directory(124).online)

        val r1 = server.takeRequest()
        assertEquals("GET", r1.method)
        assertEquals("/v1/me/devices", r1.url.encodedPath)
        assertEquals("Bearer wpt_token", r1.headers["Authorization"])
        val r2 = server.takeRequest()
        assertEquals("DELETE", r2.method)
        assertEquals("/v1/me/devices/d1", r2.url.encodedPath)
        val r3 = server.takeRequest()
        assertEquals("PATCH", r3.method)
        assertEquals("""{"callNumber":124}""", r3.body!!.utf8())
        assertEquals("/v1/directory/124", server.takeRequest().url.encodedPath)
    }

    @Test
    fun invitesAndPairing() = runBlocking {
        server.enqueue(ok("""{"invite":{"id":"i1","code":"ABCD-1234-WXYZ","role":"moderator","createdAt":1,"expiresAt":2,"note":"x"}}"""))
        server.enqueue(ok("""{"invites":[{"id":"i1","role":"moderator","note":null,"createdAt":1,"expiresAt":2,"usedAt":null,"usedByName":null,"revokedAt":null,"createdByName":"Anna"}]}"""))
        server.enqueue(ok("""{"device":{"platform":"wearos","name":"Galaxy Watch"}}"""))
        server.enqueue(ok("""{"pairingId":"pid","code":"482913","expiresAt":5,"pollIntervalMs":2000}"""))
        server.enqueue(ok("""{"status":"expired"}"""))
        assertEquals("ABCD-1234-WXYZ", api.createInvite(Role.MODERATOR, 24, "x").code)
        assertEquals("Anna", api.invites().single().createdByName)
        assertEquals("Galaxy Watch", api.confirmPairing("482913").device.name)
        assertEquals("482913", api.startPairing(DeviceInfo(Platform.WEAROS, "Galaxy Watch")).code)
        assertEquals("expired", api.pollPairing("pid").status.name.lowercase())
        assertEquals("""{"role":"moderator","expiresInHours":24,"note":"x"}""", server.takeRequest().body!!.utf8())
        server.takeRequest()
        assertEquals("""{"code":"482913"}""", server.takeRequest().body!!.utf8())
        val start = server.takeRequest()
        assertNull(start.headers["Authorization"])
        assertEquals("""{"device":{"platform":"wearos","name":"Galaxy Watch"}}""", start.body!!.utf8())
    }

    @Test
    fun errorsAreMapped() = runBlocking {
        server.enqueue(err(409, "number_taken"))
        server.enqueue(err(404, "invalid_code"))
        server.enqueue(err(401, "unauthorized"))
        try {
            api.checkNumber("ABCD-1234-WXYZ", 123)
            fail()
        } catch (e: ApiException) {
            assertTrue(e.isNumberTaken)
        }
        try {
            api.enroll("x", DeviceInfo(Platform.WEAROS, "W"))
            fail()
        } catch (e: ApiException) {
            assertEquals("invalid_code", e.code)
            assertEquals(404, e.httpStatus)
        }
        try {
            api.me()
            fail()
        } catch (e: ApiException) {
            assertTrue(e.isUnauthorized)
        }
        token = null
        try {
            api.me()
            fail()
        } catch (e: ApiException) {
            assertTrue(e.isUnauthorized)
        }
        assertEquals(3, server.requestCount)
    }
}
