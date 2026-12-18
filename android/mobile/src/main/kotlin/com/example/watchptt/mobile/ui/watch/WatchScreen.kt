package com.example.watchptt.mobile.ui.watch

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.example.watchptt.mobile.R
import com.example.watchptt.mobile.ui.common.ErrorText
import com.example.watchptt.mobile.ui.common.SubScreen
import com.example.watchptt.mobile.ui.common.appViewModel

@Composable
fun WatchScreen(onBack: () -> Unit) {
    val vm = appViewModel { WatchViewModel(it.session, it.watchProvisioner) }
    val watches by vm.watches.collectAsStateWithLifecycle()
    val selected by vm.selectedWatch.collectAsStateWithLifecycle()
    val unavailable by vm.wearableUnavailable.collectAsStateWithLifecycle()
    val sentTo by vm.transferSentTo.collectAsStateWithLifecycle()
    val paired by vm.paired.collectAsStateWithLifecycle()
    val busy by vm.busy.collectAsStateWithLifecycle()
    val error by vm.error.collectAsStateWithLifecycle()
    var code by rememberSaveable { mutableStateOf("") }

    SubScreen(stringResource(R.string.watch_title), busy, onBack, onRefresh = vm::refreshWatches) { padding ->
        Column(
            Modifier
                .verticalScroll(rememberScrollState())
                .imePadding()
                .padding(padding)
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            ErrorText(error)

            Card(Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(painterResource(R.drawable.ic_watch), contentDescription = null)
                        Text(
                            stringResource(R.string.watch_transfer_title),
                            style = MaterialTheme.typography.titleMedium,
                            modifier = Modifier.padding(start = 8.dp),
                        )
                    }
                    Text(stringResource(R.string.watch_transfer_hint), style = MaterialTheme.typography.bodyMedium)
                    val list = watches
                    when {
                        unavailable -> Text(stringResource(R.string.watch_wearable_unavailable), color = MaterialTheme.colorScheme.error)
                        list == null -> Text(stringResource(R.string.watch_searching))
                        list.isEmpty() -> Text(stringResource(R.string.watch_none_found))
                        else -> {
                            if (list.size > 1) Text(stringResource(R.string.watch_select_hint), style = MaterialTheme.typography.bodyMedium)
                            Column(Modifier.selectableGroup()) {
                                list.forEach { node ->
                                    Row(
                                        Modifier
                                            .fillMaxWidth()
                                            .selectable(
                                                selected = node.id == selected,
                                                onClick = { vm.selectWatch(node.id) },
                                                role = Role.RadioButton,
                                            )
                                            .padding(vertical = 4.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        RadioButton(selected = node.id == selected, onClick = null)
                                        Text(node.name, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.padding(start = 8.dp))
                                    }
                                }
                            }
                        }
                    }
                    Button(
                        onClick = vm::transfer,
                        enabled = !busy && list.orEmpty().any { it.id == selected },
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Text(stringResource(R.string.action_transfer))
                    }
                    sentTo?.let {
                        Text(stringResource(R.string.watch_transfer_sent, it), color = MaterialTheme.colorScheme.primary)
                    }
                }
            }

            Card(Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(stringResource(R.string.watch_pairing_title), style = MaterialTheme.typography.titleMedium)
                    Text(stringResource(R.string.watch_pairing_hint), style = MaterialTheme.typography.bodyMedium)
                    OutlinedTextField(
                        value = code,
                        onValueChange = { v -> code = v.filter(Char::isDigit).take(WatchViewModel.PAIRING_CODE_LENGTH) },
                        label = { Text(stringResource(R.string.label_pairing_code)) },
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword),
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Button(
                        onClick = { vm.confirmPairing(code) },
                        enabled = !busy && code.length == WatchViewModel.PAIRING_CODE_LENGTH,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Text(stringResource(R.string.action_confirm_pairing))
                    }
                    paired?.let {
                        Text(stringResource(R.string.watch_paired, it), color = MaterialTheme.colorScheme.primary)
                    }
                }
            }
        }
    }
}
