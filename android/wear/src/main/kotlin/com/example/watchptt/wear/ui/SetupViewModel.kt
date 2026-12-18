package com.example.watchptt.wear.ui

import android.os.SystemClock
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.example.watchptt.core.api.ApiErrors
import com.example.watchptt.core.api.ApiException
import com.example.watchptt.core.protocol.PairingStatus
import com.example.watchptt.core.util.ServerUrl
import com.example.watchptt.wear.R
import com.example.watchptt.wear.WearContainer
import com.example.watchptt.wear.data.ProvisioningStatus
import com.example.watchptt.wear.data.WearAccount
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.io.IOException

/** State of the pairing-code flow (PROTOCOL.md 5.2). */
sealed interface PairingUi {
    data object Idle : PairingUi
    data object Starting : PairingUi
    data class Showing(val code: String, val expiresAt: Long) : PairingUi
    data object Expired : PairingUi
    data class Failed(val error: Int) : PairingUi
}

/** Sign-in of the watch: automatic transfer from the phone, or pairing code. */
class SetupViewModel(private val container: WearContainer) : ViewModel() {
    val account: StateFlow<WearAccount?> = container.account.state
    val provisioning: StateFlow<ProvisioningStatus> = container.enrollment.status

    private val _pairing = MutableStateFlow<PairingUi>(PairingUi.Idle)
    val pairing: StateFlow<PairingUi> = _pairing.asStateFlow()

    private val _error = MutableStateFlow<Int?>(null)
    val error: StateFlow<Int?> = _error.asStateFlow()

    private var pairingJob: Job? = null

    init {
        viewModelScope.launch { container.enrollment.checkPending() }
    }

    fun setServerUrl(input: String) {
        val url = ServerUrl.normalize(input, container.account.allowCleartextLoopback)
        if (url == null) {
            _error.value = R.string.error_invalid_server_url
            return
        }
        _error.value = null
        viewModelScope.launch { container.account.setServerUrl(url) }
    }

    /** Starts a pairing: shows the 6-digit code and polls until the phone confirms it. */
    fun startPairing() {
        pairingJob?.cancel()
        pairingJob = viewModelScope.launch {
            _pairing.value = PairingUi.Starting
            try {
                val serverUrl = container.account.current().serverUrl
                val api = container.account.publicApi(serverUrl)
                val start = api.startPairing(container.account.deviceInfo)
                _pairing.value = PairingUi.Showing(start.code, start.expiresAt)
                val interval = start.pollIntervalMs.coerceIn(MIN_POLL_MS, MAX_POLL_MS)
                // Local deadline on the monotonic clock. expiresAt is server time; the watch clock
                // may be off, so it is only trusted within the protocol's validity (PROTOCOL.md 5.2).
                val remaining = start.expiresAt - System.currentTimeMillis()
                val validMs = if (remaining in 1..PAIRING_VALIDITY_MS) remaining else PAIRING_VALIDITY_MS
                val deadline = SystemClock.elapsedRealtime() + validMs + EXPIRY_GRACE_MS
                while (true) {
                    delay(interval)
                    if (SystemClock.elapsedRealtime() > deadline) {
                        _pairing.value = PairingUi.Expired
                        return@launch
                    }
                    val poll = try {
                        api.pollPairing(start.pairingId)
                    } catch (e: ApiException) {
                        when {
                            // The server no longer knows the pairing.
                            e.code == ApiErrors.NOT_FOUND -> {
                                _pairing.value = PairingUi.Expired
                                return@launch
                            }
                            // Temporary (rate limit, server/proxy error): retry until the deadline.
                            e.httpStatus == HTTP_TOO_MANY_REQUESTS || e.httpStatus >= HTTP_SERVER_ERROR -> continue
                            else -> {
                                _pairing.value = PairingUi.Failed(errorMessage(e))
                                return@launch
                            }
                        }
                    } catch (e: IOException) {
                        // Network hiccup: retry until the deadline.
                        continue
                    }
                    when (poll.status) {
                        PairingStatus.PENDING -> Unit
                        PairingStatus.EXPIRED -> {
                            _pairing.value = PairingUi.Expired
                            return@launch
                        }
                        PairingStatus.APPROVED -> {
                            val result = poll.authResult()
                            if (result == null) {
                                _pairing.value = PairingUi.Failed(R.string.error_server)
                            } else {
                                container.account.signedIn(serverUrl, result)
                                _pairing.value = PairingUi.Idle
                            }
                            return@launch
                        }
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: ApiException) {
                _pairing.value = PairingUi.Failed(errorMessage(e))
            } catch (e: Exception) {
                _pairing.value = PairingUi.Failed(errorMessage(e))
            }
        }
    }

    fun cancelPairing() {
        pairingJob?.cancel()
        pairingJob = null
        _pairing.value = PairingUi.Idle
    }

    companion object {
        private const val MIN_POLL_MS = 1_000L
        private const val MAX_POLL_MS = 10_000L

        /** A pairing code is valid for 5 minutes (PROTOCOL.md 5.2). */
        private const val PAIRING_VALIDITY_MS = 5 * 60_000L

        /** Extra time for the server's own `expired` answer before giving up locally. */
        private const val EXPIRY_GRACE_MS = 30_000L

        private const val HTTP_TOO_MANY_REQUESTS = 429
        private const val HTTP_SERVER_ERROR = 500
    }
}
