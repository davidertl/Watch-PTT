package com.example.watchptt.wear.ui

import android.app.RemoteInput
import android.content.Intent
import android.view.inputmethod.EditorInfo
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.StringRes
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import androidx.wear.input.RemoteInputIntentHelper
import androidx.wear.input.wearableExtender
import com.example.watchptt.core.api.ApiErrors
import com.example.watchptt.core.api.ApiException
import com.example.watchptt.wear.R
import com.example.watchptt.wear.WearApp
import com.example.watchptt.wear.WearContainer
import java.io.IOException

/** Creates a ViewModel with access to the [WearContainer]. */
@Composable
inline fun <reified VM : ViewModel> wearViewModel(crossinline create: (WearContainer) -> VM): VM {
    val app = LocalContext.current.applicationContext as WearApp
    return viewModel(factory = viewModelFactory { initializer { create(app.container) } })
}

/** Maps API and network errors to short localized messages. */
@StringRes
fun errorMessage(t: Throwable): Int = when (t) {
    is ApiException -> when {
        t.code == ApiErrors.INVALID_CODE -> R.string.error_invalid_code
        t.code == ApiErrors.CODE_EXPIRED -> R.string.error_code_expired
        t.code == ApiErrors.CODE_USED -> R.string.error_code_used
        t.isUnauthorized -> R.string.error_unauthorized
        t.code == ApiErrors.BANNED -> R.string.error_banned
        t.code == ApiErrors.POLICY_REQUIRED -> R.string.error_policy_required
        t.code == ApiErrors.NOT_FOUND -> R.string.error_not_found
        t.code == ApiErrors.RATE_LIMITED -> R.string.error_rate_limited
        t.code == ApiErrors.HTTPS_REQUIRED -> R.string.error_https_required
        else -> R.string.error_server
    }
    is IOException -> R.string.error_network
    else -> R.string.error_unknown
}

private const val TEXT_INPUT_KEY = "text"

/** Opens the system text input (keyboard/voice) and returns the entered text. */
@Composable
fun rememberTextInput(label: String, onResult: (String) -> Unit): (String) -> Unit {
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val data = result.data ?: return@rememberLauncherForActivityResult
        val text = RemoteInput.getResultsFromIntent(data)?.getCharSequence(TEXT_INPUT_KEY)?.toString()
        if (!text.isNullOrBlank()) onResult(text.trim())
    }
    return { _: String ->
        val input = RemoteInput.Builder(TEXT_INPUT_KEY)
            .setLabel(label)
            .wearableExtender {
                setEmojisAllowed(false)
                setInputActionType(EditorInfo.IME_ACTION_DONE)
            }
            .build()
        val intent: Intent = RemoteInputIntentHelper.createActionRemoteInputIntent()
        RemoteInputIntentHelper.putRemoteInputsExtra(intent, listOf(input))
        launcher.launch(intent)
    }
}
