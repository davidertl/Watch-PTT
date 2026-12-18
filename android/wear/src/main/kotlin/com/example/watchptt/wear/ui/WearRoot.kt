package com.example.watchptt.wear.ui

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.wear.compose.material3.AppScaffold
import androidx.wear.compose.material3.CircularProgressIndicator
import androidx.wear.compose.material3.MaterialTheme
import androidx.wear.compose.navigation.SwipeDismissableNavHost
import androidx.wear.compose.navigation.composable
import androidx.wear.compose.navigation.rememberSwipeDismissableNavController
import com.example.watchptt.wear.R
import com.example.watchptt.wear.WearContainer
import com.example.watchptt.wear.data.RadioSettings

private object Routes {
    const val SETUP = "setup"
    const val PAIRING = "pairing"
    const val RADIO = "radio"
    const val SETTINGS = "settings"
    const val NUMBER_GROUP = "number_group"
    const val NUMBER_PRIVATE = "number_private"
    const val NUMBER_HW = "number_hw"
}

@Composable
fun WearRoot(container: WearContainer, hasHwButton: Boolean, onToggleRadio: (Boolean) -> Unit) {
    MaterialTheme {
        AppScaffold {
            val account by container.account.state.collectAsStateWithLifecycle()
            val current = account
            when {
                current == null -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                !current.signedIn -> SetupNavigation()
                else -> RadioNavigation(hasHwButton, onToggleRadio)
            }
        }
    }
}

@Composable
private fun SetupNavigation() {
    val vm = wearViewModel { SetupViewModel(it) }
    val nav = rememberSwipeDismissableNavController()
    SwipeDismissableNavHost(navController = nav, startDestination = Routes.SETUP) {
        composable(Routes.SETUP) {
            SetupScreen(vm, onPairing = {
                vm.startPairing()
                nav.navigate(Routes.PAIRING)
            })
        }
        composable(Routes.PAIRING) {
            DisposableEffect(Unit) { onDispose { vm.cancelPairing() } }
            PairingScreen(vm)
        }
    }
}

@Composable
private fun RadioNavigation(hasHwButton: Boolean, onToggleRadio: (Boolean) -> Unit) {
    val radioVm = wearViewModel { RadioViewModel(it) }
    val settingsVm = wearViewModel { SettingsViewModel(it) }
    val settings by radioVm.settings.collectAsStateWithLifecycle()
    val s = settings ?: RadioSettings()
    val nav = rememberSwipeDismissableNavController()

    fun edit(slot: NumberSlot) = nav.navigate(
        when (slot) {
            NumberSlot.GROUP -> Routes.NUMBER_GROUP
            NumberSlot.PRIVATE -> Routes.NUMBER_PRIVATE
            NumberSlot.HW_GROUP -> Routes.NUMBER_HW
        },
    )

    SwipeDismissableNavHost(navController = nav, startDestination = Routes.RADIO) {
        composable(Routes.RADIO) {
            RadioScreen(
                vm = radioVm,
                onToggleRadio = onToggleRadio,
                onEditNumber = ::edit,
                onOpenSettings = { nav.navigate(Routes.SETTINGS) },
            )
        }
        composable(Routes.SETTINGS) {
            SettingsScreen(settingsVm, hasHwButton, onEditHwGroup = { edit(NumberSlot.HW_GROUP) })
        }
        composable(Routes.NUMBER_GROUP) {
            NumberPickerScreen(stringResource(R.string.pick_group), s.group) {
                radioVm.setNumber(NumberSlot.GROUP, it)
                nav.popBackStack()
            }
        }
        composable(Routes.NUMBER_PRIVATE) {
            NumberPickerScreen(
                title = stringResource(R.string.pick_private),
                initial = s.privateNumber ?: 100,
                validate = { radioVm.validateNumber(NumberSlot.PRIVATE, it) },
            ) {
                radioVm.setNumber(NumberSlot.PRIVATE, it)
                nav.popBackStack()
            }
        }
        composable(Routes.NUMBER_HW) {
            NumberPickerScreen(stringResource(R.string.pick_hw_group), s.hwGroup ?: s.group) {
                radioVm.setNumber(NumberSlot.HW_GROUP, it)
                nav.popBackStack()
            }
        }
    }
}
