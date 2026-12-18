package com.example.watchptt.mobile.ui.home

import com.example.watchptt.core.protocol.DisplayName
import com.example.watchptt.core.protocol.Me
import com.example.watchptt.core.protocol.NUMBER_RANGE
import com.example.watchptt.core.protocol.PrivacyPolicy
import com.example.watchptt.mobile.R
import com.example.watchptt.mobile.data.Session
import com.example.watchptt.mobile.ui.common.TaskViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** Profile, policy re-acceptance, sign-out and account deletion (ARCHITECTURE 5). */
class HomeViewModel(private val session: Session) : TaskViewModel() {
    private val _me = MutableStateFlow<Me?>(null)
    val me: StateFlow<Me?> = _me.asStateFlow()

    /** Set when the server reports that the current privacy policy is not accepted yet. */
    private val _pendingPolicy = MutableStateFlow<PrivacyPolicy?>(null)
    val pendingPolicy: StateFlow<PrivacyPolicy?> = _pendingPolicy.asStateFlow()

    private val _editing = MutableStateFlow(false)
    /** Whether the profile edit dialog is open (closed after a successful update). */
    val editing: StateFlow<Boolean> = _editing.asStateFlow()

    fun startEdit() {
        clearError()
        _editing.value = true
    }

    fun cancelEdit() {
        _editing.value = false
    }

    val account get() = session.state

    init {
        refresh()
    }

    fun refresh() = task {
        val me = session.call { it.me() }
        _me.value = me
        session.updateUser(me.user)
        _pendingPolicy.value = if (me.policy.accepted) {
            null
        } else {
            session.call { it.privacyPolicy() }
        }
    }

    fun acceptPolicy() {
        val policy = _pendingPolicy.value ?: return
        task {
            session.call { it.acceptPolicy(policy.version) }
            _pendingPolicy.value = null
            val me = session.call { it.me() }
            _me.value = me
        }
    }

    fun updateProfile(displayName: String, number: String) {
        val user = _me.value?.user ?: session.state.value?.user ?: return
        val name = DisplayName.normalize(displayName) ?: return setError(R.string.error_display_name)
        val callNumber = number.toIntOrNull()?.takeIf { it in NUMBER_RANGE } ?: return setError(R.string.error_number_range)
        val newName = name.takeIf { it != user.displayName }
        val newNumber = callNumber.takeIf { it != user.callNumber }
        if (newName == null && newNumber == null) {
            _editing.value = false
            return
        }
        task {
            val updated = session.call { it.updateMe(displayName = newName, callNumber = newNumber) }
            session.updateUser(updated)
            _me.value = _me.value?.copy(user = updated)
            _editing.value = false
        }
    }

    /** Revokes this phone's token on the server (best effort) and forgets it locally. */
    fun signOut() = task {
        val deviceId = session.state.value?.deviceId
        if (deviceId != null) runCatching { session.call { it.revokeDevice(deviceId) } }
        session.clearLocal()
    }

    /** GDPR: deletes the account with all devices and data on the server. */
    fun deleteAccount() = task {
        session.call { it.deleteAccount() }
        session.clearLocal()
    }
}
