package com.example.watchptt.wear.ui

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.view.KeyEvent
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.withStarted
import androidx.wear.input.WearableButtons
import com.example.watchptt.core.protocol.Target
import com.example.watchptt.wear.WearApp
import com.example.watchptt.wear.radio.PttResult
import com.example.watchptt.wear.radio.RadioService
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val container by lazy { (application as WearApp).container }

    /** Multifunction stem keys reported by the device (not the primary power/home key). */
    private var stemKeys: Set<Int> = emptySet()
    private var hwPttActive = false
    private var pendingRadioOn = false

    private val permissionLauncher = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        if (pendingRadioOn) {
            pendingRadioOn = false
            // Without RECORD_AUDIO the radio still receives (send is rejected).
            startRadio()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        stemKeys = detectStemKeys()
        setContent {
            WearRoot(container = container, hasHwButton = stemKeys.isNotEmpty(), onToggleRadio = ::setRadio)
        }
        if (savedInstanceState == null) handleIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleIntent(intent)
    }

    override fun onPause() {
        releaseHwPtt()
        super.onPause()
    }

    private fun handleIntent(intent: Intent?) {
        if (intent?.getBooleanExtra(EXTRA_RADIO_ON, false) == true) setRadio(true)
    }

    private fun setRadio(on: Boolean) {
        if (!on) {
            RadioService.stop(this)
            return
        }
        val missing = REQUIRED_PERMISSIONS.filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isNotEmpty()) {
            pendingRadioOn = true
            permissionLauncher.launch(missing.toTypedArray())
        } else {
            startRadio()
        }
    }

    /** The foreground service may only be started while this activity is visible. */
    private fun startRadio() {
        lifecycleScope.launch {
            val signedIn = container.account.current().signedIn
            lifecycle.withStarted {
                if (signedIn) RadioService.start(this@MainActivity)
            }
        }
    }

    // ------------------------------------------------------------------ hardware button (best effort)

    /** Hold-to-talk on the stem key is only offered if the device reports such a button. */
    private fun detectStemKeys(): Set<Int> = try {
        STEM_KEYS.filter { WearableButtons.getButtonInfo(this, it) != null }.toSet()
    } catch (e: RuntimeException) {
        // Wearable shared library missing (non-Wear OS device).
        emptySet()
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        if (keyCode in stemKeys) {
            val hwGroup = container.settings.state.value?.hwGroup
            if (hwGroup != null && container.radio.isOn.value) {
                if (event.repeatCount == 0 && !hwPttActive) {
                    hwPttActive = container.radio.pttDown(Target.group(hwGroup)) == PttResult.STARTED
                }
                return true
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent): Boolean {
        if (keyCode in stemKeys && hwPttActive) {
            releaseHwPtt()
            return true
        }
        return super.onKeyUp(keyCode, event)
    }

    private fun releaseHwPtt() {
        if (hwPttActive) {
            hwPttActive = false
            container.radio.pttUp()
        }
    }

    companion object {
        /** Intent extra used by the tile: open the app and switch the radio on. */
        const val EXTRA_RADIO_ON = "radio_on"

        private val STEM_KEYS = listOf(KeyEvent.KEYCODE_STEM_1, KeyEvent.KEYCODE_STEM_2, KeyEvent.KEYCODE_STEM_3)
        private val REQUIRED_PERMISSIONS = listOf(Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS)
    }
}
