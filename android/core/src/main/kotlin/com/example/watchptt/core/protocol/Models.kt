package com.example.watchptt.core.protocol

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/** Protocol version implemented by this client (PROTOCOL.md, `protocol: 1`). */
const val PROTOCOL_VERSION: Int = 1

/** Valid range for group numbers and personal call numbers (PROTOCOL.md section 1). */
val NUMBER_RANGE: IntRange = 100..999

/** Shared JSON configuration for REST bodies and radio control messages. */
val WatchPttJson: Json = Json {
    ignoreUnknownKeys = true
    explicitNulls = false
    encodeDefaults = true
    coerceInputValues = true
}

@Serializable
enum class Role {
    @SerialName("user") USER,
    @SerialName("moderator") MODERATOR,
    @SerialName("admin") ADMIN;

    /** Wire value as used in JSON. */
    val wire: String get() = name.lowercase()

    /** Invite rank rule (PROTOCOL.md section 7): moderators create `user` codes, admins all roles. */
    fun canCreateInvite(target: Role): Boolean = when (this) {
        USER -> false
        MODERATOR -> target == USER
        ADMIN -> true
    }

    /** Roles this role may create invite codes for. */
    fun creatableRoles(): List<Role> = entries.filter { canCreateInvite(it) }

    val canManageInvites: Boolean get() = this != USER
}

@Serializable
enum class Platform {
    @SerialName("ios") IOS,
    @SerialName("android") ANDROID,
    @SerialName("watchos") WATCHOS,
    @SerialName("wearos") WEAROS;

    val wire: String get() = name.lowercase()
}

@Serializable
data class User(
    val id: String,
    val displayName: String,
    val callNumber: Int,
    val role: Role = Role.USER,
    val createdAt: Long = 0,
)

@Serializable
data class Device(
    val id: String,
    val platform: Platform? = null,
    val name: String = "",
    val createdAt: Long = 0,
    val lastUsedAt: Long = 0,
    val current: Boolean = false,
)

@Serializable
data class AudioProfile(
    val codec: String = "opus",
    val sampleRate: Int = 48_000,
    val channels: Int = 1,
    val frameMs: Int = 20,
    val bitrate: Int = 32_000,
) {
    val frameSamples: Int get() = sampleRate * frameMs / 1000
}

/** `device` object sent by clients when registering a device. */
@Serializable
data class DeviceInfo(val platform: Platform, val name: String)

// ---- Public endpoints (section 3) ----

@Serializable
data class ServerStatus(
    val version: String = "",
    val protocol: Int = 0,
    val dsgvoEnabled: Boolean = false,
    val debugMode: Boolean = false,
    val retentionDays: Int = 0,
    val policyVersion: String = "",
    val audio: AudioProfile = AudioProfile(),
)

@Serializable
data class PrivacyPolicy(val version: String, val text: String)

// ---- Registration (section 4) ----

@Serializable
data class CheckNumberRequest(val code: String, val callNumber: Int)

@Serializable
data class CheckNumberResult(val callNumber: Int, val available: Boolean)

@Serializable
data class RedeemRequest(
    val code: String,
    val displayName: String,
    val callNumber: Int,
    val policyVersion: String,
    val device: DeviceInfo,
)

/** Result of `redeem`, `devices/enroll` and an approved pairing poll. */
@Serializable
data class AuthResult(val deviceToken: String, val device: Device, val user: User)

@Serializable
data class PolicyAcceptRequest(val policyVersion: String)

@Serializable
data class PolicyAcceptResult(val policyVersion: String, val accepted: Boolean)

// ---- Watch enrolment (section 5) ----

@Serializable
data class EnrollCode(val enrollCode: String, val expiresAt: Long)

@Serializable
data class EnrollRequest(val enrollCode: String, val device: DeviceInfo)

@Serializable
data class PairingStartRequest(val device: DeviceInfo)

@Serializable
data class PairingStart(
    val pairingId: String,
    val code: String,
    val expiresAt: Long,
    val pollIntervalMs: Long = 2_000,
)

@Serializable
data class PairingConfirmRequest(val code: String)

@Serializable
data class PairedDevice(val platform: Platform? = null, val name: String = "")

@Serializable
data class PairingConfirmResult(val device: PairedDevice)

@Serializable
data class PairingPollRequest(val pairingId: String)

@Serializable
enum class PairingStatus {
    @SerialName("pending") PENDING,
    @SerialName("approved") APPROVED,
    @SerialName("expired") EXPIRED,
}

@Serializable
data class PairingPoll(
    val status: PairingStatus = PairingStatus.PENDING,
    val deviceToken: String? = null,
    val device: Device? = null,
    val user: User? = null,
) {
    /** The credentials once approved, otherwise null. */
    fun authResult(): AuthResult? =
        if (status == PairingStatus.APPROVED && deviceToken != null && device != null && user != null) {
            AuthResult(deviceToken, device, user)
        } else {
            null
        }
}

// ---- Profile, devices, directory (section 6) ----

@Serializable
data class PolicyState(val version: String = "", val accepted: Boolean = false)

@Serializable
data class Me(val user: User, val policy: PolicyState = PolicyState(), val audio: AudioProfile = AudioProfile())

@Serializable
data class UpdateMeRequest(val displayName: String? = null, val callNumber: Int? = null)

@Serializable
data class UserEnvelope(val user: User)

@Serializable
data class DeletedResult(val deleted: Boolean)

@Serializable
data class DevicesResult(val devices: List<Device>)

@Serializable
data class RevokedResult(val revoked: Boolean)

@Serializable
data class DirectoryEntry(val callNumber: Int, val displayName: String, val online: Boolean = false)

// ---- Invites (section 7) ----

@Serializable
data class CreateInviteRequest(val role: Role, val expiresInHours: Int? = null, val note: String? = null)

@Serializable
data class CreatedInvite(
    val id: String,
    val code: String,
    val role: Role,
    val createdAt: Long = 0,
    val expiresAt: Long = 0,
    val note: String? = null,
)

@Serializable
data class CreatedInviteEnvelope(val invite: CreatedInvite)

@Serializable
data class InviteSummary(
    val id: String,
    val role: Role = Role.USER,
    val note: String? = null,
    val createdAt: Long = 0,
    val expiresAt: Long = 0,
    val usedAt: Long? = null,
    val usedByName: String? = null,
    val revokedAt: Long? = null,
    val createdByName: String? = null,
) {
    enum class Status { ACTIVE, USED, REVOKED, EXPIRED }

    fun status(nowMs: Long): Status = when {
        revokedAt != null -> Status.REVOKED
        usedAt != null -> Status.USED
        expiresAt in 1..nowMs -> Status.EXPIRED
        else -> Status.ACTIVE
    }
}

@Serializable
data class InvitesResult(val invites: List<InviteSummary>)

/** Invite constraints from PROTOCOL.md section 7. */
object InviteLimits {
    val EXPIRES_IN_HOURS: IntRange = 1..168
    const val DEFAULT_EXPIRES_IN_HOURS: Int = 72
    const val NOTE_MAX_LENGTH: Int = 64
}

/** Display name rules (PROTOCOL.md section 1): 1-32 characters after trim, no control characters. */
object DisplayName {
    const val MAX_LENGTH: Int = 32

    fun normalize(input: String): String? {
        val trimmed = input.trim()
        if (trimmed.isEmpty()) return null
        if (trimmed.codePointCount(0, trimmed.length) > MAX_LENGTH) return null
        var i = 0
        while (i < trimmed.length) {
            val cp = trimmed.codePointAt(i)
            if (Character.getType(cp) == Character.CONTROL.toInt()) return null
            i += Character.charCount(cp)
        }
        return trimmed
    }
}
