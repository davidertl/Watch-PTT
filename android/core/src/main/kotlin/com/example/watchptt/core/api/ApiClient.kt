package com.example.watchptt.core.api

import com.example.watchptt.core.protocol.AuthResult
import com.example.watchptt.core.protocol.CheckNumberRequest
import com.example.watchptt.core.protocol.CheckNumberResult
import com.example.watchptt.core.protocol.CreateInviteRequest
import com.example.watchptt.core.protocol.CreatedInvite
import com.example.watchptt.core.protocol.CreatedInviteEnvelope
import com.example.watchptt.core.protocol.DeletedResult
import com.example.watchptt.core.protocol.Device
import com.example.watchptt.core.protocol.DeviceInfo
import com.example.watchptt.core.protocol.DevicesResult
import com.example.watchptt.core.protocol.DirectoryEntry
import com.example.watchptt.core.protocol.EnrollCode
import com.example.watchptt.core.protocol.EnrollRequest
import com.example.watchptt.core.protocol.InviteSummary
import com.example.watchptt.core.protocol.InvitesResult
import com.example.watchptt.core.protocol.Me
import com.example.watchptt.core.protocol.PairingConfirmRequest
import com.example.watchptt.core.protocol.PairingConfirmResult
import com.example.watchptt.core.protocol.PairingPoll
import com.example.watchptt.core.protocol.PairingPollRequest
import com.example.watchptt.core.protocol.PairingStart
import com.example.watchptt.core.protocol.PairingStartRequest
import com.example.watchptt.core.protocol.PolicyAcceptRequest
import com.example.watchptt.core.protocol.PolicyAcceptResult
import com.example.watchptt.core.protocol.PrivacyPolicy
import com.example.watchptt.core.protocol.RedeemRequest
import com.example.watchptt.core.protocol.RevokedResult
import com.example.watchptt.core.protocol.Role
import com.example.watchptt.core.protocol.ServerStatus
import com.example.watchptt.core.protocol.UpdateMeRequest
import com.example.watchptt.core.protocol.User
import com.example.watchptt.core.protocol.UserEnvelope
import com.example.watchptt.core.protocol.WatchPttJson
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerializationException
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import okhttp3.Call
import okhttp3.Callback
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.IOException
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * REST error returned by the server (`{ "ok": false, "error": "<code>", "message": "..." }`) or a
 * response that could not be interpreted.
 */
class ApiException(
    val httpStatus: Int,
    val code: String,
    val serverMessage: String? = null,
) : IOException("HTTP $httpStatus: $code${serverMessage?.let { " ($it)" } ?: ""}") {

    /** Number already assigned (`number_taken`, or `conflict` with message `number_taken`). */
    val isNumberTaken: Boolean
        get() = code == ApiErrors.NUMBER_TAKEN || (code == ApiErrors.CONFLICT && serverMessage == ApiErrors.NUMBER_TAKEN)

    val isUnauthorized: Boolean get() = code == ApiErrors.UNAUTHORIZED || httpStatus == 401
}

/** Error codes from PROTOCOL.md sections 2-7. */
object ApiErrors {
    const val BAD_REQUEST = "bad_request"
    const val UNAUTHORIZED = "unauthorized"
    const val BANNED = "banned"
    const val FORBIDDEN = "forbidden"
    const val POLICY_REQUIRED = "policy_required"
    const val NOT_FOUND = "not_found"
    const val CONFLICT = "conflict"
    const val RATE_LIMITED = "rate_limited"
    const val HTTPS_REQUIRED = "https_required"
    const val SERVER_ERROR = "server_error"
    const val INVALID_CODE = "invalid_code"
    const val CODE_EXPIRED = "code_expired"
    const val CODE_USED = "code_used"
    const val NUMBER_TAKEN = "number_taken"

    /** Used when the response was not a valid envelope. */
    const val BAD_RESPONSE = "bad_response"
}

/**
 * Client for the Watch-PTT REST API (PROTOCOL.md sections 3-7). All calls are main-safe suspend
 * functions (network I/O runs on OkHttp's dispatcher threads).
 *
 * @param baseUrl normalized server base URL, e.g. `https://ptt.example.com`
 * @param tokenProvider returns the device token for authenticated calls
 */
class ApiClient(
    baseUrl: String,
    private val httpClient: OkHttpClient,
    private val userAgent: String,
    private val tokenProvider: () -> String? = { null },
) {
    private val base: HttpUrl = baseUrl.toHttpUrl()

    // ---- Public (section 3) ----

    suspend fun serverStatus(): ServerStatus = get(ServerStatus.serializer(), auth = false, "server-status")

    suspend fun privacyPolicy(): PrivacyPolicy = get(PrivacyPolicy.serializer(), auth = false, "privacy-policy")

    // ---- Registration (section 4) ----

    suspend fun checkNumber(code: String, callNumber: Int): CheckNumberResult =
        post(CheckNumberResult.serializer(), auth = false, body = encode(CheckNumberRequest(code, callNumber)), "v1", "auth", "check-number")

    suspend fun redeem(request: RedeemRequest): AuthResult =
        post(AuthResult.serializer(), auth = false, body = encode(request), "v1", "auth", "redeem")

    suspend fun acceptPolicy(policyVersion: String): PolicyAcceptResult =
        post(PolicyAcceptResult.serializer(), auth = true, body = encode(PolicyAcceptRequest(policyVersion)), "v1", "auth", "policy")

    // ---- Watch enrolment (section 5) ----

    suspend fun createEnrollCode(): EnrollCode =
        post(EnrollCode.serializer(), auth = true, body = EMPTY_JSON, "v1", "devices", "enroll-code")

    suspend fun enroll(enrollCode: String, device: DeviceInfo): AuthResult =
        post(AuthResult.serializer(), auth = false, body = encode(EnrollRequest(enrollCode, device)), "v1", "devices", "enroll")

    suspend fun startPairing(device: DeviceInfo): PairingStart =
        post(PairingStart.serializer(), auth = false, body = encode(PairingStartRequest(device)), "v1", "pairing", "start")

    suspend fun confirmPairing(code: String): PairingConfirmResult =
        post(PairingConfirmResult.serializer(), auth = true, body = encode(PairingConfirmRequest(code)), "v1", "pairing", "confirm")

    suspend fun pollPairing(pairingId: String): PairingPoll =
        post(PairingPoll.serializer(), auth = false, body = encode(PairingPollRequest(pairingId)), "v1", "pairing", "poll")

    // ---- Profile, devices, directory (section 6) ----

    suspend fun me(): Me = get(Me.serializer(), auth = true, "v1", "me")

    suspend fun updateMe(displayName: String? = null, callNumber: Int? = null): User =
        request(UserEnvelope.serializer(), "PATCH", auth = true, body = encode(UpdateMeRequest(displayName, callNumber)), "v1", "me").user

    suspend fun deleteAccount(): Boolean =
        request(DeletedResult.serializer(), "DELETE", auth = true, body = null, "v1", "me").deleted

    suspend fun devices(): List<Device> = get(DevicesResult.serializer(), auth = true, "v1", "me", "devices").devices

    suspend fun revokeDevice(id: String): Boolean =
        request(RevokedResult.serializer(), "DELETE", auth = true, body = null, "v1", "me", "devices", id).revoked

    suspend fun directory(number: Int): DirectoryEntry =
        get(DirectoryEntry.serializer(), auth = true, "v1", "directory", number.toString())

    // ---- Invites (section 7) ----

    suspend fun createInvite(role: Role, expiresInHours: Int? = null, note: String? = null): CreatedInvite =
        post(
            CreatedInviteEnvelope.serializer(),
            auth = true,
            body = encode(CreateInviteRequest(role, expiresInHours, note?.takeIf { it.isNotBlank() })),
            "v1", "invites",
        ).invite

    suspend fun invites(): List<InviteSummary> = get(InvitesResult.serializer(), auth = true, "v1", "invites").invites

    suspend fun revokeInvite(id: String): Boolean =
        request(RevokedResult.serializer(), "DELETE", auth = true, body = null, "v1", "invites", id).revoked

    // ---- Plumbing ----

    private inline fun <reified T> encode(value: T): String = WatchPttJson.encodeToString(value)

    private suspend fun <T> get(serializer: KSerializer<T>, auth: Boolean, vararg path: String): T =
        request(serializer, "GET", auth, null, *path)

    private suspend fun <T> post(serializer: KSerializer<T>, auth: Boolean, body: String, vararg path: String): T =
        request(serializer, "POST", auth, body, *path)

    private suspend fun <T> request(
        serializer: KSerializer<T>,
        method: String,
        auth: Boolean,
        body: String?,
        vararg path: String,
    ): T {
        val url = base.newBuilder().apply { path.forEach { addPathSegment(it) } }.build()
        val builder = Request.Builder()
            .url(url)
            .header("Accept", "application/json")
            .header("User-Agent", userAgent)
        if (auth) {
            val token = tokenProvider() ?: throw ApiException(401, ApiErrors.UNAUTHORIZED, "no device token")
            builder.header("Authorization", "Bearer $token")
        }
        val requestBody = body?.toRequestBody(JSON_MEDIA_TYPE)
        builder.method(method, requestBody)
        val (status, text) = httpClient.newCall(builder.build()).await()
        return parseEnvelope(status, text, serializer)
    }

    companion object {
        private val JSON_MEDIA_TYPE = "application/json; charset=utf-8".toMediaType()
        private const val EMPTY_JSON = "{}"

        /** Parses `{ ok, data }` / `{ ok: false, error, message }`. Visible for tests. */
        fun <T> parseEnvelope(status: Int, text: String, serializer: KSerializer<T>): T {
            val obj: JsonObject = try {
                WatchPttJson.parseToJsonElement(text).jsonObject
            } catch (e: SerializationException) {
                throw ApiException(status, if (status >= 500) ApiErrors.SERVER_ERROR else ApiErrors.BAD_RESPONSE)
            } catch (e: IllegalArgumentException) {
                throw ApiException(status, if (status >= 500) ApiErrors.SERVER_ERROR else ApiErrors.BAD_RESPONSE)
            }
            val ok = (obj["ok"] as? kotlinx.serialization.json.JsonPrimitive)?.booleanOrNull ?: false
            if (!ok || status !in 200..299) {
                val code = (obj["error"] as? kotlinx.serialization.json.JsonPrimitive)?.contentOrNull
                    ?: if (status >= 500) ApiErrors.SERVER_ERROR else ApiErrors.BAD_RESPONSE
                val message = (obj["message"] as? kotlinx.serialization.json.JsonPrimitive)?.contentOrNull
                throw ApiException(status, code, message)
            }
            val data = obj["data"] ?: JsonObject(emptyMap())
            return try {
                WatchPttJson.decodeFromJsonElement(serializer, data)
            } catch (e: SerializationException) {
                throw ApiException(status, ApiErrors.BAD_RESPONSE, e.message)
            } catch (e: IllegalArgumentException) {
                throw ApiException(status, ApiErrors.BAD_RESPONSE, e.message)
            }
        }
    }
}

/** Executes the call asynchronously and returns status code and body text. */
internal suspend fun Call.await(): Pair<Int, String> = suspendCancellableCoroutine { cont ->
    cont.invokeOnCancellation { cancel() }
    enqueue(object : Callback {
        override fun onFailure(call: Call, e: IOException) {
            if (cont.isActive) cont.resumeWithException(e)
        }

        override fun onResponse(call: Call, response: Response) {
            try {
                val result = response.use { it.code to it.body.string() }
                if (cont.isActive) cont.resume(result)
            } catch (e: IOException) {
                if (cont.isActive) cont.resumeWithException(e)
            }
        }
    })
}
