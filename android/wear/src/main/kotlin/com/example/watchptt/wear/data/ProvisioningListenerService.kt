package com.example.watchptt.wear.data

import com.example.watchptt.wear.WearApp
import com.google.android.gms.wearable.DataEvent
import com.google.android.gms.wearable.DataEventBuffer
import com.google.android.gms.wearable.WearableListenerService

/** Receives the provisioning DataItem from the phone app, also while the app is not running. */
class ProvisioningListenerService : WearableListenerService() {
    override fun onDataChanged(dataEvents: DataEventBuffer) {
        // The buffer is only valid during this call: copy the values first.
        val items = dataEvents
            .filter { it.type == DataEvent.TYPE_CHANGED }
            .mapNotNull { Enrollment.parse(it.dataItem) }
        val enrollment = (application as WearApp).container.enrollment
        items.forEach { enrollment.handle(it) }
    }
}
