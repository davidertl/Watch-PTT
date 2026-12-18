package com.example.watchptt.mobile.ui.invites

import com.example.watchptt.core.protocol.CreatedInvite
import com.example.watchptt.core.protocol.InviteLimits
import com.example.watchptt.core.protocol.InviteSummary
import com.example.watchptt.core.protocol.Role
import com.example.watchptt.mobile.R
import com.example.watchptt.mobile.data.Session
import com.example.watchptt.mobile.ui.common.TaskViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** Invite management for moderators and admins (PROTOCOL.md section 7). */
class InvitesViewModel(private val session: Session) : TaskViewModel() {
    private val _invites = MutableStateFlow<List<InviteSummary>?>(null)
    val invites: StateFlow<List<InviteSummary>?> = _invites.asStateFlow()

    /** The invite that was just created; its plain code is only available now. */
    private val _created = MutableStateFlow<CreatedInvite?>(null)
    val created: StateFlow<CreatedInvite?> = _created.asStateFlow()

    /** Roles the signed-in user may create, following the rank rule. */
    val creatableRoles: List<Role>
        get() = session.state.value?.user?.role?.creatableRoles().orEmpty()

    val serverUrl: String
        get() = session.state.value?.serverUrl.orEmpty()

    init {
        refresh()
    }

    fun refresh() = task {
        _invites.value = session.call { it.invites() }.sortedByDescending { it.createdAt }
    }

    fun create(role: Role, hoursInput: String, note: String) {
        if (role !in creatableRoles) return setError(R.string.error_forbidden)
        val hours = if (hoursInput.isBlank()) {
            InviteLimits.DEFAULT_EXPIRES_IN_HOURS
        } else {
            hoursInput.toIntOrNull()?.takeIf { it in InviteLimits.EXPIRES_IN_HOURS } ?: return setError(R.string.error_invite_hours)
        }
        val trimmedNote = note.trim()
        if (trimmedNote.codePointCount(0, trimmedNote.length) > InviteLimits.NOTE_MAX_LENGTH) return setError(R.string.error_invite_note)
        task {
            val invite = session.call { it.createInvite(role, hours, trimmedNote) }
            _created.value = invite
            _invites.value = session.call { it.invites() }.sortedByDescending { it.createdAt }
        }
    }

    fun dismissCreated() {
        _created.value = null
    }

    fun revoke(id: String) = task {
        session.call { it.revokeInvite(id) }
        _invites.value = session.call { it.invites() }.sortedByDescending { it.createdAt }
    }
}
