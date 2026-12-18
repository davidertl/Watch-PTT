package com.example.watchptt.wear.data

import android.content.Context
import android.os.Build
import android.provider.Settings
import com.example.watchptt.core.api.ApiClient
import com.example.watchptt.core.api.ApiErrors
import com.example.watchptt.core.api.ApiException
import com.example.watchptt.core.protocol.AuthResult
import com.example.watchptt.core.protocol.DeviceInfo
import com.example.watchptt.core.protocol.Platform
import com.example.watchptt.core.protocol.User
import com.example.watchptt.core.util.ServerUrl
import com.example.watchptt.wear.BuildConfig
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.serialization.Serializable
import okhttp3.OkHttpClient

/** Persisted sign-in of this watch (encrypted, excluded from backup). */
@Serializable
data class WearAccount(
    val serverUrl: String = ServerUrl.DEFAULT,
    val deviceToken: String? = null,
    val deviceId: String? = null,
    val user: User? = null,
) {
    val signedIn: Boolean get() = !deviceToken.isNullOrEmpty()
}

/** The watch's own device token and API access. */
class AccountRepository(context: Context, scope: CoroutineScope, private val httpClient: OkHttpClient) {
    private val appContext = context.applicationContext
    private val store = EncryptedStore.create(appContext, "account.json", WearAccount.serializer(), WearAccount(), scope)

    /** null while loading. */
    val state: StateFlow<WearAccount?> = store.data
        .map<WearAccount, WearAccount?> { it }
        .stateIn(scope, SharingStarted.Eagerly, null)

    val userAgent: String = "WatchPTT-WearOS/${BuildConfig.VERSION_NAME}"

    val allowCleartextLoopback: Boolean = BuildConfig.ALLOW_CLEARTEXT_LOOPBACK

    val deviceInfo: DeviceInfo
        get() = DeviceInfo(Platform.WEAROS, deviceName())

    suspend fun current(): WearAccount = state.value ?: store.data.first()

    fun publicApi(serverUrl: String): ApiClient = ApiClient(serverUrl, httpClient, userAgent)

    /**
     * Runs [block] with the watch's token; forgets that token on `unauthorized`/`banned` (a newer
     * sign-in stored in the meantime is kept).
     */
    suspend fun <T> call(block: suspend (ApiClient) -> T): T {
        val account = current()
        val api = ApiClient(account.serverUrl, httpClient, userAgent) { account.deviceToken }
        try {
            return block(api)
        } catch (e: ApiException) {
            if (e.isUnauthorized || e.code == ApiErrors.BANNED) clearLocalIfToken(account.deviceToken)
            throw e
        }
    }

    suspend fun signedIn(serverUrl: String, result: AuthResult) {
        store.updateData {
            WearAccount(serverUrl = serverUrl, deviceToken = result.deviceToken, deviceId = result.device.id, user = result.user)
        }
    }

    suspend fun setServerUrl(serverUrl: String) {
        store.updateData { WearAccount(serverUrl = serverUrl) }
    }

    /** Removes the token (keeps the server URL). */
    suspend fun clearLocal() {
        store.updateData { WearAccount(serverUrl = it.serverUrl) }
    }

    /**
     * Removes the token only if it is still [token] (compare-and-clear in one update). Used when a
     * token turned out to be invalid: a newer sign-in that raced with the check must survive.
     */
    suspend fun clearLocalIfToken(token: String?) {
        if (token.isNullOrEmpty()) return
        store.updateData { if (it.deviceToken == token) WearAccount(serverUrl = it.serverUrl) else it }
    }

    private fun deviceName(): String {
        val configured = Settings.Global.getString(appContext.contentResolver, Settings.Global.DEVICE_NAME)
        val name = configured?.takeIf { it.isNotBlank() } ?: run {
            val model = Build.MODEL.orEmpty()
            val maker = Build.MANUFACTURER.orEmpty()
            if (model.startsWith(maker, ignoreCase = true)) model else "$maker $model"
        }
        return name.trim().take(64).ifEmpty { "Wear OS" }
    }
}
