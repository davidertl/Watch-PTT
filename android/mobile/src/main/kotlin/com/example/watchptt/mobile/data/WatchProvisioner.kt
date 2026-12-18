package com.example.watchptt.mobile.data

import android.content.Context
import com.example.watchptt.core.protocol.Provisioning
import com.google.android.gms.tasks.Task
import com.google.android.gms.wearable.CapabilityClient
import com.google.android.gms.wearable.PutDataMapRequest
import com.google.android.gms.wearable.Wearable
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/** A reachable watch that has the Watch-PTT Wear OS app installed. */
data class WatchNode(val id: String, val name: String)

/**
 * Automatic watch enrolment over the Wear OS Data Layer (PROTOCOL.md 5.1): the phone writes the
 * server URL and a one-time enroll code to the DataItem `/watchptt/provision` (urgent); the watch
 * redeems the code and deletes the item. The item syncs to every paired node, so it names the one
 * watch the code is for ([Provisioning.KEY_TARGET_NODE_ID]). Requires the same applicationId and
 * signing key on both apps.
 */
class WatchProvisioner(context: Context) {
    private val appContext = context.applicationContext

    /** Watches with the app installed that are currently reachable. Throws if the Wearable API is unavailable. */
    suspend fun reachableWatches(): List<WatchNode> {
        val info = Wearable.getCapabilityClient(appContext)
            .getCapability(Provisioning.WEAR_CAPABILITY, CapabilityClient.FILTER_REACHABLE)
            .await()
        return info.nodes.map { WatchNode(it.id, it.displayName) }.sortedBy { it.name }
    }

    /** Sends [enrollCode] to the watch with node id [targetNodeId]; other watches ignore it. */
    suspend fun sendProvisioning(serverUrl: String, enrollCode: String, targetNodeId: String) {
        val request = PutDataMapRequest.create(Provisioning.DATA_PATH).apply {
            dataMap.putString(Provisioning.KEY_SERVER_URL, serverUrl)
            dataMap.putString(Provisioning.KEY_ENROLL_CODE, enrollCode)
            dataMap.putString(Provisioning.KEY_TARGET_NODE_ID, targetNodeId)
            dataMap.putLong(Provisioning.KEY_TIMESTAMP, System.currentTimeMillis())
        }.asPutDataRequest().setUrgent()
        Wearable.getDataClient(appContext).putDataItem(request).await()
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
