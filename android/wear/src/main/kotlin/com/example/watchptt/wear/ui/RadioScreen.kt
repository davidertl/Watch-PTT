package com.example.watchptt.wear.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.wear.compose.foundation.lazy.ScalingLazyColumn
import androidx.wear.compose.foundation.lazy.rememberScalingLazyListState
import androidx.wear.compose.material3.Button
import androidx.wear.compose.material3.ButtonDefaults
import androidx.wear.compose.material3.Icon
import androidx.wear.compose.material3.MaterialTheme
import androidx.wear.compose.material3.ScreenScaffold
import androidx.wear.compose.material3.SwitchButton
import androidx.wear.compose.material3.Text
import com.example.watchptt.core.protocol.TargetKind
import com.example.watchptt.core.radio.RadioState
import com.example.watchptt.wear.R
import com.example.watchptt.wear.data.RadioSettings
import com.example.watchptt.wear.radio.PttResult
import com.example.watchptt.wear.radio.RadioNotice
import com.example.watchptt.wear.radio.RadioOffReason
import com.example.watchptt.wear.radio.RxSource
import com.example.watchptt.wear.radio.Speaker
import kotlinx.coroutines.delay

/** Main radio screen (ARCHITECTURE 4.2). */
@Composable
fun RadioScreen(
    vm: RadioViewModel,
    onToggleRadio: (Boolean) -> Unit,
    onEditNumber: (NumberSlot) -> Unit,
    onOpenSettings: () -> Unit,
) {
    val settings by vm.settings.collectAsStateWithLifecycle()
    val on by vm.isOn.collectAsStateWithLifecycle()
    val state by vm.state.collectAsStateWithLifecycle()
    val groups by vm.groups.collectAsStateWithLifecycle()
    val calls by vm.calls.collectAsStateWithLifecycle()
    val speakers by vm.speakers.collectAsStateWithLifecycle()
    val transmitting by vm.transmitting.collectAsStateWithLifecycle()
    val offReason by vm.offReason.collectAsStateWithLifecycle()
    val directory by vm.directory.collectAsStateWithLifecycle()
    var notice by remember { mutableStateOf<Int?>(null) }

    LaunchedEffect(vm) {
        vm.notices.collect { notice = noticeText(it) }
    }
    LaunchedEffect(notice) {
        if (notice != null) {
            delay(2_500)
            notice = null
        }
    }

    val s = settings ?: RadioSettings()
    val listState = rememberScalingLazyListState(initialCenterItemIndex = 2)
    ScreenScaffold(scrollState = listState) { contentPadding ->
        ScalingLazyColumn(
            state = listState,
            contentPadding = contentPadding,
            userScrollEnabled = transmitting == null,
            modifier = Modifier.fillMaxWidth(),
        ) {
            item {
                SwitchButton(
                    checked = on,
                    onCheckedChange = onToggleRadio,
                    modifier = Modifier.fillMaxWidth(),
                    label = { Text(stringResource(R.string.radio_power)) },
                    secondaryLabel = { Text(statusLabel(on, state, offReason), maxLines = 2, overflow = TextOverflow.Ellipsis) },
                )
            }
            item {
                val info = groups[s.group]
                TargetButton(
                    selected = s.target == TargetKind.GROUP,
                    label = stringResource(R.string.row_group, s.group),
                    secondary = when {
                        !on -> stringResource(R.string.row_group_hint)
                        info?.joined == true -> pluralStringResource(R.plurals.listeners, info.listeners, info.listeners)
                        else -> stringResource(R.string.status_connecting)
                    },
                    onClick = { vm.select(TargetKind.GROUP) },
                    onLongClick = { onEditNumber(NumberSlot.GROUP) },
                )
            }
            item {
                val number = s.privateNumber
                val call = number?.let { calls[it] }
                TargetButton(
                    selected = s.target == TargetKind.PRIVATE && number != null,
                    label = if (number != null) stringResource(R.string.row_private, number) else stringResource(R.string.row_private_none),
                    secondary = privateSecondary(number, call?.name, call?.online, directory),
                    onClick = { if (number != null) vm.select(TargetKind.PRIVATE) else onEditNumber(NumberSlot.PRIVATE) },
                    onLongClick = { onEditNumber(NumberSlot.PRIVATE) },
                )
            }
            item {
                val targetLabel = if (s.target == TargetKind.PRIVATE && s.privateNumber != null) {
                    stringResource(R.string.row_private, s.privateNumber)
                } else {
                    stringResource(R.string.row_group, s.group)
                }
                PttButton(
                    enabled = on,
                    transmitting = transmitting != null,
                    label = if (transmitting != null) stringResource(R.string.ptt_transmitting) else stringResource(R.string.ptt_hold),
                    targetLabel = targetLabel,
                    onDown = { vm.pttDown() },
                    onUp = vm::pttUp,
                )
            }
            notice?.let { res ->
                item {
                    Text(
                        stringResource(res),
                        color = MaterialTheme.colorScheme.error,
                        textAlign = TextAlign.Center,
                        style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
            }
            if (speakers.isEmpty()) {
                item {
                    Text(
                        stringResource(if (on) R.string.rx_idle else R.string.rx_off),
                        textAlign = TextAlign.Center,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
            } else {
                speakers.forEach { speaker ->
                    item { SpeakerRow(speaker) }
                }
            }
            item {
                Button(
                    onClick = onOpenSettings,
                    modifier = Modifier.fillMaxWidth(),
                    colors = ButtonDefaults.filledTonalButtonColors(),
                    icon = { Icon(painterResource(R.drawable.ic_settings), contentDescription = null) },
                    label = { Text(stringResource(R.string.settings_title)) },
                )
            }
        }
    }
}

@Composable
private fun TargetButton(selected: Boolean, label: String, secondary: String, onClick: () -> Unit, onLongClick: () -> Unit) {
    Button(
        onClick = onClick,
        onLongClick = onLongClick,
        onLongClickLabel = stringResource(R.string.action_change_number),
        modifier = Modifier.fillMaxWidth(),
        colors = if (selected) ButtonDefaults.buttonColors() else ButtonDefaults.filledTonalButtonColors(),
        icon = if (selected) {
            { Icon(painterResource(R.drawable.ic_target), contentDescription = stringResource(R.string.target_selected)) }
        } else {
            null
        },
        secondaryLabel = { Text(secondary, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        label = { Text(label, maxLines = 1) },
    )
}

/** Big round hold-to-talk button: pressed = transmitting. */
@Composable
private fun PttButton(
    enabled: Boolean,
    transmitting: Boolean,
    label: String,
    targetLabel: String,
    onDown: () -> PttResult,
    onUp: () -> Unit,
) {
    val down by rememberUpdatedState(onDown)
    val up by rememberUpdatedState(onUp)
    val colors = MaterialTheme.colorScheme
    val background = when {
        transmitting -> colors.error
        enabled -> colors.primary
        else -> colors.surfaceContainer
    }
    val content = when {
        transmitting -> colors.onError
        enabled -> colors.onPrimary
        else -> colors.onSurfaceVariant
    }
    val description = stringResource(R.string.ptt_description, targetLabel)
    Box(
        modifier = Modifier
            .padding(vertical = 4.dp)
            .size(112.dp)
            .clip(CircleShape)
            .background(background)
            .semantics {
                role = Role.Button
                contentDescription = description
            }
            .pointerInput(enabled) {
                if (!enabled) return@pointerInput
                detectTapGestures(
                    onPress = {
                        val started = down() == PttResult.STARTED
                        try {
                            tryAwaitRelease()
                        } finally {
                            if (started) up()
                        }
                    },
                )
            },
        contentAlignment = Alignment.Center,
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Icon(painterResource(R.drawable.ic_mic), contentDescription = null, tint = content, modifier = Modifier.size(32.dp))
            Text(label, color = content, style = MaterialTheme.typography.labelMedium, textAlign = TextAlign.Center)
            Text(targetLabel, color = content, style = MaterialTheme.typography.labelSmall, textAlign = TextAlign.Center)
        }
    }
}

@Composable
private fun SpeakerRow(speaker: Speaker) {
    val source = when (speaker.source) {
        RxSource.GROUP -> stringResource(R.string.source_group, speaker.group ?: 0)
        RxSource.HW_GROUP -> stringResource(R.string.source_hw_group, speaker.group ?: 0)
        RxSource.PRIVATE -> stringResource(R.string.source_private)
    }
    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
        Text(
            stringResource(R.string.speaker_name, speaker.name.ifEmpty { "?" }, speaker.number),
            style = MaterialTheme.typography.titleSmall,
            color = MaterialTheme.colorScheme.primary,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        Text(source, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun statusLabel(on: Boolean, state: RadioState, offReason: RadioOffReason?): String {
    if (!on) {
        return when (offReason) {
            RadioOffReason.KICKED_REPLACED -> stringResource(R.string.off_replaced)
            RadioOffReason.POLICY_REQUIRED -> stringResource(R.string.off_policy)
            RadioOffReason.PROTOCOL_UNSUPPORTED -> stringResource(R.string.off_protocol)
            RadioOffReason.AUTH_FAILED -> stringResource(R.string.off_auth)
            RadioOffReason.SIGNED_OUT, null -> stringResource(R.string.status_off)
        }
    }
    return when (state) {
        is RadioState.Connected -> stringResource(R.string.status_connected)
        is RadioState.Reconnecting -> stringResource(R.string.status_reconnecting)
        else -> stringResource(R.string.status_connecting)
    }
}

@Composable
private fun privateSecondary(number: Int?, callName: String?, callOnline: Boolean?, directory: DirectoryLookup?): String {
    if (number == null) return stringResource(R.string.row_private_hint)
    val entry = directory?.takeIf { it.number == number }
    val name = callName?.takeIf { it.isNotEmpty() } ?: (entry as? DirectoryLookup.Found)?.name
    val online = (entry as? DirectoryLookup.Found)?.online ?: callOnline
    return when {
        entry is DirectoryLookup.Unknown -> stringResource(R.string.private_unknown)
        name == null -> "…"
        online == true -> stringResource(R.string.private_online, name)
        online == false -> stringResource(R.string.private_offline, name)
        else -> name
    }
}

private fun noticeText(notice: RadioNotice): Int = when (notice) {
    is RadioNotice.TxRejected -> when (notice.result) {
        PttResult.RADIO_OFF -> R.string.notice_radio_off
        PttResult.NOT_CONNECTED -> R.string.notice_not_connected
        PttResult.NO_CHANNEL -> R.string.notice_no_channel
        PttResult.NO_PERMISSION -> R.string.notice_no_mic
        PttResult.BUSY, PttResult.STARTED -> R.string.notice_busy
    }
    is RadioNotice.TxInterrupted -> R.string.notice_tx_interrupted
    is RadioNotice.CallFailed -> R.string.notice_call_failed
    is RadioNotice.GroupFailed -> R.string.notice_group_failed
}
