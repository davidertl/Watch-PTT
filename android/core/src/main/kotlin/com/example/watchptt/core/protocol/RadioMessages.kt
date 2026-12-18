package com.example.watchptt.core.protocol

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put

/** `client` object of the `auth` message (PROTOCOL.md 9.1). */
@Serializable
data class ClientInfo(
    val platform: Platform,
    val app: String,
    val protocol: Int = PROTOCOL_VERSION,
)

@Serializable
enum class TargetKind {
    @SerialName("group") GROUP,
    @SerialName("private") PRIVATE,
}

/** Transmission target: `{ "kind": "group", "group": 123 }` or `{ "kind": "private", "number": 456 }`. */
@Serializable
data class Target(
    val kind: TargetKind,
    val group: Int? = null,
    val number: Int? = null,
) {
    /** Group number or private call number. */
    val channel: Int
        get() = when (kind) {
            TargetKind.GROUP -> requireNotNull(group) { "group target without group" }
            TargetKind.PRIVATE -> requireNotNull(number) { "private target without number" }
        }

    companion object {
        fun group(group: Int): Target = Target(TargetKind.GROUP, group = group)
        fun call(number: Int): Target = Target(TargetKind.PRIVATE, number = number)
    }
}

/** Sender identity in `rx_start` / `rx_stop`. */
@Serializable
data class Peer(val number: Int, val name: String = "")

/** Control messages client -> server (PROTOCOL.md 9.1, 9.2). */
sealed interface ClientMessage {
    data class Auth(val token: String, val client: ClientInfo) : ClientMessage
    data class Join(val group: Int) : ClientMessage
    data class Leave(val group: Int) : ClientMessage
    data class Mute(val group: Int) : ClientMessage
    data class Unmute(val group: Int) : ClientMessage
    data class CallOpen(val number: Int) : ClientMessage
    data class CallClose(val number: Int) : ClientMessage
    data class TxStart(val target: Target) : ClientMessage
    data class TxStop(val target: Target) : ClientMessage
    data object Ping : ClientMessage
}

/** Encodes a client control message as compact JSON with `type` as the first key. */
fun ClientMessage.toJson(): String = toJsonObject().toString()

fun ClientMessage.toJsonObject(): JsonObject = buildJsonObject {
    when (val m = this@toJsonObject) {
        is ClientMessage.Auth -> {
            put("type", "auth")
            put("token", m.token)
            put("client", WatchPttJson.encodeToJsonElement(m.client))
        }
        is ClientMessage.Join -> { put("type", "join"); put("group", m.group) }
        is ClientMessage.Leave -> { put("type", "leave"); put("group", m.group) }
        is ClientMessage.Mute -> { put("type", "mute"); put("group", m.group) }
        is ClientMessage.Unmute -> { put("type", "unmute"); put("group", m.group) }
        is ClientMessage.CallOpen -> { put("type", "call_open"); put("number", m.number) }
        is ClientMessage.CallClose -> { put("type", "call_close"); put("number", m.number) }
        is ClientMessage.TxStart -> { put("type", "tx_start"); put("target", WatchPttJson.encodeToJsonElement(m.target)) }
        is ClientMessage.TxStop -> { put("type", "tx_stop"); put("target", WatchPttJson.encodeToJsonElement(m.target)) }
        ClientMessage.Ping -> put("type", "ping")
    }
}

/** Control messages server -> client (PROTOCOL.md 9.1, 9.3). */
sealed interface ServerMessage {
    @Serializable
    data class AuthOk(
        val sessionId: String,
        val user: User,
        val audio: AudioProfile = AudioProfile(),
        val heartbeatMs: Long = 15_000,
    ) : ServerMessage

    @Serializable
    data class AuthError(val reason: String = "") : ServerMessage

    @Serializable
    data class Joined(val group: Int, val key: String, val keyId: Int, val listeners: Int = 0) : ServerMessage

    @Serializable
    data class Left(val group: Int) : ServerMessage

    @Serializable
    data class Muted(val group: Int, val muted: Boolean) : ServerMessage

    @Serializable
    data class Listeners(val group: Int, val count: Int) : ServerMessage

    @Serializable
    data class GroupKey(val group: Int, val key: String, val keyId: Int) : ServerMessage

    @Serializable
    data class CallReady(
        val number: Int,
        val name: String = "",
        val online: Boolean = false,
        val key: String,
        val keyId: Int,
    ) : ServerMessage

    @Serializable
    data class CallClosed(val number: Int) : ServerMessage

    @Serializable
    data class TxAck(val target: Target, val listeners: Int = 0) : ServerMessage

    @Serializable
    data class RxStart(val kind: TargetKind, val group: Int? = null, val from: Peer) : ServerMessage

    @Serializable
    data class RxStop(val kind: TargetKind, val group: Int? = null, val from: Peer) : ServerMessage

    @Serializable
    data class Error(
        val op: String = "",
        val reason: String = "",
        val group: Int? = null,
        val number: Int? = null,
    ) : ServerMessage

    @Serializable
    data class Pong(val t: Long = 0) : ServerMessage

    @Serializable
    data class Kicked(val reason: String = "") : ServerMessage

    /** A message type this client does not know (ignored, forward compatible). */
    data class Unknown(val type: String) : ServerMessage

    companion object {
        /**
         * Parses a server control message. Returns null for malformed input (not JSON, no `type`,
         * or a known type with invalid fields).
         */
        fun parse(text: String): ServerMessage? {
            val obj = try {
                WatchPttJson.parseToJsonElement(text).jsonObject
            } catch (e: SerializationException) {
                return null
            } catch (e: IllegalArgumentException) {
                return null
            }
            val type = try {
                obj["type"]?.jsonPrimitive?.contentOrNull
            } catch (e: IllegalArgumentException) {
                null
            } ?: return null
            return try {
                decode(type, obj)
            } catch (e: SerializationException) {
                null
            } catch (e: IllegalArgumentException) {
                null
            }
        }

        private fun decode(type: String, obj: JsonObject): ServerMessage {
            val j = WatchPttJson
            return when (type) {
                "auth_ok" -> j.decodeFromJsonElement(AuthOk.serializer(), obj)
                "auth_error" -> j.decodeFromJsonElement(AuthError.serializer(), obj)
                "joined" -> j.decodeFromJsonElement(Joined.serializer(), obj)
                "left" -> j.decodeFromJsonElement(Left.serializer(), obj)
                "muted" -> j.decodeFromJsonElement(Muted.serializer(), obj)
                "listeners" -> j.decodeFromJsonElement(Listeners.serializer(), obj)
                "group_key" -> j.decodeFromJsonElement(GroupKey.serializer(), obj)
                "call_ready" -> j.decodeFromJsonElement(CallReady.serializer(), obj)
                "call_closed" -> j.decodeFromJsonElement(CallClosed.serializer(), obj)
                "tx_ack" -> j.decodeFromJsonElement(TxAck.serializer(), obj)
                "rx_start" -> j.decodeFromJsonElement(RxStart.serializer(), obj)
                "rx_stop" -> j.decodeFromJsonElement(RxStop.serializer(), obj)
                "error" -> j.decodeFromJsonElement(Error.serializer(), obj)
                "pong" -> j.decodeFromJsonElement(Pong.serializer(), obj)
                "kicked" -> j.decodeFromJsonElement(Kicked.serializer(), obj)
                else -> Unknown(type)
            }
        }
    }
}

/** `auth_error.reason` values (PROTOCOL.md 9.1). */
object AuthErrorReason {
    const val INVALID_TOKEN = "invalid_token"
    const val BANNED = "banned"
    const val POLICY_REQUIRED = "policy_required"
    const val PROTOCOL_UNSUPPORTED = "protocol_unsupported"
    const val TOO_MANY_SESSIONS = "too_many_sessions"
}

/** `kicked.reason` values (PROTOCOL.md 9.1). */
object KickReason {
    const val REPLACED = "replaced"
    const val BANNED = "banned"
    const val REVOKED = "revoked"
    const val DELETED = "deleted"
}

/** `error.reason` values (PROTOCOL.md 9.3). */
object RadioErrorReason {
    const val BAD_GROUP = "bad_group"
    const val BAD_NUMBER = "bad_number"
    const val UNKNOWN_NUMBER = "unknown_number"
    const val SELF = "self"
    const val NOT_JOINED = "not_joined"
    const val NO_CALL = "no_call"
    const val TOO_MANY_GROUPS = "too_many_groups"
    const val TOO_MANY_CALLS = "too_many_calls"
    const val BAD_MESSAGE = "bad_message"
}

/** WebSocket close codes (PROTOCOL.md 9.1). */
object CloseCodes {
    const val TIMEOUT = 4000
    const val AUTH = 4001
    const val BANNED_OR_REVOKED = 4003
    const val REPLACED = 4009
    const val PROTOCOL_ERROR = 4400
}

/** Session limits (PROTOCOL.md 9.2). */
object RadioLimits {
    const val MAX_GROUPS = 4
    const val MAX_CALLS = 8
}
