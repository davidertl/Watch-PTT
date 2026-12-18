package com.example.watchptt.mobile.ui.devices

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.example.watchptt.core.protocol.Device
import com.example.watchptt.core.protocol.Platform
import com.example.watchptt.mobile.R
import com.example.watchptt.mobile.ui.common.ErrorText
import com.example.watchptt.mobile.ui.common.SubScreen
import com.example.watchptt.mobile.ui.common.appViewModel
import com.example.watchptt.mobile.ui.common.formatTime
import com.example.watchptt.mobile.ui.home.ConfirmDialog

@Composable
fun DevicesScreen(onBack: () -> Unit) {
    val vm = appViewModel { DevicesViewModel(it.session) }
    val devices by vm.devices.collectAsStateWithLifecycle()
    val busy by vm.busy.collectAsStateWithLifecycle()
    val error by vm.error.collectAsStateWithLifecycle()
    var revokeId by rememberSaveable { mutableStateOf<String?>(null) }

    SubScreen(stringResource(R.string.devices_title), busy, onBack, onRefresh = vm::refresh) { padding ->
        ErrorText(error, Modifier.padding(16.dp))
        LazyColumn(Modifier.fillMaxSize(), contentPadding = padding) {
            val list = devices.orEmpty()
            if (devices != null && list.isEmpty()) {
                item { Text(stringResource(R.string.devices_empty), Modifier.padding(16.dp)) }
            }
            items(list, key = { it.id }) { device ->
                DeviceRow(device, onRevoke = { revokeId = device.id })
            }
        }
    }

    val target = devices?.firstOrNull { it.id == revokeId }
    if (target != null) {
        ConfirmDialog(
            title = R.string.devices_revoke_title,
            text = if (target.current) R.string.devices_revoke_current_text else R.string.devices_revoke_text,
            confirm = R.string.action_revoke,
            onConfirm = { revokeId = null; vm.revoke(target) },
            onDismiss = { revokeId = null },
        )
    }
}

@Composable
private fun DeviceRow(device: Device, onRevoke: () -> Unit) {
    ListItem(
        leadingContent = {
            Icon(
                painterResource(if (device.platform == Platform.WEAROS || device.platform == Platform.WATCHOS) R.drawable.ic_watch else R.drawable.ic_devices),
                contentDescription = null,
            )
        },
        supportingContent = {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(stringResource(platformLabel(device.platform)), style = MaterialTheme.typography.bodySmall)
                Text(stringResource(R.string.devices_created, formatTime(device.createdAt)), style = MaterialTheme.typography.bodySmall)
                Text(stringResource(R.string.devices_last_used, formatTime(device.lastUsedAt)), style = MaterialTheme.typography.bodySmall)
            }
        },
        trailingContent = {
            IconButton(onClick = onRevoke) {
                Icon(painterResource(R.drawable.ic_delete), contentDescription = stringResource(R.string.action_revoke))
            }
        },
    ) {
        Text(if (device.current) stringResource(R.string.devices_this_device, device.name) else device.name.ifEmpty { "–" })
    }
}

private fun platformLabel(platform: Platform?): Int = when (platform) {
    Platform.IOS -> R.string.platform_ios
    Platform.ANDROID -> R.string.platform_android
    Platform.WATCHOS -> R.string.platform_watchos
    Platform.WEAROS -> R.string.platform_wearos
    null -> R.string.platform_unknown
}
