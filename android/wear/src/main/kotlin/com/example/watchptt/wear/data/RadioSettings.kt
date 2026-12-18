package com.example.watchptt.wear.data

import android.content.Context
import com.example.watchptt.core.protocol.NUMBER_RANGE
import com.example.watchptt.core.protocol.TargetKind
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.serialization.Serializable

/** Radio settings chosen on the watch (ARCHITECTURE 4.2). */
@Serializable
data class RadioSettings(
    /** Group call channel (100-999). */
    val group: Int = DEFAULT_GROUP,
    /** Private call target (call number 100-999), or null. */
    val privateNumber: Int? = null,
    /** Group for the hardware button; always monitored while the radio is on. */
    val hwGroup: Int? = null,
    /** Selected transmit target of the on-screen PTT button. */
    val target: TargetKind = TargetKind.GROUP,
    /** Output gain for received speech, 0.0-1.0. */
    val volume: Float = 0.8f,
    /** TX/RX beeps (KRT parity). */
    val tones: Boolean = true,
) {
    companion object {
        const val DEFAULT_GROUP = 100
    }
}

class SettingsRepository(context: Context, scope: CoroutineScope) {
    private val store = EncryptedStore.create(context, "radio_settings.json", RadioSettings.serializer(), RadioSettings(), scope)

    /** null while loading. */
    val state: StateFlow<RadioSettings?> = store.data
        .map<RadioSettings, RadioSettings?> { it }
        .stateIn(scope, SharingStarted.Eagerly, null)

    suspend fun current(): RadioSettings = state.value ?: store.data.first()

    suspend fun update(transform: (RadioSettings) -> RadioSettings) {
        store.updateData { sanitize(transform(it)) }
    }

    private fun sanitize(s: RadioSettings) = s.copy(
        group = s.group.takeIf { it in NUMBER_RANGE } ?: RadioSettings.DEFAULT_GROUP,
        privateNumber = s.privateNumber?.takeIf { it in NUMBER_RANGE },
        hwGroup = s.hwGroup?.takeIf { it in NUMBER_RANGE },
        volume = s.volume.coerceIn(0f, 1f),
        target = if (s.target == TargetKind.PRIVATE && s.privateNumber == null) TargetKind.GROUP else s.target,
    )
}
