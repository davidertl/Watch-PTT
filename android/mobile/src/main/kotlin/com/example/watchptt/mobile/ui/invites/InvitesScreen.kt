package com.example.watchptt.mobile.ui.invites

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.example.watchptt.core.protocol.CreatedInvite
import com.example.watchptt.core.protocol.InviteLimits
import com.example.watchptt.core.protocol.InviteSummary
import com.example.watchptt.core.protocol.Role
import com.example.watchptt.core.util.InviteCode
import com.example.watchptt.mobile.R
import com.example.watchptt.mobile.ui.common.ErrorText
import com.example.watchptt.mobile.ui.common.SubScreen
import com.example.watchptt.mobile.ui.common.appViewModel
import com.example.watchptt.mobile.ui.common.formatTime
import com.example.watchptt.mobile.ui.common.roleLabel
import com.example.watchptt.mobile.ui.home.ConfirmDialog

@Composable
fun InvitesScreen(onBack: () -> Unit) {
    val vm = appViewModel { InvitesViewModel(it.session) }
    val invites by vm.invites.collectAsStateWithLifecycle()
    val created by vm.created.collectAsStateWithLifecycle()
    val busy by vm.busy.collectAsStateWithLifecycle()
    val error by vm.error.collectAsStateWithLifecycle()
    var revokeId by rememberSaveable { mutableStateOf<String?>(null) }
    val now = System.currentTimeMillis()

    SubScreen(stringResource(R.string.invites_title), busy, onBack, onRefresh = vm::refresh) { padding ->
        LazyColumn(Modifier.fillMaxSize(), contentPadding = padding) {
            item {
                CreateInviteCard(vm.creatableRoles, busy, error, onCreate = vm::create)
            }
            item {
                Text(
                    stringResource(R.string.invites_list_title),
                    style = MaterialTheme.typography.titleMedium,
                    modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 8.dp),
                )
            }
            val list = invites.orEmpty()
            if (invites != null && list.isEmpty()) {
                item { Text(stringResource(R.string.invites_empty), Modifier.padding(16.dp)) }
            }
            items(list, key = { it.id }) { invite ->
                InviteRow(invite, now, onRevoke = { revokeId = invite.id })
                HorizontalDivider()
            }
        }
    }

    created?.let { invite -> CreatedInviteDialog(invite, vm.serverUrl, onDismiss = vm::dismissCreated) }
    revokeId?.let { id ->
        ConfirmDialog(
            title = R.string.invites_revoke_title,
            text = R.string.invites_revoke_text,
            confirm = R.string.action_revoke,
            onConfirm = { revokeId = null; vm.revoke(id) },
            onDismiss = { revokeId = null },
        )
    }
}

@Composable
private fun CreateInviteCard(roles: List<Role>, busy: Boolean, error: Int?, onCreate: (Role, String, String) -> Unit) {
    var role by rememberSaveable { mutableStateOf(Role.USER) }
    var hours by rememberSaveable { mutableStateOf(InviteLimits.DEFAULT_EXPIRES_IN_HOURS.toString()) }
    var note by rememberSaveable { mutableStateOf("") }
    Card(
        Modifier
            .fillMaxWidth()
            .padding(16.dp),
    ) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(stringResource(R.string.invites_create_title), style = MaterialTheme.typography.titleMedium)
            Text(stringResource(R.string.invites_role), style = MaterialTheme.typography.labelLarge)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                roles.forEach { r ->
                    FilterChip(selected = role == r, onClick = { role = r }, label = { Text(stringResource(roleLabel(r))) })
                }
            }
            OutlinedTextField(
                value = hours,
                onValueChange = { v -> hours = v.filter(Char::isDigit).take(3) },
                label = { Text(stringResource(R.string.invites_hours)) },
                supportingText = { Text(stringResource(R.string.invites_hours_hint)) },
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )
            OutlinedTextField(
                value = note,
                onValueChange = { note = it.take(InviteLimits.NOTE_MAX_LENGTH) },
                label = { Text(stringResource(R.string.invites_note)) },
                supportingText = { Text("${note.length}/${InviteLimits.NOTE_MAX_LENGTH}") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )
            ErrorText(error)
            Button(
                onClick = { onCreate(role, hours, note) },
                enabled = !busy && role in roles,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(stringResource(R.string.action_create_invite))
            }
        }
    }
}

@Composable
private fun InviteRow(invite: InviteSummary, now: Long, onRevoke: () -> Unit) {
    val status = invite.status(now)
    ListItem(
        supportingContent = {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    stringResource(R.string.invites_row_role_status, stringResource(roleLabel(invite.role)), stringResource(statusLabel(status))),
                    style = MaterialTheme.typography.bodySmall,
                )
                Text(stringResource(R.string.invites_row_expires, formatTime(invite.expiresAt)), style = MaterialTheme.typography.bodySmall)
                invite.createdByName?.let {
                    Text(stringResource(R.string.invites_row_created_by, it), style = MaterialTheme.typography.bodySmall)
                }
                if (status == InviteSummary.Status.USED) {
                    Text(
                        stringResource(R.string.invites_row_used_by, invite.usedByName ?: "–", formatTime(invite.usedAt ?: 0)),
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
            }
        },
        trailingContent = {
            if (status == InviteSummary.Status.ACTIVE) {
                IconButton(onClick = onRevoke) {
                    Icon(painterResource(R.drawable.ic_delete), contentDescription = stringResource(R.string.action_revoke))
                }
            }
        },
    ) {
        Text(invite.note?.takeIf { it.isNotBlank() } ?: stringResource(roleLabel(invite.role)))
    }
}

private fun statusLabel(status: InviteSummary.Status): Int = when (status) {
    InviteSummary.Status.ACTIVE -> R.string.invite_status_active
    InviteSummary.Status.USED -> R.string.invite_status_used
    InviteSummary.Status.REVOKED -> R.string.invite_status_revoked
    InviteSummary.Status.EXPIRED -> R.string.invite_status_expired
}

@Composable
private fun CreatedInviteDialog(invite: CreatedInvite, serverUrl: String, onDismiss: () -> Unit) {
    val context = LocalContext.current
    val code = InviteCode.normalizeForDisplay(invite.code) ?: invite.code
    val roleName = stringResource(roleLabel(invite.role))
    val shareText = stringResource(R.string.invites_share_text, code, serverUrl, roleName, formatTime(invite.expiresAt))
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.invites_created_title)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(stringResource(R.string.invites_created_hint))
                SelectionContainer {
                    Text(code, style = MaterialTheme.typography.headlineSmall, fontFamily = FontFamily.Monospace)
                }
                Text(stringResource(R.string.invites_row_role_status, roleName, stringResource(R.string.invite_status_active)))
                Text(stringResource(R.string.invites_row_expires, formatTime(invite.expiresAt)))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    OutlinedButton(onClick = { copyToClipboard(context, code) }) {
                        Icon(painterResource(R.drawable.ic_copy), contentDescription = null)
                        Text(stringResource(R.string.action_copy), Modifier.padding(start = 8.dp))
                    }
                    Button(onClick = { share(context, shareText) }) {
                        Icon(painterResource(R.drawable.ic_share), contentDescription = null)
                        Text(stringResource(R.string.action_share), Modifier.padding(start = 8.dp))
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.action_done)) } },
    )
}

private fun copyToClipboard(context: Context, code: String) {
    val clipboard = context.getSystemService(ClipboardManager::class.java) ?: return
    clipboard.setPrimaryClip(ClipData.newPlainText(context.getString(R.string.label_invite_code), code))
    // Android 13+ (minSdk) shows its own clipboard confirmation.
}

private fun share(context: Context, text: String) {
    val send = Intent(Intent.ACTION_SEND).apply {
        type = "text/plain"
        putExtra(Intent.EXTRA_TEXT, text)
    }
    context.startActivity(Intent.createChooser(send, context.getString(R.string.action_share)))
}
