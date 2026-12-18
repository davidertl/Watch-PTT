package com.example.watchptt.wear.data

import android.content.Context
import android.net.Uri
import androidx.annotation.StringRes
import com.example.watchptt.core.protocol.Provisioning
import com.example.watchptt.core.util.ServerUrl
import com.example.watchptt.wear.R
import com.example.watchptt.wear.radio.RadioController
import com.example.watchptt.wear.ui.errorMessage
import com.google.android.gms.tasks.Task
import com.google.android.gms.wearable.DataItem
import com.google.android.gms.wearable.DataMapItem
import com.google.android.gms.wearable.Wearable
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * Provisioning data written by the phone to the DataItem `/watchptt/provision`.
 *
 * @property targetNodeId the watch the code is meant for (null: any watch)
 */
data class ProvisioningData(val serverUrl: String, val enrollCode: String, val uri: Uri, val targetNodeId: String?)

sealed interface ProvisioningStatus {
    data object Idle : ProvisioningStatus
    data object Working : ProvisioningStatus
    data object Done : ProvisioningStatus
    data class Failed(@param:StringRes val error: Int) : ProvisioningStatus
}

/**
 * Automatic sign-in from the phone (PROTOCOL.md 5.1): redeems the one-time enroll code with
 * `POST /v1/devices/enroll` and deletes the DataItem afterwards. Items addressed to another watch
 * (several watches paired with the phone) are ignored and left in place.
 */
class Enrollment(
    context: Context,
    private val account: AccountRepository,
    private val radio: RadioController,
    private val scope: CoroutineScope,
) {
    private val appContext = context.applicationContext
    private val mutex = Mutex()
    private val handledCodes = HashSet<String>()

    /** Data Layer node id of this watch (cached after the first successful lookup). */
    @Volatile
    private var localNodeId: String? = null

    private val _status = MutableStateFlow<ProvisioningStatus>(ProvisioningStatus.Idle)
    val status: StateFlow<ProvisioningStatus> = _status.asStateFlow()

    /** Called by the listener service and by [checkPending]. */
    fun handle(data: ProvisioningData) {
        scope.launch { process(data) }
    }

    /** Picks up a DataItem that arrived while the app was not running. */
    suspend fun checkPending() {
        val items = try {
            Wearable.getDataClient(appContext)
                .getDataItems(Uri.Builder().scheme("wear").path(Provisioning.DATA_PATH).build())
                .await()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            return // Wearable API not available (no phone paired).
        }
        val pending = try {
            items.mapNotNull { parse(it) }
        } finally {
            items.release()
        }
        pending.forEach { process(it) }
    }

    private suspend fun process(data: ProvisioningData) = mutex.withLock {
        // Addressed to another watch: not ours to redeem or delete.
        if (data.targetNodeId != null && data.targetNodeId != localNodeId()) return@withLock
        if (!handledCodes.add(data.enrollCode)) return@withLock
        _status.value = ProvisioningStatus.Working
        try {
            val url = ServerUrl.normalize(data.serverUrl, account.allowCleartextLoopback)
            if (url == null) {
                _status.value = ProvisioningStatus.Failed(R.string.error_invalid_server_url)
                return@withLock
            }
            val previous = account.current()
            val result = account.publicApi(url).enroll(data.enrollCode, account.deviceInfo)
            if (previous.signedIn) {
                // The running radio session belongs to the old sign-in: end it before the old
                // device is revoked (its `kicked: revoked` must not sign out the new token).
                radio.stop()
            }
            if (previous.signedIn && previous.deviceId != null && previous.deviceId != result.device.id) {
                // Replace an older sign-in of this watch; its token would otherwise stay valid.
                runCatching { account.call { it.revokeDevice(previous.deviceId) } }
            }
            account.signedIn(url, result)
            _status.value = ProvisioningStatus.Done
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            _status.value = ProvisioningStatus.Failed(errorMessage(e))
        } finally {
            // One-time code: the item is deleted after every attempt (PROTOCOL.md 5.1).
            runCatching { Wearable.getDataClient(appContext).deleteDataItems(data.uri).await() }
        }
    }

    /** This watch's Data Layer node id, or null if the Wearable API cannot tell. */
    private suspend fun localNodeId(): String? {
        localNodeId?.let { return it }
        return try {
            Wearable.getNodeClient(appContext).localNode.await().id.also { localNodeId = it }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            null
        }
    }

    companion object {
        fun parse(item: DataItem): ProvisioningData? {
            if (item.uri.path != Provisioning.DATA_PATH) return null
            val map = DataMapItem.fromDataItem(item).dataMap
            val serverUrl = map.getString(Provisioning.KEY_SERVER_URL) ?: return null
            val code = map.getString(Provisioning.KEY_ENROLL_CODE) ?: return null
            val target = map.getString(Provisioning.KEY_TARGET_NODE_ID)?.takeIf { it.isNotEmpty() }
            return ProvisioningData(serverUrl, code, item.uri, target)
        }
    }
}

/** Suspends until a Play services [Task] completes. */
suspend fun <T> Task<T>.await(): T = suspendCancellableCoroutine { cont ->
    addOnCompleteListener { task ->
        if (task.isSuccessful) {
            cont.resume(task.result)
        } else {
            cont.resumeWithException(task.exception ?: IllegalStateException("task failed"))
        }
    }
}
