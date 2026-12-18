package com.example.watchptt.mobile.ui.watch

import com.example.watchptt.mobile.R
import com.example.watchptt.mobile.data.Session
import com.example.watchptt.mobile.data.WatchNode
import com.example.watchptt.mobile.data.WatchProvisioner
import com.example.watchptt.mobile.ui.common.TaskViewModel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * "Uhr verbinden": automatic transfer over the Wear OS Data Layer (PROTOCOL.md 5.1) or
 * confirming the pairing code shown by any watch (5.2).
 */
class WatchViewModel(private val session: Session, private val provisioner: WatchProvisioner) : TaskViewModel() {
    /** Reachable watches with the app installed; null until the first lookup finished. */
    private val _watches = MutableStateFlow<List<WatchNode>?>(null)
    val watches: StateFlow<List<WatchNode>?> = _watches.asStateFlow()

    /** The Wearable API is not available on this phone (no Wear OS companion app). */
    private val _wearableUnavailable = MutableStateFlow(false)
    val wearableUnavailable: StateFlow<Boolean> = _wearableUnavailable.asStateFlow()

    /**
     * Node id of the watch the automatic transfer goes to. An enroll code can be redeemed only
     * once, so it is sent to exactly one watch; preselected when only one is reachable.
     */
    private val _selectedWatch = MutableStateFlow<String?>(null)
    val selectedWatch: StateFlow<String?> = _selectedWatch.asStateFlow()

    /** Name of the watch the enrolment was sent to. */
    private val _transferSentTo = MutableStateFlow<String?>(null)
    val transferSentTo: StateFlow<String?> = _transferSentTo.asStateFlow()

    /** Name of the watch confirmed with a pairing code. */
    private val _paired = MutableStateFlow<String?>(null)
    val paired: StateFlow<String?> = _paired.asStateFlow()

    init {
        refreshWatches()
    }

    fun refreshWatches() = task {
        val list = try {
            provisioner.reachableWatches().also { _wearableUnavailable.value = false }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            _wearableUnavailable.value = true
            emptyList()
        }
        _watches.value = list
        val selected = _selectedWatch.value
        if (selected == null || list.none { it.id == selected }) {
            _selectedWatch.value = list.singleOrNull()?.id
        }
    }

    fun selectWatch(nodeId: String) {
        _selectedWatch.value = nodeId
    }

    /** Sends a new one-time enroll code to the selected watch. */
    fun transfer() {
        val watch = _watches.value.orEmpty().firstOrNull { it.id == _selectedWatch.value } ?: return
        val serverUrl = session.state.value?.serverUrl ?: return
        task {
            _transferSentTo.value = null
            val code = session.call { it.createEnrollCode() }
            try {
                provisioner.sendProvisioning(serverUrl, code.enrollCode, watch.id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                setError(R.string.error_wearable)
                return@task
            }
            _transferSentTo.value = watch.name
        }
    }

    fun confirmPairing(input: String) {
        // PROTOCOL.md 1: six ASCII digits (the server rejects other Unicode digits,
        // so those are mapped to their ASCII value).
        val code = input.mapNotNull { c -> Character.digit(c, 10).takeIf { it >= 0 }?.let { '0' + it } }.joinToString("")
        if (code.length != PAIRING_CODE_LENGTH) return setError(R.string.error_pairing_code_format)
        task {
            _paired.value = null
            val result = session.call { it.confirmPairing(code) }
            _paired.value = result.device.name.ifEmpty { "–" }
        }
    }

    companion object {
        const val PAIRING_CODE_LENGTH = 6
    }
}
