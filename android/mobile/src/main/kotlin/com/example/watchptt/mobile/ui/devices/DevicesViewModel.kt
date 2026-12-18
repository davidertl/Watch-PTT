package com.example.watchptt.mobile.ui.devices

import com.example.watchptt.core.protocol.Device
import com.example.watchptt.mobile.data.Session
import com.example.watchptt.mobile.ui.common.TaskViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** Lists the account's devices (phones and watches) and revokes them. */
class DevicesViewModel(private val session: Session) : TaskViewModel() {
    private val _devices = MutableStateFlow<List<Device>?>(null)
    val devices: StateFlow<List<Device>?> = _devices.asStateFlow()

    init {
        refresh()
    }

    fun refresh() = task {
        _devices.value = session.call { it.devices() }.sortedWith(compareByDescending<Device> { it.current }.thenByDescending { it.lastUsedAt })
    }

    fun revoke(device: Device) = task {
        session.call { it.revokeDevice(device.id) }
        if (device.current || device.id == session.state.value?.deviceId) {
            // This phone's own token is gone: back to onboarding.
            session.clearLocal()
        } else {
            _devices.value = _devices.value?.filterNot { it.id == device.id }
        }
    }
}
