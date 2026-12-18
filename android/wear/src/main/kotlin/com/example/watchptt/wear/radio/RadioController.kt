package com.example.watchptt.wear.radio

import android.content.Context
import android.os.VibrationEffect
import android.os.Vibrator
import com.example.watchptt.core.audio.FrameKind
import com.example.watchptt.core.audio.Tones
import com.example.watchptt.core.protocol.AuthErrorReason
import com.example.watchptt.core.protocol.ClientInfo
import com.example.watchptt.core.protocol.KickReason
import com.example.watchptt.core.protocol.Platform
import com.example.watchptt.core.protocol.Target
import com.example.watchptt.core.protocol.TargetKind
import com.example.watchptt.core.radio.CallInfo
import com.example.watchptt.core.radio.GroupInfo
import com.example.watchptt.core.radio.RadioClient
import com.example.watchptt.core.radio.RadioEvent
import com.example.watchptt.core.radio.RadioState
import com.example.watchptt.core.radio.StopReason
import com.example.watchptt.core.radio.TxStartResult
import com.example.watchptt.wear.BuildConfig
import com.example.watchptt.wear.data.AccountRepository
import com.example.watchptt.wear.data.RadioSettings
import com.example.watchptt.wear.data.SettingsRepository
import com.example.watchptt.wear.data.WearAccount
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient

/** Where a received transmission comes from (ARCHITECTURE 4.2). */
enum class RxSource { GROUP, HW_GROUP, PRIVATE }

/** An active speaker ("Name (Nummer)") with its source. */
data class Speaker(val source: RxSource, val kind: TargetKind, val group: Int?, val number: Int, val name: String)

/** Why the radio switched itself off. */
enum class RadioOffReason { SIGNED_OUT, KICKED_REPLACED, POLICY_REQUIRED, PROTOCOL_UNSUPPORTED, AUTH_FAILED }

/** Result of pressing a PTT button. */
enum class PttResult { STARTED, RADIO_OFF, NOT_CONNECTED, NO_CHANNEL, NO_PERMISSION, BUSY }

/** Feedback for the UI (short message). */
sealed interface RadioNotice {
    data class TxRejected(val result: PttResult) : RadioNotice
    data class TxInterrupted(val reason: String) : RadioNotice
    data class CallFailed(val number: Int, val reason: String) : RadioNotice
    data class GroupFailed(val group: Int, val reason: String) : RadioNotice
}

/**
 * The radio session of the watch: one [RadioClient] while the radio is on (started by
 * [RadioService]), the subscriptions from [RadioSettings] (group + hardware-button group +
 * private target), automatic playback of everything received and push-to-talk.
 *
 * Threading: the client's events and state are collected on [scope] (I/O threads) while
 * push-to-talk comes from the UI thread. Everything that reads or changes the transmit state
 * ([pttDown], [pttUp], [stop], [onNetworkChanged] and the event/state handlers) runs under this
 * object's monitor. The client never calls back into the controller while holding its own lock
 * (events and state are delivered by dispatch), so the lock order is always controller -> client.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class RadioController(
    context: Context,
    private val account: AccountRepository,
    private val settings: SettingsRepository,
    private val httpClient: OkHttpClient,
    private val scope: CoroutineScope,
) {
    private val appContext = context.applicationContext
    private val engine = AudioEngine(appContext)
    private val vibrator = appContext.getSystemService(Vibrator::class.java)

    private val _client = MutableStateFlow<RadioClient?>(null)
    private var sessionJob: Job? = null

    /** Updated synchronously in [start]/[stop] (callers check it right after starting). */
    private val _isOn = MutableStateFlow(false)
    val isOn: StateFlow<Boolean> = _isOn.asStateFlow()

    val state: StateFlow<RadioState> = _client
        .flatMapLatest { it?.state ?: flowOf(RadioState.Idle) }
        .stateIn(scope, SharingStarted.Eagerly, RadioState.Idle)

    val groups: StateFlow<Map<Int, GroupInfo>> = _client
        .flatMapLatest { it?.groups ?: flowOf(emptyMap()) }
        .stateIn(scope, SharingStarted.Eagerly, emptyMap())

    val calls: StateFlow<Map<Int, CallInfo>> = _client
        .flatMapLatest { it?.calls ?: flowOf(emptyMap()) }
        .stateIn(scope, SharingStarted.Eagerly, emptyMap())

    private val _speakers = MutableStateFlow<List<Speaker>>(emptyList())
    val speakers: StateFlow<List<Speaker>> = _speakers.asStateFlow()

    private val _transmitting = MutableStateFlow<Target?>(null)
    val transmitting: StateFlow<Target?> = _transmitting.asStateFlow()

    private val _offReason = MutableStateFlow<RadioOffReason?>(null)
    val offReason: StateFlow<RadioOffReason?> = _offReason.asStateFlow()

    private val _notices = MutableSharedFlow<RadioNotice>(extraBufferCapacity = 8)
    val notices: SharedFlow<RadioNotice> = _notices.asSharedFlow()

    @Volatile
    private var current: RadioSettings = RadioSettings()

    /** A network change arrived during a transmission; reconnect once it has ended. Guarded by this. */
    private var reconnectAfterTx = false

    /** Device token the client last connected with (compare-and-clear on a fatal kick). */
    @Volatile
    private var sessionToken: String? = null

    // ------------------------------------------------------------------ on / off

    /** Radio on. Called by [RadioService] only (foreground service required for background audio). */
    @Synchronized
    fun start(acc: WearAccount?) {
        if (_client.value != null) return
        if (acc == null || !acc.signedIn) {
            _offReason.value = RadioOffReason.SIGNED_OUT
            return
        }
        _offReason.value = null
        reconnectAfterTx = false
        val client = RadioClient(
            serverUrl = acc.serverUrl,
            tokenProvider = { (account.state.value?.deviceToken ?: acc.deviceToken).also { sessionToken = it } },
            clientInfo = ClientInfo(Platform.WEAROS, BuildConfig.VERSION_NAME),
            httpClient = httpClient,
            scope = scope,
            userAgent = account.userAgent,
        )
        client.audioSink = engine
        engine.startPlayback()
        _client.value = client
        _isOn.value = true
        val radioSettings = settings.state.filterNotNull()
        sessionJob = scope.launch {
            launch {
                radioSettings.collect { s ->
                    current = s
                    engine.volume = s.volume
                }
            }
            // Subscriptions are only re-applied when the numbers change. Re-applying them on every
            // settings change (volume, tones) would repeat a failed join/call_open each time; an
            // explicit retry goes through subscribeGroup/subscribeCall.
            launch {
                radioSettings.map { setOfNotNull(it.group, it.hwGroup) }
                    .distinctUntilChanged()
                    .collect { client.setGroups(it) }
            }
            launch {
                radioSettings.map { it.privateNumber }
                    .distinctUntilChanged()
                    .collect { client.setCalls(setOfNotNull(it)) }
            }
            launch { client.events.collect { onEvent(client, it) } }
            launch { client.state.collect { onState(client, it) } }
        }
        client.start()
    }

    /** Radio off: no reception any more (no push notifications, by design). */
    @Synchronized
    fun stop() {
        val client = _client.value ?: return
        reconnectAfterTx = false
        stopTxInternal(client, playTone = false)
        sessionJob?.cancel()
        sessionJob = null
        client.stop()
        client.audioSink = null
        engine.stopPlayback()
        _speakers.value = emptyList()
        _client.value = null
        _isOn.value = false
    }

    /** The process switched networks (Wi-Fi gained/lost): reconnect over the new path. */
    @Synchronized
    fun onNetworkChanged() {
        val client = _client.value ?: return
        if (_transmitting.value != null) {
            reconnectAfterTx = true
        } else {
            client.reconnectNow()
        }
    }

    /**
     * The user picked [group] (main or hardware-button group): subscribe right away, also if it is
     * unchanged and the last `join` failed.
     */
    fun subscribeGroup(group: Int) {
        _client.value?.join(group)
    }

    /** The user picked [number] as private target: open the channel, also to retry a failed `call_open`. */
    fun subscribeCall(number: Int) {
        _client.value?.openCall(number)
    }

    // ------------------------------------------------------------------ push-to-talk

    /** Starts transmitting to [target] (hold-to-talk); audio is sent until [pttUp]. */
    @Synchronized
    fun pttDown(target: Target): PttResult {
        val client = _client.value ?: return reject(PttResult.RADIO_OFF)
        if (_transmitting.value != null) return PttResult.BUSY
        when (client.startTx(target)) {
            TxStartResult.NOT_CONNECTED -> return reject(PttResult.NOT_CONNECTED)
            TxStartResult.NO_CHANNEL -> return reject(PttResult.NO_CHANNEL)
            TxStartResult.STARTED -> Unit
        }
        engine.bitrate = (state.value as? RadioState.Connected)?.audio?.bitrate ?: engine.bitrate
        if (!engine.startCapture { opus -> client.sendAudio(opus) }) {
            client.stopTx()
            return reject(PttResult.NO_PERMISSION)
        }
        _transmitting.value = target
        // The connection may have dropped since startTx(). Its TxInterrupted event is handled only
        // after this method returns (same monitor), so check the client and roll back here.
        if (!client.isTransmitting) {
            engine.stopCapture()
            finishTransmitLocked(client)
            return reject(PttResult.NOT_CONNECTED)
        }
        if (current.tones) engine.playTone(Tones.txStart(AudioEngine.SAMPLE_RATE))
        vibrate(VibrationEffect.EFFECT_CLICK)
        return PttResult.STARTED
    }

    /** Releases the PTT button. */
    @Synchronized
    fun pttUp() {
        val client = _client.value ?: return
        stopTxInternal(client, playTone = true)
    }

    private fun stopTxInternal(client: RadioClient, playTone: Boolean) {
        if (_transmitting.value == null) return
        engine.stopCapture()
        client.stopTx()
        if (playTone) {
            if (current.tones) engine.playTone(Tones.txEnd(AudioEngine.SAMPLE_RATE))
            vibrate(VibrationEffect.EFFECT_TICK)
        }
        finishTransmitLocked(client)
    }

    /**
     * The transmission ended without [pttUp] (connection lost, server rejected `tx_start`). Ignored
     * if nothing is transmitting or the client is transmitting again (stale event).
     */
    private fun interruptTxLocked(client: RadioClient, reason: String) {
        if (_transmitting.value == null || client.isTransmitting) return
        engine.stopCapture()
        finishTransmitLocked(client)
        vibrate(VibrationEffect.EFFECT_DOUBLE_CLICK)
        _notices.tryEmit(RadioNotice.TxInterrupted(reason))
    }

    /** Clears the transmit state (capture already stopped) and runs a network switch deferred by [onNetworkChanged]. */
    private fun finishTransmitLocked(client: RadioClient) {
        _transmitting.value = null
        if (!reconnectAfterTx) return
        reconnectAfterTx = false
        when (client.state.value) {
            // Still on the old network path, or waiting for the next attempt: switch now.
            is RadioState.Connected, is RadioState.Reconnecting -> client.reconnectNow()
            // A new socket is being opened and already uses the current network; Idle/Stopped: off.
            else -> Unit
        }
    }

    private fun reject(result: PttResult): PttResult {
        _notices.tryEmit(RadioNotice.TxRejected(result))
        vibrate(VibrationEffect.EFFECT_DOUBLE_CLICK)
        return result
    }

    private fun vibrate(effect: Int) {
        runCatching { vibrator?.vibrate(VibrationEffect.createPredefined(effect)) }
    }

    // ------------------------------------------------------------------ events

    @Synchronized
    private fun onState(client: RadioClient, state: RadioState) {
        if (_client.value !== client) return // session already ended
        when (state) {
            is RadioState.Connected -> engine.bitrate = state.audio.bitrate
            is RadioState.Stopped -> {
                _offReason.value = offReasonFor(state.reason)
                if (state.reason.signsOut()) {
                    // Only the token that was rejected is forgotten: a newer sign-in stored in the
                    // meantime (e.g. a new enrolment) stays.
                    val token = sessionToken
                    scope.launch { account.clearLocalIfToken(token) }
                }
                // A fatal error ends the session; RadioService stops itself when isOn turns false.
                scope.launch { stop() }
            }
            else -> Unit
        }
        if (state !is RadioState.Connected) {
            _speakers.value = emptyList()
            interruptTxLocked(client, (state as? RadioState.Reconnecting)?.reason ?: "disconnected")
        }
    }

    @Synchronized
    private fun onEvent(client: RadioClient, event: RadioEvent) {
        if (_client.value !== client) return // session already ended
        when (event) {
            is RadioEvent.RxStart -> {
                val speaker = Speaker(sourceOf(event.kind, event.group), event.kind, event.group, event.from.number, event.from.name)
                _speakers.value = _speakers.value.filterNot { it.sameStream(speaker) } + speaker
                if (current.tones) engine.playTone(Tones.rxStart(AudioEngine.SAMPLE_RATE))
                if (event.kind == TargetKind.PRIVATE) onIncomingPrivate(event.from.number)
            }
            is RadioEvent.RxStop -> {
                val channel = event.group ?: event.from.number
                engine.markEnded(FrameKind.of(event.kind), channel, event.from.number)
                val before = _speakers.value
                _speakers.value = before.filterNot {
                    it.kind == event.kind && it.number == event.from.number && it.group == event.group
                }
                if (current.tones && before.size != _speakers.value.size) engine.playTone(Tones.rxEnd(AudioEngine.SAMPLE_RATE))
            }
            is RadioEvent.TxInterrupted -> interruptTxLocked(client, event.reason)
            is RadioEvent.ServerError -> when (event.op) {
                "call_open" -> event.number?.let { _notices.tryEmit(RadioNotice.CallFailed(it, event.reason)) }
                "join" -> event.group?.let { _notices.tryEmit(RadioNotice.GroupFailed(it, event.reason)) }
            }
            is RadioEvent.TxAck, is RadioEvent.IncomingCall -> Unit
        }
    }

    /**
     * An incoming private call makes the caller the private target so the user can answer
     * directly, unless the user is transmitting privately right now (ARCHITECTURE 4.2).
     */
    private fun onIncomingPrivate(caller: Int) {
        if (_transmitting.value?.kind == TargetKind.PRIVATE) return
        if (current.privateNumber == caller) return
        scope.launch { settings.update { it.copy(privateNumber = caller) } }
    }

    private fun sourceOf(kind: TargetKind, group: Int?): RxSource = when {
        kind == TargetKind.PRIVATE -> RxSource.PRIVATE
        group != null && group == current.hwGroup && group != current.group -> RxSource.HW_GROUP
        else -> RxSource.GROUP
    }

    private fun Speaker.sameStream(other: Speaker) = kind == other.kind && group == other.group && number == other.number

    private fun offReasonFor(reason: StopReason): RadioOffReason = when (reason) {
        StopReason.NoToken -> RadioOffReason.SIGNED_OUT
        is StopReason.Kicked -> if (reason.reason == KickReason.REPLACED) RadioOffReason.KICKED_REPLACED else RadioOffReason.SIGNED_OUT
        is StopReason.AuthFailed -> when (reason.reason) {
            AuthErrorReason.POLICY_REQUIRED -> RadioOffReason.POLICY_REQUIRED
            AuthErrorReason.PROTOCOL_UNSUPPORTED -> RadioOffReason.PROTOCOL_UNSUPPORTED
            AuthErrorReason.INVALID_TOKEN, AuthErrorReason.BANNED -> RadioOffReason.SIGNED_OUT
            else -> RadioOffReason.AUTH_FAILED
        }
    }

    /** Token revoked/invalid, account banned or deleted: the watch has to be connected again. */
    private fun StopReason.signsOut(): Boolean = when (this) {
        StopReason.NoToken -> false
        is StopReason.Kicked -> reason != KickReason.REPLACED
        is StopReason.AuthFailed -> reason == AuthErrorReason.INVALID_TOKEN || reason == AuthErrorReason.BANNED
    }
}
