package com.example.watchptt.mobile.ui.onboarding

import androidx.annotation.StringRes
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.example.watchptt.core.protocol.DisplayName
import com.example.watchptt.core.protocol.NUMBER_RANGE
import com.example.watchptt.core.protocol.PROTOCOL_VERSION
import com.example.watchptt.core.protocol.PrivacyPolicy
import com.example.watchptt.core.protocol.RedeemRequest
import com.example.watchptt.core.util.InviteCode
import com.example.watchptt.core.util.ServerUrl
import com.example.watchptt.mobile.R
import com.example.watchptt.mobile.data.Session
import com.example.watchptt.mobile.ui.common.errorMessage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

enum class OnboardingStep { SERVER, POLICY, REGISTER }

data class OnboardingUi(
    val step: OnboardingStep = OnboardingStep.SERVER,
    val serverInput: String = ServerUrl.DEFAULT,
    val serverUrl: String? = null,
    val serverVersion: String? = null,
    val policy: PrivacyPolicy? = null,
    val policyAccepted: Boolean = false,
    val code: String = "",
    val displayName: String = "",
    val number: String = "",
    val numberAvailable: Boolean? = null,
    val busy: Boolean = false,
    @param:StringRes val error: Int? = null,
)

/** First start: server URL, privacy policy, invite code, name and call number (ARCHITECTURE 5). */
class OnboardingViewModel(private val session: Session) : ViewModel() {
    private val _ui = MutableStateFlow(OnboardingUi(serverInput = session.state.value?.serverUrl ?: ServerUrl.DEFAULT))
    val ui: StateFlow<OnboardingUi> = _ui.asStateFlow()

    fun setServerInput(v: String) = _ui.update { it.copy(serverInput = v, error = null) }
    fun setPolicyAccepted(v: Boolean) = _ui.update { it.copy(policyAccepted = v) }
    fun setCode(v: String) = _ui.update { it.copy(code = InviteCode.formatPartial(v), numberAvailable = null, error = null) }
    fun setDisplayName(v: String) = _ui.update { it.copy(displayName = v.take(DisplayName.MAX_LENGTH + 8), error = null) }
    fun setNumber(v: String) = _ui.update { it.copy(number = v.filter(Char::isDigit).take(3), numberAvailable = null, error = null) }

    fun back() = _ui.update {
        when (it.step) {
            OnboardingStep.SERVER -> it
            OnboardingStep.POLICY -> it.copy(step = OnboardingStep.SERVER, error = null)
            OnboardingStep.REGISTER -> it.copy(step = OnboardingStep.POLICY, error = null)
        }
    }

    fun connect() {
        val url = ServerUrl.normalize(_ui.value.serverInput, session.allowCleartextLoopback)
        if (url == null) {
            _ui.update { it.copy(error = R.string.error_invalid_server_url) }
            return
        }
        launchBusy {
            val api = session.publicApi(url)
            val status = api.serverStatus()
            if (status.protocol != PROTOCOL_VERSION) {
                _ui.update { it.copy(error = R.string.error_protocol_mismatch) }
                return@launchBusy
            }
            val policy = api.privacyPolicy()
            _ui.update {
                it.copy(
                    step = OnboardingStep.POLICY,
                    serverUrl = url,
                    serverInput = url,
                    serverVersion = status.version,
                    policy = policy,
                    policyAccepted = false,
                )
            }
        }
    }

    fun continueAfterPolicy() {
        if (_ui.value.policyAccepted) _ui.update { it.copy(step = OnboardingStep.REGISTER, error = null) }
    }

    fun checkNumber() {
        val s = _ui.value
        val url = s.serverUrl ?: return
        val code = InviteCode.normalizeForDisplay(s.code) ?: return fail(R.string.error_code_format)
        val number = s.number.toIntOrNull()?.takeIf { it in NUMBER_RANGE } ?: return fail(R.string.error_number_range)
        launchBusy {
            val result = session.publicApi(url).checkNumber(code, number)
            _ui.update { it.copy(numberAvailable = result.available) }
        }
    }

    fun register() {
        val s = _ui.value
        val url = s.serverUrl ?: return
        val policy = s.policy ?: return
        val code = InviteCode.normalizeForDisplay(s.code) ?: return fail(R.string.error_code_format)
        val name = DisplayName.normalize(s.displayName) ?: return fail(R.string.error_display_name)
        val number = s.number.toIntOrNull()?.takeIf { it in NUMBER_RANGE } ?: return fail(R.string.error_number_range)
        launchBusy {
            val result = session.publicApi(url).redeem(RedeemRequest(code, name, number, policy.version, session.deviceInfo))
            session.signedIn(url, result)
            // Start from a clean form if the user signs out later.
            _ui.value = OnboardingUi(serverInput = url, busy = true)
        }
    }

    private fun fail(@StringRes error: Int) = _ui.update { it.copy(error = error) }

    private fun launchBusy(block: suspend () -> Unit) {
        if (_ui.value.busy) return
        _ui.update { it.copy(busy = true, error = null) }
        viewModelScope.launch {
            try {
                block()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                _ui.update { it.copy(error = errorMessage(e)) }
            } finally {
                _ui.update { it.copy(busy = false) }
            }
        }
    }
}
