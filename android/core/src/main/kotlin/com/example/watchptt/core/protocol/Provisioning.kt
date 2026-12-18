package com.example.watchptt.core.protocol

/** Wear OS Data Layer contract between the phone and the watch app (PROTOCOL.md 5.1). */
object Provisioning {
    /** Capability declared by the Wear OS app (res/values/wear.xml). */
    const val WEAR_CAPABILITY: String = "watchptt_wear"

    /** DataItem path; the watch deletes the item after reading it. */
    const val DATA_PATH: String = "/watchptt/provision"

    const val KEY_SERVER_URL: String = "serverUrl"
    const val KEY_ENROLL_CODE: String = "enrollCode"

    /**
     * Node id of the one watch the enroll code is meant for. The DataItem syncs to every paired
     * node, but the code can be redeemed only once: other watches ignore the item and leave it.
     */
    const val KEY_TARGET_NODE_ID: String = "targetNodeId"

    /** Makes every transfer a distinct DataItem change even with identical content. */
    const val KEY_TIMESTAMP: String = "timestamp"
}
