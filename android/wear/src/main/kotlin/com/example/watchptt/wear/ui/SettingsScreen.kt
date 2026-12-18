package com.example.watchptt.wear.ui

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.wear.compose.foundation.lazy.ScalingLazyColumn
import androidx.wear.compose.foundation.lazy.rememberScalingLazyListState
import androidx.wear.compose.material3.AlertDialog
import androidx.wear.compose.material3.AlertDialogDefaults
import androidx.wear.compose.material3.Button
import androidx.wear.compose.material3.ButtonDefaults
import androidx.wear.compose.material3.Icon
import androidx.wear.compose.material3.ListHeader
import androidx.wear.compose.material3.MaterialTheme
import androidx.wear.compose.material3.ScreenScaffold
import androidx.wear.compose.material3.Slider
import androidx.wear.compose.material3.SwitchButton
import androidx.wear.compose.material3.Text
import com.example.watchptt.wear.BuildConfig
import com.example.watchptt.wear.R
import com.example.watchptt.wear.data.RadioSettings

/** Settings (ARCHITECTURE 4.2): HW group, volume, tones, server URL, sign out. */
@Composable
fun SettingsScreen(vm: SettingsViewModel, hasHwButton: Boolean, onEditHwGroup: () -> Unit) {
    val settings by vm.settings.collectAsStateWithLifecycle()
    val account by vm.account.collectAsStateWithLifecycle()
    val error by vm.error.collectAsStateWithLifecycle()
    val busy by vm.busy.collectAsStateWithLifecycle()
    var confirmSignOut by rememberSaveable { mutableStateOf(false) }
    var pendingServer by rememberSaveable { mutableStateOf<String?>(null) }
    val s = settings ?: RadioSettings()
    val serverLabel = stringResource(R.string.label_server_url)
    val editServer = rememberTextInput(serverLabel) { pendingServer = it }

    val listState = rememberScalingLazyListState()
    ScreenScaffold(scrollState = listState) { contentPadding ->
        ScalingLazyColumn(state = listState, contentPadding = contentPadding, modifier = Modifier.fillMaxWidth()) {
            item { ListHeader { Text(stringResource(R.string.settings_title)) } }
            item {
                Button(
                    onClick = onEditHwGroup,
                    modifier = Modifier.fillMaxWidth(),
                    colors = ButtonDefaults.filledTonalButtonColors(),
                    label = { Text(stringResource(R.string.hw_group)) },
                    secondaryLabel = {
                        Text(s.hwGroup?.let { stringResource(R.string.row_group, it) } ?: stringResource(R.string.hw_group_off))
                    },
                )
            }
            if (s.hwGroup != null) {
                item {
                    Button(
                        onClick = { vm.setHwGroup(null) },
                        modifier = Modifier.fillMaxWidth(),
                        colors = ButtonDefaults.outlinedButtonColors(),
                        label = { Text(stringResource(R.string.hw_group_disable)) },
                    )
                }
            }
            item {
                Text(
                    stringResource(if (hasHwButton) R.string.hw_group_hint else R.string.hw_group_no_button),
                    style = MaterialTheme.typography.bodySmall,
                    textAlign = TextAlign.Center,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            item { ListHeader { Text(stringResource(R.string.volume)) } }
            item {
                Slider(
                    value = s.volume,
                    onValueChange = vm::setVolume,
                    steps = 9,
                    valueRange = 0f..1f,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            item {
                SwitchButton(
                    checked = s.tones,
                    onCheckedChange = vm::setTones,
                    modifier = Modifier.fillMaxWidth(),
                    label = { Text(stringResource(R.string.tones)) },
                    secondaryLabel = { Text(stringResource(R.string.tones_hint)) },
                )
            }
            item {
                Button(
                    onClick = { vm.clearError(); editServer("") },
                    modifier = Modifier.fillMaxWidth(),
                    colors = ButtonDefaults.filledTonalButtonColors(),
                    label = { Text(serverLabel) },
                    secondaryLabel = {
                        Text(account?.serverUrl ?: SettingsViewModel.DEFAULT_SERVER, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    },
                )
            }
            error?.let { res ->
                item {
                    Text(
                        stringResource(res),
                        color = MaterialTheme.colorScheme.error,
                        style = MaterialTheme.typography.bodySmall,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
            }
            item {
                Button(
                    onClick = { confirmSignOut = true },
                    enabled = !busy,
                    modifier = Modifier.fillMaxWidth(),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = MaterialTheme.colorScheme.errorContainer,
                        contentColor = MaterialTheme.colorScheme.onErrorContainer,
                    ),
                    icon = { Icon(painterResource(R.drawable.ic_logout), contentDescription = null) },
                    label = { Text(stringResource(R.string.action_sign_out)) },
                )
            }
            item {
                Text(
                    stringResource(R.string.version, BuildConfig.VERSION_NAME),
                    style = MaterialTheme.typography.bodySmall,
                    textAlign = TextAlign.Center,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }
    }

    AlertDialog(
        visible = confirmSignOut,
        onDismissRequest = { confirmSignOut = false },
        title = { Text(stringResource(R.string.sign_out_title)) },
        text = { Text(stringResource(R.string.sign_out_text)) },
        confirmButton = {
            AlertDialogDefaults.ConfirmButton(onClick = {
                confirmSignOut = false
                vm.signOut()
            })
        },
        dismissButton = { AlertDialogDefaults.DismissButton(onClick = { confirmSignOut = false }) },
    )

    val newServer = pendingServer
    AlertDialog(
        visible = newServer != null,
        onDismissRequest = { pendingServer = null },
        title = { Text(stringResource(R.string.change_server_title)) },
        text = { Text(stringResource(R.string.change_server_text, newServer.orEmpty())) },
        confirmButton = {
            AlertDialogDefaults.ConfirmButton(onClick = {
                pendingServer = null
                newServer?.let(vm::setServerUrl)
            })
        },
        dismissButton = { AlertDialogDefaults.DismissButton(onClick = { pendingServer = null }) },
    )
}
