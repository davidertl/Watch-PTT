package com.example.watchptt.mobile.ui.home

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.example.watchptt.core.protocol.PrivacyPolicy
import com.example.watchptt.core.protocol.User
import com.example.watchptt.mobile.R
import com.example.watchptt.mobile.ui.common.ErrorText
import com.example.watchptt.mobile.ui.common.MarkdownText
import com.example.watchptt.mobile.ui.common.appViewModel
import com.example.watchptt.mobile.ui.common.roleLabel

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeScreen(onOpenWatch: () -> Unit, onOpenDevices: () -> Unit, onOpenInvites: () -> Unit) {
    val vm = appViewModel { HomeViewModel(it.session) }
    val me by vm.me.collectAsStateWithLifecycle()
    val account by vm.account.collectAsStateWithLifecycle()
    val busy by vm.busy.collectAsStateWithLifecycle()
    val error by vm.error.collectAsStateWithLifecycle()
    val pendingPolicy by vm.pendingPolicy.collectAsStateWithLifecycle()
    val editing by vm.editing.collectAsStateWithLifecycle()

    var confirmDelete by rememberSaveable { mutableStateOf(false) }
    var confirmSignOut by rememberSaveable { mutableStateOf(false) }

    val user = me?.user ?: account?.user

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.app_name)) },
                actions = {
                    IconButton(onClick = vm::refresh, enabled = !busy) {
                        Icon(painterResource(R.drawable.ic_refresh), contentDescription = stringResource(R.string.action_refresh))
                    }
                },
            )
        },
    ) { padding ->
        LazyColumn(
            Modifier
                .padding(padding)
                .fillMaxSize(),
        ) {
            item {
                if (busy) LinearProgressIndicator(Modifier.fillMaxWidth()) else HorizontalDivider()
            }
            item {
                ErrorText(error, Modifier.padding(horizontal = 16.dp, vertical = 8.dp))
            }
            if (user != null) {
                item {
                    ProfileCard(user, account?.serverUrl.orEmpty(), onEdit = vm::startEdit)
                }
            }
            item {
                NavRow(R.drawable.ic_watch, R.string.home_watch, R.string.home_watch_hint, onOpenWatch)
            }
            item {
                NavRow(R.drawable.ic_devices, R.string.home_devices, R.string.home_devices_hint, onOpenDevices)
            }
            if (user?.role?.canManageInvites == true) {
                item {
                    NavRow(R.drawable.ic_person_add, R.string.home_invites, R.string.home_invites_hint, onOpenInvites)
                }
            }
            item {
                Column(
                    Modifier
                        .fillMaxWidth()
                        .padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    OutlinedButton(onClick = { confirmSignOut = true }, enabled = !busy, modifier = Modifier.fillMaxWidth()) {
                        Icon(painterResource(R.drawable.ic_logout), contentDescription = null)
                        Text(stringResource(R.string.action_sign_out), Modifier.padding(start = 8.dp))
                    }
                    TextButton(
                        onClick = { confirmDelete = true },
                        enabled = !busy,
                        colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Text(stringResource(R.string.action_delete_account))
                    }
                }
            }
        }
    }

    if (editing && user != null) {
        EditProfileDialog(user, busy, error, onDismiss = vm::cancelEdit, onSave = vm::updateProfile)
    }
    if (confirmSignOut) {
        ConfirmDialog(
            title = R.string.sign_out_title,
            text = R.string.sign_out_text,
            confirm = R.string.action_sign_out,
            onConfirm = { confirmSignOut = false; vm.signOut() },
            onDismiss = { confirmSignOut = false },
        )
    }
    if (confirmDelete) {
        ConfirmDialog(
            title = R.string.delete_account_title,
            text = R.string.delete_account_text,
            confirm = R.string.action_delete_account,
            onConfirm = { confirmDelete = false; vm.deleteAccount() },
            onDismiss = { confirmDelete = false },
        )
    }
    pendingPolicy?.let { policy ->
        PolicyDialog(policy, busy, onAccept = vm::acceptPolicy, onSignOut = { vm.signOut() })
    }
}

@Composable
private fun ProfileCard(user: User, serverUrl: String, onEdit: () -> Unit) {
    Card(
        Modifier
            .fillMaxWidth()
            .padding(16.dp),
    ) {
        Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(user.displayName, style = MaterialTheme.typography.titleLarge)
                Text(stringResource(R.string.profile_number, user.callNumber), style = MaterialTheme.typography.bodyLarge)
                Text(
                    stringResource(R.string.profile_role, stringResource(roleLabel(user.role))),
                    style = MaterialTheme.typography.bodyMedium,
                )
                Text(serverUrl, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            IconButton(onClick = onEdit) {
                Icon(painterResource(R.drawable.ic_edit), contentDescription = stringResource(R.string.action_edit_profile))
            }
        }
    }
}

@Composable
private fun NavRow(icon: Int, title: Int, hint: Int, onClick: () -> Unit) {
    ListItem(
        onClick = onClick,
        supportingContent = { Text(stringResource(hint)) },
        leadingContent = { Icon(painterResource(icon), contentDescription = null) },
        trailingContent = { Icon(painterResource(R.drawable.ic_chevron_right), contentDescription = null) },
        modifier = Modifier.heightIn(min = 64.dp),
    ) {
        Text(stringResource(title))
    }
}

@Composable
private fun EditProfileDialog(
    user: User,
    busy: Boolean,
    error: Int?,
    onDismiss: () -> Unit,
    onSave: (String, String) -> Unit,
) {
    var name by rememberSaveable { mutableStateOf(user.displayName) }
    var number by rememberSaveable { mutableStateOf(user.callNumber.toString()) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.action_edit_profile)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it.take(40) },
                    label = { Text(stringResource(R.string.label_display_name)) },
                    singleLine = true,
                )
                OutlinedTextField(
                    value = number,
                    onValueChange = { v -> number = v.filter(Char::isDigit).take(3) },
                    label = { Text(stringResource(R.string.label_call_number)) },
                    supportingText = { Text(stringResource(R.string.hint_call_number)) },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword),
                    singleLine = true,
                )
                ErrorText(error)
            }
        },
        confirmButton = {
            TextButton(onClick = { onSave(name, number) }, enabled = !busy) { Text(stringResource(R.string.action_save)) }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text(stringResource(R.string.action_cancel)) }
        },
    )
}

@Composable
fun ConfirmDialog(title: Int, text: Int, confirm: Int, onConfirm: () -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(title)) },
        text = { Text(stringResource(text)) },
        confirmButton = {
            TextButton(
                onClick = onConfirm,
                colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error),
            ) { Text(stringResource(confirm)) }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.action_cancel)) } },
    )
}

@Composable
private fun PolicyDialog(policy: PrivacyPolicy, busy: Boolean, onAccept: () -> Unit, onSignOut: () -> Unit) {
    val scroll = rememberScrollState()
    var accepted by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = {},
        title = { Text(stringResource(R.string.policy_update_title)) },
        text = {
            Column(Modifier.verticalScroll(scroll), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(stringResource(R.string.policy_update_text, policy.version))
                MarkdownText(policy.text)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    androidx.compose.material3.Checkbox(checked = accepted, onCheckedChange = { accepted = it })
                    Text(stringResource(R.string.onboarding_policy_accept))
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onAccept, enabled = accepted && !busy) { Text(stringResource(R.string.action_accept)) }
        },
        dismissButton = {
            TextButton(onClick = onSignOut, enabled = !busy) { Text(stringResource(R.string.action_sign_out)) }
        },
    )
}
