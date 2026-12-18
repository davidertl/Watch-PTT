package com.example.watchptt.wear.ui

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.wear.compose.foundation.lazy.ScalingLazyColumn
import androidx.wear.compose.foundation.lazy.rememberScalingLazyListState
import androidx.wear.compose.material3.Button
import androidx.wear.compose.material3.ButtonDefaults
import androidx.wear.compose.material3.CircularProgressIndicator
import androidx.wear.compose.material3.ListHeader
import androidx.wear.compose.material3.MaterialTheme
import androidx.wear.compose.material3.ScreenScaffold
import androidx.wear.compose.material3.Text
import com.example.watchptt.wear.R
import com.example.watchptt.wear.data.ProvisioningStatus

/**
 * Setup (not signed in): waits for the automatic transfer from the phone and offers the pairing
 * code; the server URL can be edited (default: build configuration).
 */
@Composable
fun SetupScreen(vm: SetupViewModel, onPairing: () -> Unit) {
    val account by vm.account.collectAsStateWithLifecycle()
    val provisioning by vm.provisioning.collectAsStateWithLifecycle()
    val error by vm.error.collectAsStateWithLifecycle()
    val serverLabel = stringResource(R.string.label_server_url)
    val editServer = rememberTextInput(serverLabel) { vm.setServerUrl(it) }

    val listState = rememberScalingLazyListState()
    ScreenScaffold(scrollState = listState) { contentPadding ->
        ScalingLazyColumn(state = listState, contentPadding = contentPadding, modifier = Modifier.fillMaxWidth()) {
            item { ListHeader { Text(stringResource(R.string.app_name)) } }
            item {
                Text(
                    stringResource(R.string.setup_hint),
                    style = MaterialTheme.typography.bodySmall,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            item {
                when (val p = provisioning) {
                    ProvisioningStatus.Working -> CircularProgressIndicator(Modifier.size(32.dp))
                    is ProvisioningStatus.Failed -> Text(
                        stringResource(R.string.setup_transfer_failed, stringResource(p.error)),
                        color = MaterialTheme.colorScheme.error,
                        style = MaterialTheme.typography.bodySmall,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    else -> Text(
                        stringResource(R.string.setup_waiting),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
            }
            item {
                Button(
                    onClick = onPairing,
                    modifier = Modifier.fillMaxWidth(),
                    label = { Text(stringResource(R.string.pairing_code)) },
                    secondaryLabel = { Text(stringResource(R.string.pairing_code_hint)) },
                )
            }
            item {
                Button(
                    onClick = { editServer("") },
                    modifier = Modifier.fillMaxWidth(),
                    colors = ButtonDefaults.filledTonalButtonColors(),
                    label = { Text(serverLabel) },
                    secondaryLabel = { Text(account?.serverUrl.orEmpty(), maxLines = 2, overflow = TextOverflow.Ellipsis) },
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
        }
    }
}

/** Shows the 6-digit pairing code until the phone confirms it (PROTOCOL.md 5.2). */
@Composable
fun PairingScreen(vm: SetupViewModel) {
    val pairing by vm.pairing.collectAsStateWithLifecycle()
    val listState = rememberScalingLazyListState()
    ScreenScaffold(scrollState = listState) { contentPadding ->
        ScalingLazyColumn(state = listState, contentPadding = contentPadding, modifier = Modifier.fillMaxWidth()) {
            item { ListHeader { Text(stringResource(R.string.pairing_code)) } }
            when (val p = pairing) {
                PairingUi.Idle, PairingUi.Starting -> item { CircularProgressIndicator(Modifier.size(32.dp)) }
                is PairingUi.Showing -> {
                    item {
                        Text(
                            p.code.chunked(3).joinToString(" "),
                            style = MaterialTheme.typography.displayMedium,
                            textAlign = TextAlign.Center,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                    item {
                        Text(
                            stringResource(R.string.pairing_instructions),
                            style = MaterialTheme.typography.bodySmall,
                            textAlign = TextAlign.Center,
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 8.dp),
                        )
                    }
                }
                PairingUi.Expired -> {
                    item {
                        Text(stringResource(R.string.pairing_expired), textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth())
                    }
                    item { RetryButton(vm) }
                }
                is PairingUi.Failed -> {
                    item {
                        Text(
                            stringResource(p.error),
                            color = MaterialTheme.colorScheme.error,
                            textAlign = TextAlign.Center,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                    item { RetryButton(vm) }
                }
            }
        }
    }
}

@Composable
private fun RetryButton(vm: SetupViewModel) {
    Button(
        onClick = vm::startPairing,
        modifier = Modifier.fillMaxWidth(),
        label = { Text(stringResource(R.string.action_retry)) },
    )
}

