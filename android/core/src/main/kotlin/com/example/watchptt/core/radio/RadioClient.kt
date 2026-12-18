package com.example.watchptt.core.radio

import com.example.watchptt.core.audio.FrameCodec
import com.example.watchptt.core.audio.FrameHeader
import com.example.watchptt.core.audio.FrameKind
import com.example.watchptt.core.audio.StreamKey
import com.example.watchptt.core.crypto.AudioCrypto
import com.example.watchptt.core.protocol.AudioProfile
import com.example.watchptt.core.protocol.AuthErrorReason
import com.example.watchptt.core.protocol.ClientInfo
import com.example.watchptt.core.protocol.ClientMessage
import com.example.watchptt.core.protocol.CloseCodes
import com.example.watchptt.core.protocol.KickReason
import com.example.watchptt.core.protocol.NUMBER_RANGE
import com.example.watchptt.core.protocol.Peer
import com.example.watchptt.core.protocol.ServerMessage
import com.example.watchptt.core.protocol.Target
import com.example.watchptt.core.protocol.TargetKind
import com.example.watchptt.core.protocol.User
import com.example.watchptt.core.protocol.toJson
import com.example.watchptt.core.util.ServerUrl
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import okio.ByteString.Companion.toByteString
import java.util.concurrent.TimeUnit

/** Connection state of the radio session. */
sealed interface RadioState {
    /** Not started (radio off). */
    data object Idle : RadioState

    /** Opening the WebSocket / authenticating. */
    data class Connecting(val attempt: Int) : RadioState

    /** Authenticated (`auth_ok`). */
    data class Connected(val sessionId: String, val user: User, val audio: AudioProfile) : RadioState

    /** Waiting before the next reconnect attempt. */
    data class Reconnecting(val attempt: Int, val delayMs: Long, val reason: String?) : RadioState

    /** Stopped for a reason that requires user action; no automatic reconnect. */
    data class Stopped(val reason: StopReason) : RadioState
}

sealed interface StopReason {
    /** `auth_error` with a non-retryable reason (see [AuthErrorReason]). */
    data class AuthFailed(val reason: String) : StopReason

    /**
     * `kicked` (see [KickReason]) or the matching close code. `replaced` only ends up here after
     * repeated replacements (see [RadioClient]); a single one reconnects.
     */
    data class Kicked(val reason: String) : StopReason

    /** No device token stored. */
    data object NoToken : StopReason
}

data class GroupInfo(
    val group: Int,
    val joined: Boolean = false,
    val listeners: Int = 0,
    val muted: Boolean = false,
)

/**
 * A private call channel.
 *
 * @property outgoing true if this client requested it with `call_open` (needed for sending)
 * @property ready true once `call_ready` delivered the key
 */
data class CallInfo(
    val number: Int,
    val name: String = "",
    val online: Boolean = false,
    val ready: Boolean = false,
    val outgoing: Boolean = false,
)

sealed interface RadioEvent {
    data class RxStart(val kind: TargetKind, val group: Int?, val from: Peer) : RadioEvent
    data class RxStop(val kind: TargetKind, val group: Int?, val from: Peer) : RadioEvent
    data class TxAck(val target: Target, val listeners: Int) : RadioEvent

    /** The running transmission ended without [RadioClient.stopTx] (connection lost or rejected). */
    data class TxInterrupted(val target: Target, val reason: String) : RadioEvent

    /** `call_ready` for a channel another participant opened to us. */
    data class IncomingCall(val number: Int, val name: String, val online: Boolean) : RadioEvent

    /** `error` message from the server. */
    data class ServerError(val op: String, val reason: String, val group: Int?, val number: Int?) : RadioEvent
}

/** Receives decrypted Opus packets. Called on the WebSocket reader thread; must not block. */
fun interface AudioFrameSink {
    fun onAudio(stream: StreamKey, seq: Long, opus: ByteArray)
}

enum class TxStartResult { STARTED, NOT_CONNECTED, NO_CHANNEL }

/**
 * WebSocket radio client (PROTOCOL.md section 9): authentication, heartbeat, reconnect with
 * back-off, re-join after reconnect, key tables and encrypted audio frames.
 *
 * The desired subscriptions (groups, mutes, private calls) are kept across reconnects and re-sent
 * after every `auth_ok`, because the server holds no state across sessions.
 *
 * `kicked: replaced` / close `4009` is treated as reconnectable: the device token belongs to this
 * app instance only, so a replacement normally comes from one of our own earlier sockets whose
 * `auth` reached the server late (network switch, auth timeout). Only [maxReplacements]
 * replacements within [replacementWindowMs] stop the radio (another live client with the same
 * token).
 */
class RadioClient(
    private val serverUrl: String,
    private val tokenProvider: () -> String?,
    private val clientInfo: ClientInfo,
    httpClient: OkHttpClient,
    private val scope: CoroutineScope,
    private val userAgent: String = "WatchPTT",
    private val crypto: AudioCrypto = AudioCrypto(),
    private val backoff: Backoff = Backoff(),
    private val clock: () -> Long = System::currentTimeMillis,
    private val authTimeoutMs: Long = 10_000,
    private val maxSendQueueBytes: Long = 32L * 1024,
    private val maxReplacements: Int = 3,
    private val replacementWindowMs: Long = 60_000,
) {
    private val wsClient: OkHttpClient = httpClient.newBuilder()
        .readTimeout(0, TimeUnit.MILLISECONDS)
        .build()

    private val lock = Any()

    private val _state = MutableStateFlow<RadioState>(RadioState.Idle)
    val state: StateFlow<RadioState> = _state.asStateFlow()

    private val _groups = MutableStateFlow<Map<Int, GroupInfo>>(emptyMap())
    val groups: StateFlow<Map<Int, GroupInfo>> = _groups.asStateFlow()

    private val _calls = MutableStateFlow<Map<Int, CallInfo>>(emptyMap())
    val calls: StateFlow<Map<Int, CallInfo>> = _calls.asStateFlow()

    private val _events = MutableSharedFlow<RadioEvent>(extraBufferCapacity = 64, onBufferOverflow = BufferOverflow.DROP_OLDEST)
    val events: SharedFlow<RadioEvent> = _events.asSharedFlow()

    @Volatile
    var audioSink: AudioFrameSink? = null

    // ---- guarded by lock ----
    private var running = false
    private var ws: WebSocket? = null
    private var authenticated = false
    private var attempt = 0
    private var heartbeatMs = 15_000L
    private var reconnectJob: Job? = null
    private var heartbeatJob: Job? = null
    private var authTimeoutJob: Job? = null
    private val desiredGroups = LinkedHashSet<Int>()
    private val desiredMuted = HashSet<Int>()
    private val desiredCalls = LinkedHashSet<Int>()
    private var tx: TxState? = null

    /** Times of recent `replaced` kicks (see class documentation). */
    private val replacedAt = ArrayDeque<Long>()

    /** Connection generation; callbacks from older sockets are ignored. */
    @Volatile
    private var generation = 0

    @Volatile
    private var lastInboundAt = 0L

    private val keyRing = KeyRing()

    private class TxState(val target: Target) {
        var seq: Long = 0
    }

    val isTransmitting: Boolean get() = synchronized(lock) { tx != null }

    val transmitTarget: Target? get() = synchronized(lock) { tx?.target }

    // ------------------------------------------------------------------ lifecycle

    /** Starts the session (radio on). Reconnects automatically until [stop] or a fatal error. */
    fun start() = synchronized(lock) {
        if (running) return@synchronized
        running = true
        attempt = 0
        replacedAt.clear()
        connectLocked()
    }

    /** Stops the session (radio off). Subscriptions are kept for the next [start]. */
    fun stop() = synchronized(lock) {
        running = false
        generation++
        reconnectJob?.cancel()
        reconnectJob = null
        ws?.close(1000, "radio off")
        ws = null
        teardownSessionLocked("stopped")
        _state.value = RadioState.Idle
    }

    /** Drops the current connection and reconnects immediately (e.g. after a network change). */
    fun reconnectNow() = synchronized(lock) {
        if (!running) return@synchronized
        generation++
        reconnectJob?.cancel()
        ws?.cancel()
        ws = null
        teardownSessionLocked("network change")
        attempt = 0
        connectLocked()
    }

    // ------------------------------------------------------------------ subscriptions

    /** Subscribes to [group] (now and after every reconnect). Returns false for an invalid number. */
    fun join(group: Int): Boolean = synchronized(lock) {
        if (group !in NUMBER_RANGE) return@synchronized false
        if (desiredGroups.add(group)) {
            updateGroupLocked(group) { it ?: GroupInfo(group, muted = group in desiredMuted) }
            sendLocked(ClientMessage.Join(group))
        }
        true
    }

    fun leave(group: Int) = synchronized(lock) {
        if (desiredGroups.remove(group)) {
            desiredMuted.remove(group)
            _groups.value = _groups.value - group
            keyRing.remove(FrameKind.GROUP, group)
            sendLocked(ClientMessage.Leave(group))
        }
    }

    /** Replaces the set of subscribed groups. */
    fun setGroups(groups: Set<Int>) = synchronized(lock) {
        (desiredGroups - groups).forEach { leave(it) }
        groups.forEach { join(it) }
    }

    /** Server-side receive mute for a group (KRT parity). */
    fun setMuted(group: Int, muted: Boolean) = synchronized(lock) {
        val changed = if (muted) desiredMuted.add(group) else desiredMuted.remove(group)
        if (changed && group in desiredGroups) {
            sendLocked(if (muted) ClientMessage.Mute(group) else ClientMessage.Unmute(group))
        }
    }

    /** Opens a private call channel to [number] (needed to send to that participant). */
    fun openCall(number: Int): Boolean = synchronized(lock) {
        if (number !in NUMBER_RANGE) return@synchronized false
        if (desiredCalls.add(number)) {
            updateCallLocked(number) { (it ?: CallInfo(number)).copy(outgoing = true) }
            sendLocked(ClientMessage.CallOpen(number))
        }
        true
    }

    fun closeCall(number: Int) = synchronized(lock) {
        if (desiredCalls.remove(number)) {
            // Keep the key: the peer may still send to us on its own open channel.
            updateCallLocked(number) { it?.copy(outgoing = false)?.takeIf { c -> c.ready } }
            sendLocked(ClientMessage.CallClose(number))
        }
    }

    /** Replaces the set of outgoing private channels. */
    fun setCalls(numbers: Set<Int>) = synchronized(lock) {
        (desiredCalls - numbers).forEach { closeCall(it) }
        numbers.forEach { openCall(it) }
    }

    // ------------------------------------------------------------------ transmit

    /** Announces a transmission (`tx_start`). Audio frames follow with [sendAudio]. */
    fun startTx(target: Target): TxStartResult = synchronized(lock) {
        if (!authenticated || ws == null) return@synchronized TxStartResult.NOT_CONNECTED
        val kind = FrameKind.of(target.kind)
        val ready = when (target.kind) {
            TargetKind.GROUP -> _groups.value[target.channel]?.joined == true
            TargetKind.PRIVATE -> _calls.value[target.channel]?.let { it.ready && it.outgoing } == true
        }
        if (!ready || !keyRing.has(kind, target.channel)) return@synchronized TxStartResult.NO_CHANNEL
        tx?.let { sendLocked(ClientMessage.TxStop(it.target)) }
        tx = TxState(target)
        sendLocked(ClientMessage.TxStart(target))
        TxStartResult.STARTED
    }

    /** Ends the transmission (`tx_stop`). */
    fun stopTx() = synchronized(lock) {
        val current = tx ?: return@synchronized
        tx = null
        sendLocked(ClientMessage.TxStop(current.target))
    }

    /**
     * Encrypts and sends one 20 ms Opus packet for the running transmission. Frames are dropped
     * when the socket's send queue is backed up (stale audio is useless). Returns true if queued.
     */
    fun sendAudio(opus: ByteArray): Boolean {
        val socket: WebSocket
        val header: FrameHeader
        val key: ByteArray
        synchronized(lock) {
            val t = tx ?: return false
            socket = ws ?: return false
            val kind = FrameKind.of(t.target.kind)
            val (keyId, k) = keyRing.current(kind, t.target.channel) ?: return false
            header = FrameHeader(kind = kind, channel = t.target.channel, sender = 0, keyId = keyId, seq = t.seq)
            t.seq = (t.seq + 1) and 0xFFFF_FFFFL
            key = k
        }
        if (socket.queueSize() > maxSendQueueBytes) return false
        val frame = crypto.seal(key, header, opus)
        return socket.send(frame.toByteString())
    }

    // ------------------------------------------------------------------ connection internals

    private fun connectLocked() {
        val token = tokenProvider()
        if (token.isNullOrEmpty()) {
            stopLocked(StopReason.NoToken)
            return
        }
        val gen = ++generation
        authenticated = false
        _state.value = RadioState.Connecting(attempt)
        val request = Request.Builder()
            .url(ServerUrl.radioUrl(serverUrl))
            .header("User-Agent", userAgent)
            .build()
        ws = wsClient.newWebSocket(request, Listener(gen, token))
    }

    private fun stopLocked(reason: StopReason) {
        running = false
        generation++
        reconnectJob?.cancel()
        reconnectJob = null
        ws?.close(1000, null)
        ws = null
        teardownSessionLocked("stopped")
        _state.value = RadioState.Stopped(reason)
    }

    /** Clears per-session state (keys, joined flags, transmission). */
    private fun teardownSessionLocked(reason: String) {
        authenticated = false
        heartbeatJob?.cancel()
        heartbeatJob = null
        authTimeoutJob?.cancel()
        authTimeoutJob = null
        keyRing.clear()
        _groups.value = _groups.value.mapValues { (_, g) -> g.copy(joined = false, listeners = 0) }
        _calls.value = _calls.value
            .filterKeys { it in desiredCalls }
            .mapValues { (_, c) -> c.copy(ready = false) }
        tx?.let { _events.tryEmit(RadioEvent.TxInterrupted(it.target, reason)) }
        tx = null
    }

    private fun scheduleReconnectLocked(reason: String?) {
        if (!running) return
        val delayMs = backoff.delayMs(attempt)
        attempt++
        _state.value = RadioState.Reconnecting(attempt, delayMs, reason)
        reconnectJob?.cancel()
        val gen = generation
        reconnectJob = scope.launch {
            delay(delayMs)
            synchronized(lock) {
                if (running && ws == null && generation == gen) connectLocked()
            }
        }
    }

    /** Drops the connection and schedules a reconnect. */
    private fun failConnectionLocked(reason: String) {
        generation++
        ws?.cancel()
        ws = null
        teardownSessionLocked(reason)
        scheduleReconnectLocked(reason)
    }

    private fun sendLocked(message: ClientMessage) {
        if (!authenticated && message !is ClientMessage.Auth) return
        ws?.send(message.toJson())
    }

    private fun startHeartbeatLocked() {
        heartbeatJob?.cancel()
        val gen = generation
        val interval = heartbeatMs
        heartbeatJob = scope.launch {
            while (isActive) {
                delay(interval)
                synchronized(lock) {
                    if (generation != gen) return@launch
                    if (clock() - lastInboundAt > interval * 2 + 5_000) {
                        failConnectionLocked("heartbeat timeout")
                        return@launch
                    }
                    ws?.send(ClientMessage.Ping.toJson())
                }
            }
        }
    }

    private inline fun updateGroupLocked(group: Int, f: (GroupInfo?) -> GroupInfo?) {
        val current = _groups.value
        val updated = f(current[group])
        _groups.value = if (updated == null) current - group else current + (group to updated)
    }

    private inline fun updateCallLocked(number: Int, f: (CallInfo?) -> CallInfo?) {
        val current = _calls.value
        val updated = f(current[number])
        _calls.value = if (updated == null) current - number else current + (number to updated)
    }

    // ------------------------------------------------------------------ message handling

    private fun handleLocked(msg: ServerMessage) {
        when (msg) {
            is ServerMessage.AuthOk -> {
                authenticated = true
                attempt = 0
                authTimeoutJob?.cancel()
                heartbeatMs = msg.heartbeatMs.coerceIn(1_000, 55_000)
                _state.value = RadioState.Connected(msg.sessionId, msg.user, msg.audio)
                startHeartbeatLocked()
                // The server keeps no state across sessions: re-send all subscriptions.
                desiredGroups.forEach { g ->
                    sendLocked(ClientMessage.Join(g))
                    if (g in desiredMuted) sendLocked(ClientMessage.Mute(g))
                }
                desiredCalls.forEach { n -> sendLocked(ClientMessage.CallOpen(n)) }
            }

            is ServerMessage.AuthError -> {
                if (msg.reason == AuthErrorReason.TOO_MANY_SESSIONS) {
                    failConnectionLocked(msg.reason)
                } else {
                    stopLocked(StopReason.AuthFailed(msg.reason))
                }
            }

            is ServerMessage.Kicked -> {
                if (msg.reason == KickReason.REPLACED) onReplacedLocked() else stopLocked(StopReason.Kicked(msg.reason))
            }

            is ServerMessage.Joined -> {
                keyRing.putBase64(FrameKind.GROUP, msg.group, msg.keyId, msg.key)
                if (msg.group in desiredGroups) {
                    updateGroupLocked(msg.group) {
                        (it ?: GroupInfo(msg.group)).copy(joined = true, listeners = msg.listeners)
                    }
                } else {
                    sendLocked(ClientMessage.Leave(msg.group))
                }
            }

            is ServerMessage.Left -> {
                keyRing.remove(FrameKind.GROUP, msg.group)
                updateGroupLocked(msg.group) { g ->
                    if (msg.group in desiredGroups) g?.copy(joined = false, listeners = 0) else null
                }
            }

            is ServerMessage.Muted -> updateGroupLocked(msg.group) { it?.copy(muted = msg.muted) }

            is ServerMessage.Listeners -> updateGroupLocked(msg.group) { it?.copy(listeners = msg.count) }

            is ServerMessage.GroupKey -> keyRing.putBase64(FrameKind.GROUP, msg.group, msg.keyId, msg.key)

            is ServerMessage.CallReady -> {
                keyRing.putBase64(FrameKind.PRIVATE, msg.number, msg.keyId, msg.key)
                val outgoing = msg.number in desiredCalls
                updateCallLocked(msg.number) {
                    CallInfo(msg.number, msg.name, msg.online, ready = true, outgoing = outgoing)
                }
                if (!outgoing) _events.tryEmit(RadioEvent.IncomingCall(msg.number, msg.name, msg.online))
            }

            is ServerMessage.CallClosed -> updateCallLocked(msg.number) { c ->
                if (msg.number in desiredCalls) c?.copy(ready = false) else c?.copy(outgoing = false)?.takeIf { it.ready }
            }

            is ServerMessage.TxAck -> _events.tryEmit(RadioEvent.TxAck(msg.target, msg.listeners))

            is ServerMessage.RxStart -> _events.tryEmit(RadioEvent.RxStart(msg.kind, msg.group, msg.from))

            is ServerMessage.RxStop -> _events.tryEmit(RadioEvent.RxStop(msg.kind, msg.group, msg.from))

            is ServerMessage.Error -> handleErrorLocked(msg)

            is ServerMessage.Pong, is ServerMessage.Unknown -> Unit
        }
    }

    private fun handleErrorLocked(msg: ServerMessage.Error) {
        when (msg.op) {
            "tx_start" -> {
                val current = tx
                if (current != null) {
                    tx = null
                    _events.tryEmit(RadioEvent.TxInterrupted(current.target, msg.reason))
                }
            }
            "join" -> msg.group?.let { g ->
                desiredGroups.remove(g)
                desiredMuted.remove(g)
                updateGroupLocked(g) { null }
            }
            "call_open" -> msg.number?.let { n ->
                desiredCalls.remove(n)
                updateCallLocked(n) { null }
            }
        }
        _events.tryEmit(RadioEvent.ServerError(msg.op, msg.reason, msg.group, msg.number))
    }

    /**
     * The server replaced this session by another one of the same device. Reconnect (with back-off)
     * unless that happened [maxReplacements] times within [replacementWindowMs].
     */
    private fun onReplacedLocked() {
        val now = clock()
        while (replacedAt.isNotEmpty() && now - replacedAt.first() > replacementWindowMs) replacedAt.removeFirst()
        replacedAt.addLast(now)
        if (replacedAt.size >= maxReplacements) {
            replacedAt.clear()
            stopLocked(StopReason.Kicked(KickReason.REPLACED))
        } else {
            failConnectionLocked(KickReason.REPLACED)
        }
    }

    private fun handleClosedLocked(code: Int?, reason: String?) {
        ws = null
        generation++
        teardownSessionLocked(reason ?: "closed")
        if (!running) return
        when (code) {
            CloseCodes.REPLACED -> onReplacedLocked()
            CloseCodes.BANNED_OR_REVOKED -> stopLocked(StopReason.Kicked(reason?.takeIf { it.isNotBlank() } ?: KickReason.REVOKED))
            else -> scheduleReconnectLocked(reason ?: code?.toString())
        }
    }

    private inner class Listener(private val gen: Int, private val token: String) : WebSocketListener() {

        override fun onOpen(webSocket: WebSocket, response: Response) = synchronized(lock) {
            if (gen != generation) return@synchronized
            lastInboundAt = clock()
            webSocket.send(ClientMessage.Auth(token, clientInfo).toJson())
            authTimeoutJob?.cancel()
            authTimeoutJob = scope.launch {
                delay(authTimeoutMs)
                synchronized(lock) {
                    if (gen == generation && !authenticated) failConnectionLocked("auth timeout")
                }
            }
        }

        override fun onMessage(webSocket: WebSocket, text: String) {
            if (gen != generation) return
            lastInboundAt = clock()
            val msg = ServerMessage.parse(text) ?: return
            synchronized(lock) {
                if (gen != generation) return
                handleLocked(msg)
            }
        }

        override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
            if (gen != generation) return
            lastInboundAt = clock()
            val frame = FrameCodec.decode(bytes.toByteArray()) ?: return
            val h = frame.header
            val key = keyRing.get(h.kind, h.channel, h.keyId) ?: return
            val opus = crypto.open(key, frame) ?: return
            audioSink?.onAudio(StreamKey(h.kind, h.channel, h.sender), h.seq, opus)
        }

        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
            webSocket.close(1000, null)
            synchronized(lock) {
                if (gen != generation) return
                handleClosedLocked(code, reason)
            }
        }

        override fun onClosed(webSocket: WebSocket, code: Int, reason: String) = synchronized(lock) {
            if (gen != generation) return@synchronized
            handleClosedLocked(code, reason)
        }

        override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) = synchronized(lock) {
            if (gen != generation) return@synchronized
            handleClosedLocked(null, t.message ?: t.javaClass.simpleName)
        }
    }
}
