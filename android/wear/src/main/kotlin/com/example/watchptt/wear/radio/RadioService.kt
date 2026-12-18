package com.example.watchptt.wear.radio

import android.Manifest
import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import androidx.wear.ongoing.OngoingActivity
import androidx.wear.ongoing.Status
import androidx.wear.tiles.TileService
import com.example.watchptt.core.radio.RadioState
import com.example.watchptt.wear.R
import com.example.watchptt.wear.WearApp
import com.example.watchptt.wear.data.RadioSettings
import com.example.watchptt.wear.tile.RadioTileService
import com.example.watchptt.wear.ui.MainActivity
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/**
 * Foreground service (types microphone|mediaPlayback) that keeps the radio session alive while
 * the screen is off, shown as an Ongoing Activity. Started only from the visible activity
 * (Android 14+ rules for while-in-use permissions).
 *
 * While the radio is on, the service holds a partial wake lock. A foreground service alone does
 * not keep the CPU from suspending, and the audio system only keeps the device awake while an
 * AudioTrack plays (the engine releases it 500 ms after the last audio). Without the wake lock the
 * heartbeat and reconnect timers stop with the wrist down, the server ends the session after 60 s
 * without a message (PROTOCOL.md 9.1) and nothing is received any more. This costs battery for as
 * long as the radio is on; switching the radio off releases it.
 */
class RadioService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private lateinit var controller: RadioController
    private lateinit var wifi: WifiKeeper
    private var ongoing: OngoingActivity? = null
    private var foreground = false
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onCreate() {
        super.onCreate()
        val container = (application as WearApp).container
        controller = container.radio
        wifi = WifiKeeper(this) { controller.onNetworkChanged() }
        createChannel()

        // Ongoing status text follows the connection state and the selected group.
        scope.launch {
            combine(controller.state, container.settings.state) { state, settings -> statusText(state, settings) }
                .distinctUntilChanged()
                .collect { text -> updateStatus(text) }
        }
        // The controller may switch itself off (revoked, kicked, signed out): stop the service.
        scope.launch {
            controller.isOn.drop(1).first { !it }
            stopSelf()
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            releaseWakeLock()
            controller.stop()
            stopSelf()
            return START_NOT_STICKY
        }
        if (!foreground) {
            startInForeground()
            foreground = true
        }
        acquireWakeLock()
        scope.launch {
            val container = (application as WearApp).container
            container.settings.current()
            controller.start(container.account.current())
            if (controller.isOn.value) {
                wifi.acquire()
                requestTileUpdate()
            } else {
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        releaseWakeLock()
        wifi.release()
        controller.stop()
        scope.cancel()
        requestTileUpdate()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun startInForeground() {
        val openApp = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val stop = PendingIntent.getService(
            this,
            1,
            Intent(this, RadioService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val text = getString(R.string.status_connecting)
        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_radio)
            .setContentTitle(getString(R.string.radio_on_title))
            .setContentText(text)
            .setContentIntent(openApp)
            .setOngoing(true)
            .setSilent(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .addAction(R.drawable.ic_power, getString(R.string.action_radio_off), stop)
        val activity = OngoingActivity.Builder(applicationContext, NOTIFICATION_ID, builder)
            .setStaticIcon(R.drawable.ic_radio)
            .setTouchIntent(openApp)
            .setTitle(getString(R.string.radio_on_title))
            .setStatus(Status.Builder().addTemplate(text).build())
            .build()
        activity.apply(applicationContext)
        ongoing = activity

        // Microphone type only with the permission (otherwise receive-only).
        val hasMic = ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        val types = ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK or
            (if (hasMic) ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE else 0)
        ServiceCompat.startForeground(this, NOTIFICATION_ID, builder.build(), types)
    }

    /**
     * Keeps the CPU awake while the radio is on (see class documentation). Held exactly as long as
     * this foreground service runs: released in [onDestroy] and on [ACTION_STOP]; the system also
     * releases it if the process dies. Not reference counted, so repeated starts hold it once.
     */
    @SuppressLint("WakelockTimeout") // Bound to the service lifetime instead of a fixed timeout.
    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        val lock = wakeLock ?: getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, WAKE_LOCK_TAG)
            .apply { setReferenceCounted(false) }
        lock.acquire()
        wakeLock = lock
    }

    private fun releaseWakeLock() {
        wakeLock?.takeIf { it.isHeld }?.release()
    }

    /** Updates the Ongoing Activity status (re-posts the notification, which needs the permission). */
    private fun updateStatus(text: String) {
        val activity = ongoing ?: return
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) {
            activity.update(this, Status.Builder().addTemplate(text).build())
        }
    }

    private fun statusText(state: RadioState, settings: RadioSettings?): String = when (state) {
        is RadioState.Connected -> getString(R.string.status_on_group, settings?.group ?: RadioSettings.DEFAULT_GROUP)
        is RadioState.Connecting -> getString(R.string.status_connecting)
        is RadioState.Reconnecting -> getString(R.string.status_reconnecting)
        is RadioState.Stopped, RadioState.Idle -> getString(R.string.status_off)
    }

    private fun createChannel() {
        val manager = getSystemService(NotificationManager::class.java)
        val channel = NotificationChannel(CHANNEL_ID, getString(R.string.channel_radio), NotificationManager.IMPORTANCE_LOW).apply {
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun requestTileUpdate() {
        runCatching { TileService.getUpdater(this).requestUpdate(RadioTileService::class.java) }
    }

    companion object {
        private const val CHANNEL_ID = "radio"
        private const val NOTIFICATION_ID = 1
        private const val ACTION_STOP = "com.example.watchptt.wear.action.RADIO_OFF"

        /** Fixed tag (package + class) so the system can attribute and aggregate the wake lock. */
        private const val WAKE_LOCK_TAG = "WatchPTT:RadioService"

        /** Radio on. Must be called while an activity of the app is visible. */
        fun start(context: Context) {
            ContextCompat.startForegroundService(context, Intent(context, RadioService::class.java))
        }

        /** Radio off. */
        fun stop(context: Context) {
            (context.applicationContext as WearApp).container.radio.stop()
            context.stopService(Intent(context, RadioService::class.java))
        }
    }
}
