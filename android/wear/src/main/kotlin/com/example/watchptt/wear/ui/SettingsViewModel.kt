package com.example.watchptt.wear.ui

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.example.watchptt.core.util.ServerUrl
import com.example.watchptt.wear.R
import com.example.watchptt.wear.WearContainer
import com.example.watchptt.wear.data.RadioSettings
import com.example.watchptt.wear.data.WearAccount
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

class SettingsViewModel(private val container: WearContainer) : ViewModel() {
    val settings: StateFlow<RadioSettings?> = container.settings.state
    val account: StateFlow<WearAccount?> = container.account.state

    private val _error = MutableStateFlow<Int?>(null)
    val error: StateFlow<Int?> = _error.asStateFlow()

    private val _busy = MutableStateFlow(false)
    val busy: StateFlow<Boolean> = _busy.asStateFlow()

    fun setVolume(volume: Float) = viewModelScope.launch { container.settings.update { it.copy(volume = volume) } }

    fun setTones(enabled: Boolean) = viewModelScope.launch { container.settings.update { it.copy(tones = enabled) } }

    fun setHwGroup(group: Int?) = viewModelScope.launch { container.settings.update { it.copy(hwGroup = group) } }

    /** Changing the server signs the watch out (the token belongs to the old server). */
    fun setServerUrl(input: String) {
        val url = ServerUrl.normalize(input, container.account.allowCleartextLoopback)
        if (url == null) {
            _error.value = R.string.error_invalid_server_url
            return
        }
        _error.value = null
        if (url == container.account.state.value?.serverUrl) return
        viewModelScope.launch {
            signOutInternal()
            container.account.setServerUrl(url)
        }
    }

    /** Radio off, revoke this watch's token on the server (best effort) and forget it. */
    fun signOut() = viewModelScope.launch { signOutInternal() }

    private suspend fun signOutInternal() {
        _busy.value = true
        try {
            container.radio.stop()
            val deviceId = container.account.current().deviceId
            if (deviceId != null) runCatching { container.account.call { it.revokeDevice(deviceId) } }
            container.account.clearLocal()
        } finally {
            _busy.value = false
        }
    }

    fun clearError() {
        _error.value = null
    }

    companion object {
        val DEFAULT_SERVER: String = ServerUrl.DEFAULT
    }
}
