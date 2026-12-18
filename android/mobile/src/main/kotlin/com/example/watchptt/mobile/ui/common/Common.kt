package com.example.watchptt.mobile.ui.common

import androidx.annotation.StringRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import com.example.watchptt.core.api.ApiErrors
import com.example.watchptt.core.api.ApiException
import com.example.watchptt.core.protocol.Role
import com.example.watchptt.mobile.AppContainer
import com.example.watchptt.mobile.R
import com.example.watchptt.mobile.WatchPttApp
import java.io.IOException
import kotlinx.coroutines.launch
import androidx.lifecycle.viewModelScope
import java.text.DateFormat
import java.util.Date

/** Creates a ViewModel with access to the [AppContainer]. */
@Composable
inline fun <reified VM : ViewModel> appViewModel(crossinline create: (AppContainer) -> VM): VM {
    val app = LocalContext.current.applicationContext as WatchPttApp
    return viewModel(factory = viewModelFactory { initializer { create(app.container) } })
}

/** Maps API and network errors to localized messages. */
@StringRes
fun errorMessage(t: Throwable): Int = when (t) {
    is ApiException -> when {
        t.isNumberTaken -> R.string.error_number_taken
        t.code == ApiErrors.INVALID_CODE -> R.string.error_invalid_code
        t.code == ApiErrors.CODE_EXPIRED -> R.string.error_code_expired
        t.code == ApiErrors.CODE_USED -> R.string.error_code_used
        t.isUnauthorized -> R.string.error_unauthorized
        t.code == ApiErrors.BANNED -> R.string.error_banned
        t.code == ApiErrors.FORBIDDEN -> R.string.error_forbidden
        t.code == ApiErrors.POLICY_REQUIRED -> R.string.error_policy_required
        t.code == ApiErrors.NOT_FOUND -> R.string.error_not_found
        t.code == ApiErrors.RATE_LIMITED -> R.string.error_rate_limited
        t.code == ApiErrors.HTTPS_REQUIRED -> R.string.error_https_required
        t.code == ApiErrors.BAD_REQUEST -> R.string.error_bad_request
        else -> R.string.error_server
    }
    is IOException -> R.string.error_network
    else -> R.string.error_unknown
}

@StringRes
fun roleLabel(role: Role): Int = when (role) {
    Role.USER -> R.string.role_user
    Role.MODERATOR -> R.string.role_moderator
    Role.ADMIN -> R.string.role_admin
}

fun formatTime(ms: Long): String =
    if (ms <= 0) "–" else DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(ms))

@Composable
fun ErrorText(@StringRes error: Int?, modifier: Modifier = Modifier) {
    if (error != null) {
        Text(
            text = stringResource(error),
            color = MaterialTheme.colorScheme.error,
            style = MaterialTheme.typography.bodyMedium,
            modifier = modifier,
        )
    }
}

@Composable
fun LoadingBox(modifier: Modifier = Modifier) {
    Box(modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
}

/** Very small Markdown subset renderer for the privacy policy (headings, bullets, paragraphs). */
@Composable
fun MarkdownText(text: String, modifier: Modifier = Modifier) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        text.lines().forEach { raw ->
            val line = raw.trimEnd()
            when {
                line.isBlank() -> Unit
                line.startsWith("#") -> Text(
                    line.trimStart('#').trim(),
                    style = if (line.startsWith("##")) MaterialTheme.typography.titleMedium else MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.fillMaxWidth(),
                )
                line.trimStart().startsWith("- ") || line.trimStart().startsWith("* ") ->
                    Text("•  " + line.trimStart().drop(2).replace("**", ""), style = MaterialTheme.typography.bodyMedium)
                else -> Text(line.replace("**", ""), style = MaterialTheme.typography.bodyMedium)
            }
        }
    }
}

/** ViewModel base with a single "busy" flag and a localized error for one-shot server actions. */
abstract class TaskViewModel : ViewModel() {
    private val _busy = kotlinx.coroutines.flow.MutableStateFlow(false)
    val busy: kotlinx.coroutines.flow.StateFlow<Boolean> = _busy

    private val _error = kotlinx.coroutines.flow.MutableStateFlow<Int?>(null)
    val error: kotlinx.coroutines.flow.StateFlow<Int?> = _error

    fun clearError() {
        _error.value = null
    }

    protected fun setError(@StringRes error: Int?) {
        _error.value = error
    }

    /** Runs [block] unless another task is running; errors are mapped with [errorMessage]. */
    protected fun task(onError: (Throwable) -> Unit = {}, block: suspend () -> Unit) {
        if (_busy.value) return
        _busy.value = true
        _error.value = null
        viewModelScope.launch {
            try {
                block()
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                _error.value = errorMessage(e)
                onError(e)
            } finally {
                _busy.value = false
            }
        }
    }
}
