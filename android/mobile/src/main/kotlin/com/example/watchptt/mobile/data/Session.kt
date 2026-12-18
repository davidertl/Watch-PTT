package com.example.watchptt.mobile.data

import android.content.Context
import android.os.Build
import com.example.watchptt.core.api.ApiClient
import com.example.watchptt.core.api.ApiErrors
import com.example.watchptt.core.api.ApiException
import com.example.watchptt.core.protocol.AuthResult
import com.example.watchptt.core.protocol.DeviceInfo
import com.example.watchptt.core.protocol.Platform
import com.example.watchptt.core.protocol.User
import com.example.watchptt.core.util.ServerUrl
import com.example.watchptt.mobile.BuildConfig
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.serialization.Serializable
import okhttp3.OkHttpClient

/** Persisted account of this phone (encrypted). */
@Serializable
data class AccountState(
    val serverUrl: String = ServerUrl.DEFAULT,
    val deviceToken: String? = null,
    val deviceId: String? = null,
    val user: User? = null,
) {
    val signedIn: Boolean get() = !deviceToken.isNullOrEmpty()
}

/** Account state plus API access; clears the local account when the server rejects the token. */
class Session(context: Context, scope: CoroutineScope, private val httpClient: OkHttpClient) {
    private val store = EncryptedStore.create(context, "account.json", AccountState.serializer(), AccountState(), scope)

    /** null while loading. */
    val state: StateFlow<AccountState?> = store.data
        .map<AccountState, AccountState?> { it }
        .stateIn(scope, SharingStarted.Eagerly, null)

    val userAgent: String = "WatchPTT-Android/${BuildConfig.VERSION_NAME}"

    val allowCleartextLoopback: Boolean = BuildConfig.ALLOW_CLEARTEXT_LOOPBACK

    val deviceInfo: DeviceInfo
        get() = DeviceInfo(Platform.ANDROID, deviceName())

    private suspend fun current(): AccountState = state.value ?: store.data.first()

    /** Unauthenticated client for an explicit server (onboarding). */
    fun publicApi(serverUrl: String): ApiClient = ApiClient(serverUrl, httpClient, userAgent)

    /** Runs [block] with an authenticated client; signs out locally on `unauthorized`/`banned`. */
    suspend fun <T> call(block: suspend (ApiClient) -> T): T {
        val account = current()
        val api = ApiClient(account.serverUrl, httpClient, userAgent) { account.deviceToken }
        try {
            return block(api)
        } catch (e: ApiException) {
            if (e.isUnauthorized || e.code == ApiErrors.BANNED) clearLocal()
            throw e
        }
    }

    suspend fun signedIn(serverUrl: String, result: AuthResult) {
        store.updateData {
            AccountState(serverUrl = serverUrl, deviceToken = result.deviceToken, deviceId = result.device.id, user = result.user)
        }
    }

    suspend fun updateUser(user: User) {
        store.updateData { it.copy(user = user) }
    }

    /** Removes the token (keeps the server URL for the next registration). */
    suspend fun clearLocal() {
        store.updateData { AccountState(serverUrl = it.serverUrl) }
    }

    private fun deviceName(): String {
        val model = Build.MODEL.orEmpty()
        val maker = Build.MANUFACTURER.orEmpty()
        val name = if (model.startsWith(maker, ignoreCase = true)) model else "$maker $model"
        return name.trim().take(64).ifEmpty { "Android" }
    }
}
