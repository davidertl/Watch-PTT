package com.example.watchptt.mobile.ui.onboarding

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedCard
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.example.watchptt.mobile.R
import com.example.watchptt.mobile.ui.common.ErrorText
import com.example.watchptt.mobile.ui.common.MarkdownText
import com.example.watchptt.mobile.ui.common.appViewModel

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun OnboardingScreen() {
    val vm = appViewModel { OnboardingViewModel(it.session) }
    val ui by vm.ui.collectAsStateWithLifecycle()
    BackHandler(enabled = ui.step != OnboardingStep.SERVER) { vm.back() }

    val title = when (ui.step) {
        OnboardingStep.SERVER -> R.string.onboarding_server_title
        OnboardingStep.POLICY -> R.string.onboarding_policy_title
        OnboardingStep.REGISTER -> R.string.onboarding_register_title
    }
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(title)) },
                navigationIcon = {
                    if (ui.step != OnboardingStep.SERVER) {
                        IconButton(onClick = vm::back) {
                            Icon(painterResource(R.drawable.ic_arrow_back), contentDescription = stringResource(R.string.action_back))
                        }
                    }
                },
            )
        },
    ) { padding ->
        Column(
            Modifier
                .padding(padding)
                .fillMaxSize()
                .imePadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            when (ui.step) {
                OnboardingStep.SERVER -> ServerStep(ui, vm)
                OnboardingStep.POLICY -> PolicyStep(ui, vm)
                OnboardingStep.REGISTER -> RegisterStep(ui, vm)
            }
            ErrorText(ui.error)
            if (ui.busy) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) {
                    CircularProgressIndicator(Modifier.size(32.dp))
                }
            }
        }
    }
}

@Composable
private fun ServerStep(ui: OnboardingUi, vm: OnboardingViewModel) {
    Text(stringResource(R.string.onboarding_welcome), style = MaterialTheme.typography.headlineSmall)
    Text(stringResource(R.string.onboarding_server_hint), style = MaterialTheme.typography.bodyMedium)
    OutlinedTextField(
        value = ui.serverInput,
        onValueChange = vm::setServerInput,
        label = { Text(stringResource(R.string.label_server_url)) },
        singleLine = true,
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Go),
        modifier = Modifier.fillMaxWidth(),
    )
    Button(onClick = vm::connect, enabled = !ui.busy, modifier = Modifier.fillMaxWidth()) {
        Text(stringResource(R.string.action_connect))
    }
}

@Composable
private fun PolicyStep(ui: OnboardingUi, vm: OnboardingViewModel) {
    val policy = ui.policy ?: return
    Text(stringResource(R.string.onboarding_policy_hint, policy.version), style = MaterialTheme.typography.bodyMedium)
    OutlinedCard(Modifier.fillMaxWidth()) {
        MarkdownText(policy.text, Modifier.padding(16.dp))
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Checkbox(checked = ui.policyAccepted, onCheckedChange = vm::setPolicyAccepted)
        Spacer(Modifier.size(4.dp))
        Text(stringResource(R.string.onboarding_policy_accept), style = MaterialTheme.typography.bodyMedium)
    }
    Button(onClick = vm::continueAfterPolicy, enabled = ui.policyAccepted, modifier = Modifier.fillMaxWidth()) {
        Text(stringResource(R.string.action_continue))
    }
}

@Composable
private fun RegisterStep(ui: OnboardingUi, vm: OnboardingViewModel) {
    Text(stringResource(R.string.onboarding_register_hint), style = MaterialTheme.typography.bodyMedium)
    OutlinedTextField(
        value = ui.code,
        onValueChange = vm::setCode,
        label = { Text(stringResource(R.string.label_invite_code)) },
        placeholder = { Text("XXXX-XXXX-XXXX") },
        singleLine = true,
        keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, keyboardType = KeyboardType.Ascii, autoCorrectEnabled = false),
        modifier = Modifier.fillMaxWidth(),
    )
    OutlinedTextField(
        value = ui.displayName,
        onValueChange = vm::setDisplayName,
        label = { Text(stringResource(R.string.label_display_name)) },
        supportingText = { Text(stringResource(R.string.hint_display_name)) },
        singleLine = true,
        keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Words),
        modifier = Modifier.fillMaxWidth(),
    )
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        OutlinedTextField(
            value = ui.number,
            onValueChange = vm::setNumber,
            label = { Text(stringResource(R.string.label_call_number)) },
            supportingText = {
                Text(
                    when (ui.numberAvailable) {
                        true -> stringResource(R.string.number_available)
                        false -> stringResource(R.string.number_taken)
                        null -> stringResource(R.string.hint_call_number)
                    },
                    color = when (ui.numberAvailable) {
                        false -> MaterialTheme.colorScheme.error
                        true -> MaterialTheme.colorScheme.primary
                        null -> MaterialTheme.colorScheme.onSurfaceVariant
                    },
                )
            },
            singleLine = true,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword),
            modifier = Modifier.weight(1f),
        )
        OutlinedButton(onClick = vm::checkNumber, enabled = !ui.busy && ui.number.length == 3) {
            Text(stringResource(R.string.action_check))
        }
    }
    Button(
        onClick = vm::register,
        enabled = !ui.busy && ui.number.length == 3 && ui.displayName.isNotBlank() && ui.code.length == 14,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Text(stringResource(R.string.action_register))
    }
}
