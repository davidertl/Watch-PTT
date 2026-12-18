package com.example.watchptt.mobile

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import com.example.watchptt.mobile.data.Session
import com.example.watchptt.mobile.ui.common.LoadingBox
import com.example.watchptt.mobile.ui.devices.DevicesScreen
import com.example.watchptt.mobile.ui.home.HomeScreen
import com.example.watchptt.mobile.ui.invites.InvitesScreen
import com.example.watchptt.mobile.ui.onboarding.OnboardingScreen
import com.example.watchptt.mobile.ui.theme.WatchPttTheme
import com.example.watchptt.mobile.ui.watch.WatchScreen

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        val session = (application as WatchPttApp).container.session
        setContent {
            WatchPttTheme {
                Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                    AppRoot(session)
                }
            }
        }
    }
}

private object Routes {
    const val HOME = "home"
    const val WATCH = "watch"
    const val DEVICES = "devices"
    const val INVITES = "invites"
}

@Composable
private fun AppRoot(session: Session) {
    val account by session.state.collectAsStateWithLifecycle()
    val current = account
    when {
        current == null -> LoadingBox()
        !current.signedIn -> OnboardingScreen()
        else -> MainNavigation()
    }
}

@Composable
private fun MainNavigation() {
    val nav = rememberNavController()
    NavHost(navController = nav, startDestination = Routes.HOME) {
        composable(Routes.HOME) {
            HomeScreen(
                onOpenWatch = { nav.navigate(Routes.WATCH) },
                onOpenDevices = { nav.navigate(Routes.DEVICES) },
                onOpenInvites = { nav.navigate(Routes.INVITES) },
            )
        }
        composable(Routes.WATCH) { WatchScreen(onBack = { nav.popBackStack() }) }
        composable(Routes.DEVICES) { DevicesScreen(onBack = { nav.popBackStack() }) }
        composable(Routes.INVITES) { InvitesScreen(onBack = { nav.popBackStack() }) }
    }
}
