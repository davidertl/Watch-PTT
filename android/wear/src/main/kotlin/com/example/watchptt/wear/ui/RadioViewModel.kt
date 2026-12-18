package com.example.watchptt.wear.ui

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.example.watchptt.core.api.ApiErrors
import com.example.watchptt.core.api.ApiException
import com.example.watchptt.core.protocol.Target
import com.example.watchptt.core.protocol.TargetKind
import com.example.watchptt.core.radio.RadioState
import com.example.watchptt.wear.R
import com.example.watchptt.wear.WearContainer
import com.example.watchptt.wear.data.RadioSettings
import com.example.watchptt.wear.radio.PttResult
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

/** Directory entry of the private target (`GET /v1/directory/:number`). */
sealed interface DirectoryLookup {
    val number: Int

    data class Found(override val number: Int, val name: String, val online: Boolean) : DirectoryLookup
    data class Unknown(override val number: Int) : DirectoryLookup
    data class Unavailable(override val number: Int) : DirectoryLookup
}

/** Which number the 3-digit entry edits. */
enum class NumberSlot { GROUP, PRIVATE, HW_GROUP }

@OptIn(ExperimentalCoroutinesApi::class)
class RadioViewModel(private val container: WearContainer) : ViewModel() {
    private val radio = container.radio

    val settings: StateFlow<RadioSettings?> = container.settings.state
    val isOn = radio.isOn
    val state = radio.state
    val groups = radio.groups
    val calls = radio.calls
    val speakers = radio.speakers
    val transmitting = radio.transmitting
    val offReason = radio.offReason
    val notices = radio.notices

    /** Name and reachability of the private target, refreshed every 30 s while visible. */
    val directory: StateFlow<DirectoryLookup?> = container.settings.state
        .map { it?.privateNumber }
        .distinctUntilChanged()
        .flatMapLatest { number ->
            if (number == null) {
                flowOf<DirectoryLookup?>(null)
            } else {
                flow<DirectoryLookup?> {
                    while (true) {
                        emit(lookup(number))
                        delay(DIRECTORY_REFRESH_MS)
                    }
                }
            }
        }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), null)

    private suspend fun lookup(number: Int): DirectoryLookup = try {
        val entry = container.account.call { it.directory(number) }
        DirectoryLookup.Found(number, entry.displayName, entry.online)
    } catch (e: CancellationException) {
        throw e
    } catch (e: ApiException) {
        if (e.code == ApiErrors.NOT_FOUND) DirectoryLookup.Unknown(number) else DirectoryLookup.Unavailable(number)
    } catch (e: Exception) {
        DirectoryLookup.Unavailable(number)
    }

    fun select(kind: TargetKind) = viewModelScope.launch {
        container.settings.update { it.copy(target = kind) }
    }

    /** This user's own call number (from the radio session, else from the stored sign-in). */
    private fun ownNumber(): Int? =
        (radio.state.value as? RadioState.Connected)?.user?.callNumber ?: container.account.state.value?.user?.callNumber

    /** Checks an entered number; returns an error message resource or null if it can be used. */
    fun validateNumber(slot: NumberSlot, number: Int): Int? = when {
        slot == NumberSlot.PRIVATE && number == ownNumber() -> R.string.error_own_number
        else -> null
    }

    /**
     * Stores the picked number and subscribes right away. Picking the same number again retries a
     * `join`/`call_open` that failed before (other settings changes do not repeat it).
     */
    fun setNumber(slot: NumberSlot, number: Int?) = viewModelScope.launch {
        if (number != null && validateNumber(slot, number) != null) return@launch
        container.settings.update {
            when (slot) {
                NumberSlot.GROUP -> it.copy(group = number ?: it.group)
                NumberSlot.PRIVATE -> it.copy(privateNumber = number, target = if (number != null) TargetKind.PRIVATE else TargetKind.GROUP)
                NumberSlot.HW_GROUP -> it.copy(hwGroup = number)
            }
        }
        if (number != null) {
            when (slot) {
                NumberSlot.GROUP, NumberSlot.HW_GROUP -> radio.subscribeGroup(number)
                NumberSlot.PRIVATE -> radio.subscribeCall(number)
            }
        }
    }

    /** Hold-to-talk on the screen button: transmits to the selected target. */
    fun pttDown(): PttResult {
        val s = settings.value ?: return PttResult.RADIO_OFF
        val target = if (s.target == TargetKind.PRIVATE && s.privateNumber != null) {
            Target.call(s.privateNumber)
        } else {
            Target.group(s.group)
        }
        return radio.pttDown(target)
    }

    fun pttUp() = radio.pttUp()

    companion object {
        private const val DIRECTORY_REFRESH_MS = 30_000L
    }
}
