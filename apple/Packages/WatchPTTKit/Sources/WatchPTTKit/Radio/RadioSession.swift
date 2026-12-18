import Foundation

// MARK: - Public state types

/// What the on-screen PTT button transmits to (ARCHITECTURE 4.2).
public enum TargetSelection: String, Sendable, Codable, Equatable {
    case group
    case privateCall
}

/// Origin of a transmission.
public enum PTTSource: String, Sendable, Equatable {
    /// On-screen press-and-hold button.
    case screen
    /// Hardware group toggle (Action button control / Double Tap).
    case hardware
}

/// Why the radio stopped on its own.
public enum RadioStopReason: Equatable, Sendable {
    /// Token unknown, revoked or expired (`invalid_token`): sign out.
    case invalidToken
    case banned
    /// The current privacy policy must be accepted in the phone app.
    case policyRequired
    /// Server speaks another protocol version: update the app.
    case protocolUnsupported
    /// This device was revoked (`kicked: revoked`): sign out.
    case revoked
    /// The account was deleted (`kicked: deleted`): sign out.
    case deleted
    /// Audio session interruption: restart in the foreground (ARCHITECTURE 4.3).
    case audioInterrupted
    /// Audio could not be started (permission, activation failure).
    case audioUnavailable
    /// The server's audio profile is not supported by this client.
    case unsupportedAudioProfile

    /// The stored credentials are no longer valid.
    public var requiresSignOut: Bool {
        switch self {
        case .invalidToken, .revoked, .deleted: return true
        default: return false
        }
    }
}

/// Connection state shown in the UI.
public enum ConnectionState: Equatable, Sendable {
    case off
    case connecting(TransportKind)
    case online(TransportKind)
    case reconnecting(attempt: Int)
    case stopped(RadioStopReason)

    public var isOnline: Bool {
        if case .online = self { return true }
        return false
    }
}

/// Why a PTT press was refused.
public enum TransmitRejection: Equatable, Sendable {
    /// No group / call number / hardware group set.
    case noTarget
    /// Radio off or not connected.
    case offline
    /// Not yet joined / call not ready (no key yet).
    case notReady
}

/// Subscription state of a group on the current connection.
public struct GroupStatus: Equatable, Sendable {
    public var group: Int
    public var joined: Bool
    public var listeners: Int?

    public init(group: Int, joined: Bool = false, listeners: Int? = nil) {
        self.group = group
        self.joined = joined
        self.listeners = listeners
    }
}

/// State of the private call target.
public struct PrivateStatus: Equatable, Sendable {
    public enum Problem: Equatable, Sendable {
        /// No user has this call number (`unknown_number`).
        case unknownNumber
        /// The own call number (`self`).
        case ownNumber
        /// Invalid number (`bad_number`).
        case invalidNumber
    }

    public var number: Int
    /// Display name of the peer, if known (`call_ready` or directory).
    public var name: String?
    /// Whether the peer has an active radio session, if known.
    public var online: Bool?
    /// The call is open on this connection and a key is known: PTT possible.
    public var ready: Bool
    public var problem: Problem?

    public init(number: Int, name: String? = nil, online: Bool? = nil, ready: Bool = false, problem: Problem? = nil) {
        self.number = number
        self.name = name
        self.online = online
        self.ready = ready
        self.problem = problem
    }
}

/// An active incoming transmission ("Name (Nummer)" + source).
public struct RxSpeaker: Equatable, Sendable, Identifiable {
    public enum Source: Equatable, Sendable {
        case group(Int)
        case hardwareGroup(Int)
        case privateCall
    }

    public var source: Source
    public var number: Int
    public var name: String
    /// The audio stream of this transmission.
    public var stream: StreamKey

    public var id: StreamKey { stream }

    public init(source: Source, number: Int, name: String, stream: StreamKey) {
        self.source = source
        self.number = number
        self.name = name
        self.stream = stream
    }
}

/// The active own transmission.
public struct TransmitState: Equatable, Sendable {
    public var target: TxTarget
    public var source: PTTSource
}

/// Side effects requested by `RadioSession`; executed by the radio controller.
public enum RadioEffect: Equatable, Sendable {
    /// Create and start a transport of `kind` for connection `generation`.
    case openTransport(TransportKind, generation: Int)
    /// Close the transport of `generation` (no-op if already gone).
    case closeTransport(generation: Int)
    /// Send a control message on the transport of `generation`.
    case send(ClientMessage, generation: Int)
    /// Call `reconnectTimerFired` after the delay.
    case scheduleReconnect(after: TimeInterval)
    case cancelReconnect
    /// Start capturing/sending audio for the target (TX beep, haptic).
    case startTransmit(TxTarget)
    /// The connection changed during a transmission: restart the sequence
    /// numbers at 0 for the new `tx_start` (no beep).
    case restartTransmit(TxTarget)
    /// Stop sending audio (TX end beep, haptic).
    case stopTransmit(TxTarget)
    case transmitRejected(TransmitRejection)
    /// `rx_start`: reset the stream in the mixer, haptic.
    case rxStarted(RxSpeaker)
    /// `rx_stop`: let the stream drain.
    case rxStopped(RxSpeaker)
    /// Drop all receive streams (connection change, radio off).
    case clearRx
    /// An incoming private call changed the private target (persist it).
    case privateTargetChanged(Int)
    case serverError(ServerErrorMessage)
    /// The radio stopped (fatal error or interruption).
    case stopped(RadioStopReason)
}

/// Tuning of the connection logic.
public struct RadioSessionPolicy: Equatable, Sendable {
    /// Try the WebSocket first (watchOS: only possible with an active audio session).
    public var preferWebSocket: Bool
    /// After a WebSocket failure, retry the WebSocket after this interval
    /// while running on the HTTPS fallback (PROTOCOL 10: 60 s).
    public var webSocketRetryInterval: TimeInterval
    public var backoff: Backoff
    /// Delay after `too_many_sessions`.
    public var tooManySessionsDelay: TimeInterval

    public init(preferWebSocket: Bool = true, webSocketRetryInterval: TimeInterval = 60, backoff: Backoff = Backoff(), tooManySessionsDelay: TimeInterval = 15) {
        self.preferWebSocket = preferWebSocket
        self.webSocketRetryInterval = webSocketRetryInterval
        self.backoff = backoff
        self.tooManySessionsDelay = tooManySessionsDelay
    }
}

/// User configuration of the radio (persisted by the app).
public struct RadioConfiguration: Equatable, Sendable, Codable {
    /// Group call channel 100-999.
    public var group: Int?
    /// Hardware button group 100-999 (listened to as well).
    public var hardwareGroup: Int?
    /// Private call number 100-999.
    public var privateNumber: Int?
    /// Target of the on-screen PTT button.
    public var selection: TargetSelection

    public init(group: Int? = nil, hardwareGroup: Int? = nil, privateNumber: Int? = nil, selection: TargetSelection = .group) {
        self.group = group
        self.hardwareGroup = hardwareGroup
        self.privateNumber = privateNumber
        self.selection = selection
    }

    /// Groups to subscribe to (group + hardware group, PROTOCOL max. 4).
    public var subscribedGroups: Set<Int> {
        Set([group, hardwareGroup].compactMap { $0 })
    }
}

// MARK: - RadioSession

/// Transport independent radio state machine (PROTOCOL 9, 10).
///
/// All inputs are method calls; outputs are `RadioEffect`s which the caller
/// (the watch app's `RadioController`) executes. Keys are written to the
/// shared `KeyRing`, which the audio paths read directly.
///
/// Connection rules:
/// - start with the WebSocket (if `preferWebSocket`), otherwise HTTPS;
/// - WebSocket not ready within the timeout or path unsatisfied → HTTPS
///   fallback immediately; while on HTTPS, probe the WebSocket every
///   `webSocketRetryInterval` (the server replaces the old session, the
///   client switches over when the probe is authenticated);
/// - other connection losses → reconnect with backoff, re-sending every
///   `join` / `call_open` (the server keeps no state across sessions);
/// - fatal auth errors / kicks stop the radio.
/// A transmission ends when the connection is lost.
public struct RadioSession {
    public let keyRing: KeyRing
    public var policy: RadioSessionPolicy

    public private(set) var configuration: RadioConfiguration
    public private(set) var connection: ConnectionState = .off
    public private(set) var transportKind: TransportKind?
    public private(set) var user: User?
    public private(set) var audioProfile: AudioProfile = .standard
    public private(set) var groups: [Int: GroupStatus] = [:]
    public private(set) var privateStatus: PrivateStatus?
    public private(set) var transmitting: TransmitState?
    /// `tx_ack.listeners` of the current transmission.
    public private(set) var txListeners: Int?
    public private(set) var rxSpeakers: [RxSpeaker] = []
    public private(set) var lastServerError: ServerErrorMessage?

    public private(set) var isOn = false
    private var online = false
    private var nextGeneration = 1
    private var currentGeneration: Int?
    private var probeGeneration: Int?
    private var attempt = 0
    private var webSocketBlockedUntil: TimeInterval?
    /// Numbers we sent `call_open` for on the current connection.
    private var openedCalls: Set<Int> = []
    /// Names / reachability learned from `call_ready` and the directory.
    private var peers: [Int: (name: String, online: Bool)] = [:]

    public init(configuration: RadioConfiguration = RadioConfiguration(), keyRing: KeyRing = KeyRing(), policy: RadioSessionPolicy = RadioSessionPolicy()) {
        self.configuration = configuration
        self.keyRing = keyRing
        self.policy = policy
        self.privateStatus = configuration.privateNumber.map { PrivateStatus(number: $0) }
    }

    /// Generation of the active transport, if any.
    public var activeGeneration: Int? { online ? currentGeneration : nil }

    /// Generations whose transports may still exist (for cleanup / routing).
    public var liveGenerations: Set<Int> {
        Set([currentGeneration, probeGeneration].compactMap { $0 })
    }

    /// Generation of a pending WebSocket probe while on the HTTPS fallback.
    public var probingGeneration: Int? { probeGeneration }

    // MARK: Radio on/off

    /// "Funk an": connect (ARCHITECTURE 4.1).
    public mutating func turnOn(now: TimeInterval) -> [RadioEffect] {
        guard !isOn else { return [] }
        isOn = true
        attempt = 0
        lastServerError = nil
        return connect(now: now)
    }

    /// "Funk aus": stop transmitting, close every transport.
    public mutating func turnOff() -> [RadioEffect] {
        guard isOn else {
            if case .stopped = connection { connection = .off }
            return []
        }
        var effects = endTransmission(sendStop: true)
        effects += closeAllTransports()
        effects.append(.cancelReconnect)
        resetConnectionState()
        effects.append(.clearRx)
        isOn = false
        connection = .off
        return effects
    }

    /// Stops the radio because of an external condition (audio interruption).
    public mutating func stop(_ reason: RadioStopReason) -> [RadioEffect] {
        guard isOn else {
            connection = .stopped(reason)
            return [.stopped(reason)]
        }
        return stopRadio(reason)
    }

    // MARK: Configuration

    public mutating func setGroup(_ group: Int?) -> [RadioEffect] {
        if let group, !Validation.isValidGroup(group) { return [] }
        var updated = configuration
        updated.group = group
        return applyGroups(updated)
    }

    public mutating func setHardwareGroup(_ group: Int?) -> [RadioEffect] {
        if let group, !Validation.isValidGroup(group) { return [] }
        var updated = configuration
        updated.hardwareGroup = group
        return applyGroups(updated)
    }

    public mutating func select(_ selection: TargetSelection) {
        configuration.selection = selection
    }

    /// Sets the private call target (user input or incoming call).
    public mutating func setPrivateNumber(_ number: Int?) -> [RadioEffect] {
        if let number, !Validation.isValidCallNumber(number) { return [] }
        let old = configuration.privateNumber
        guard number != old else { return [] }
        configuration.privateNumber = number
        privateStatus = number.map { n in
            PrivateStatus(number: n, name: peers[n]?.name, online: peers[n]?.online)
        }
        guard online, let generation = currentGeneration else { return [] }
        var effects: [RadioEffect] = []
        if let old {
            if transmitting?.target == .privateCall(old) {
                effects += endTransmission(sendStop: true)
            }
            if openedCalls.remove(old) != nil {
                // The peer's key is kept: the peer may still call us.
                effects.append(.send(.callClose(number: old), generation: generation))
            }
        }
        if let number {
            effects += openCall(number, generation: generation)
        }
        return effects
    }

    /// Name / reachability from a directory lookup (`GET /v1/directory/:number`).
    public mutating func updatePeer(number: Int, name: String, online: Bool) {
        peers[number] = (name, online)
        if privateStatus?.number == number {
            privateStatus?.name = name
            privateStatus?.online = online
            privateStatus?.problem = nil
        }
    }

    /// Directory lookup found no such user.
    public mutating func markPeerUnknown(number: Int) {
        if privateStatus?.number == number {
            privateStatus?.problem = .unknownNumber
        }
    }

    // MARK: PTT

    /// Press of the PTT button (screen) or hardware toggle on.
    public mutating func pttPressed(_ source: PTTSource) -> [RadioEffect] {
        guard transmitting == nil else { return [] }
        guard let target = target(for: source) else { return [.transmitRejected(.noTarget)] }
        guard online, let generation = currentGeneration else { return [.transmitRejected(.offline)] }
        guard canTransmit(to: target) else { return [.transmitRejected(.notReady)] }
        transmitting = TransmitState(target: target, source: source)
        txListeners = nil
        return [.send(.txStart(target), generation: generation), .startTransmit(target)]
    }

    /// Release of the PTT button or hardware toggle off.
    public mutating func pttReleased(_ source: PTTSource) -> [RadioEffect] {
        guard let tx = transmitting, tx.source == source else { return [] }
        return endTransmission(sendStop: true)
    }

    /// The transmit target for a PTT source, if configured.
    public func target(for source: PTTSource) -> TxTarget? {
        switch source {
        case .hardware:
            return configuration.hardwareGroup.map { .group($0) }
        case .screen:
            switch configuration.selection {
            case .group: return configuration.group.map { .group($0) }
            case .privateCall: return configuration.privateNumber.map { .privateCall($0) }
            }
        }
    }

    /// Whether a transmission to the target is possible right now.
    public func canTransmit(to target: TxTarget) -> Bool {
        guard online else { return false }
        switch target {
        case .group(let g):
            return groups[g]?.joined == true && keyRing.hasGroupKey(g)
        case .privateCall(let n):
            return openedCalls.contains(n) && keyRing.hasPrivateKey(n)
        }
    }

    // MARK: Transport events

    public mutating func transportOpened(generation: Int, authOk: AuthOk, now: TimeInterval) -> [RadioEffect] {
        guard isOn else { return [.closeTransport(generation: generation)] }
        if generation == probeGeneration {
            // The WebSocket probe succeeded: switch over. The server already
            // replaced the HTTPS session of this device (kicked: replaced).
            var effects: [RadioEffect] = []
            if let old = currentGeneration { effects.append(.closeTransport(generation: old)) }
            currentGeneration = generation
            probeGeneration = nil
            transportKind = .webSocket
            webSocketBlockedUntil = nil
            let tx = transmitting
            resetConnectionState()
            transmitting = tx
            effects.append(.clearRx)
            return effects + becameOnline(authOk, generation: generation)
        }
        guard generation == currentGeneration else { return [.closeTransport(generation: generation)] }
        return becameOnline(authOk, generation: generation)
    }

    public mutating func transportMessage(generation: Int, message: ServerMessage, now: TimeInterval) -> [RadioEffect] {
        guard isOn, generation == currentGeneration, online else { return [] }
        switch message {
        case .authOk, .authError, .pong, .muted, .unknown:
            return []

        case .joined(let info, let listeners):
            guard configuration.subscribedGroups.contains(info.group) else { return [] }
            keyRing.setGroupKey(group: info.group, keyId: info.keyId, key: info.key)
            groups[info.group] = GroupStatus(group: info.group, joined: true, listeners: listeners)
            return []

        case .left(let group):
            keyRing.removeGroup(group)
            if configuration.subscribedGroups.contains(group) {
                groups[group]?.joined = false
            } else {
                groups.removeValue(forKey: group)
            }
            return []

        case .listeners(let group, let count):
            groups[group]?.listeners = count
            return []

        case .groupKey(let info):
            if groups[info.group] != nil {
                keyRing.setGroupKey(group: info.group, keyId: info.keyId, key: info.key)
            }
            return []

        case .callReady(let ready):
            keyRing.setPrivateKey(number: ready.number, keyId: ready.keyId, key: ready.key)
            peers[ready.number] = (ready.name, ready.online)
            if privateStatus?.number == ready.number {
                privateStatus?.name = ready.name
                privateStatus?.online = ready.online
                privateStatus?.problem = nil
                privateStatus?.ready = openedCalls.contains(ready.number)
            }
            return []

        case .callClosed(let number):
            openedCalls.remove(number)
            if privateStatus?.number == number {
                privateStatus?.ready = false
            }
            return []

        case .txAck(let target, let listeners):
            if transmitting?.target == target {
                txListeners = listeners
            }
            return []

        case .rxStart(let event):
            return receiveStarted(event)

        case .rxStop(let event):
            return receiveStopped(event)

        case .error(let error):
            return serverError(error)

        case .kicked(let reason):
            return kicked(reason, now: now)
        }
    }

    public mutating func transportClosed(generation: Int, reason: TransportCloseReason, now: TimeInterval) -> [RadioEffect] {
        if generation == probeGeneration {
            probeGeneration = nil
            webSocketBlockedUntil = now + policy.webSocketRetryInterval
            return []
        }
        guard isOn, generation == currentGeneration else { return [] }
        switch reason {
        case .authFailed(let authReason):
            switch authReason {
            case AuthErrorReason.invalidToken: return stopRadio(.invalidToken)
            case AuthErrorReason.banned: return stopRadio(.banned)
            case AuthErrorReason.policyRequired: return stopRadio(.policyRequired)
            case AuthErrorReason.protocolUnsupported: return stopRadio(.protocolUnsupported)
            case AuthErrorReason.tooManySessions:
                return connectionLost(now: now, delay: policy.tooManySessionsDelay)
            default:
                return connectionLost(now: now)
            }
        case .connectTimeout, .pathUnsatisfied:
            if transportKind == .webSocket {
                // PROTOCOL 10: switch to the HTTPS fallback right away.
                webSocketBlockedUntil = now + policy.webSocketRetryInterval
                return connectionLost(now: now, delay: 0)
            }
            return connectionLost(now: now)
        case .closedByClient:
            return []
        case .closedByServer, .networkError:
            return connectionLost(now: now)
        }
    }

    /// The reconnect delay elapsed.
    public mutating func reconnectTimerFired(now: TimeInterval) -> [RadioEffect] {
        guard isOn, currentGeneration == nil else { return [] }
        return connect(now: now)
    }

    /// Periodic tick (about 1 s): WebSocket probes while on the HTTPS fallback.
    public mutating func tick(now: TimeInterval) -> [RadioEffect] {
        guard isOn, online, transportKind == .https, probeGeneration == nil, policy.preferWebSocket else { return [] }
        if let blockedUntil = webSocketBlockedUntil, now < blockedUntil { return [] }
        let generation = makeGeneration()
        probeGeneration = generation
        webSocketBlockedUntil = now + policy.webSocketRetryInterval
        return [.openTransport(.webSocket, generation: generation)]
    }

    /// Network path monitor update (PROTOCOL 10: unsatisfied → HTTPS fallback).
    public mutating func pathChanged(satisfied: Bool, now: TimeInterval) -> [RadioEffect] {
        guard isOn, !satisfied, transportKind == .webSocket, currentGeneration != nil else { return [] }
        webSocketBlockedUntil = now + policy.webSocketRetryInterval
        return connectionLost(now: now, delay: 0)
    }

    // MARK: - Internals

    private mutating func makeGeneration() -> Int {
        defer { nextGeneration += 1 }
        return nextGeneration
    }

    private func preferredKind(now: TimeInterval) -> TransportKind {
        guard policy.preferWebSocket else { return .https }
        if let blockedUntil = webSocketBlockedUntil, now < blockedUntil { return .https }
        return .webSocket
    }

    private mutating func connect(now: TimeInterval) -> [RadioEffect] {
        let kind = preferredKind(now: now)
        let generation = makeGeneration()
        currentGeneration = generation
        transportKind = kind
        connection = attempt == 0 ? .connecting(kind) : .reconnecting(attempt: attempt)
        return [.openTransport(kind, generation: generation)]
    }

    private mutating func becameOnline(_ authOk: AuthOk, generation: Int) -> [RadioEffect] {
        guard authOk.audio.isSupported else {
            return stopRadio(.unsupportedAudioProfile)
        }
        online = true
        attempt = 0
        user = authOk.user
        audioProfile = authOk.audio
        connection = .online(transportKind ?? .webSocket)
        var effects: [RadioEffect] = []
        // PROTOCOL 9.1: after (re)connecting re-send every join / call_open.
        for group in configuration.subscribedGroups.sorted() {
            groups[group] = GroupStatus(group: group)
            effects.append(.send(.join(group: group), generation: generation))
        }
        if let number = configuration.privateNumber {
            if privateStatus?.number != number {
                privateStatus = PrivateStatus(number: number, name: peers[number]?.name, online: peers[number]?.online)
            }
            effects += openCall(number, generation: generation)
        }
        if let tx = transmitting {
            // Only after a transport switch (probe) during a transmission.
            effects.append(.send(.txStart(tx.target), generation: generation))
            effects.append(.restartTransmit(tx.target))
        }
        return effects
    }

    private mutating func openCall(_ number: Int, generation: Int) -> [RadioEffect] {
        if number == user?.callNumber {
            privateStatus?.problem = .ownNumber
            return []
        }
        privateStatus?.problem = nil
        privateStatus?.ready = false
        openedCalls.insert(number)
        return [.send(.callOpen(number: number), generation: generation)]
    }

    private mutating func applyGroups(_ updated: RadioConfiguration) -> [RadioEffect] {
        let before = configuration.subscribedGroups
        configuration = updated
        let after = configuration.subscribedGroups
        guard online, let generation = currentGeneration else { return [] }
        var effects: [RadioEffect] = []
        for group in before.subtracting(after).sorted() {
            if transmitting?.target == .group(group) {
                effects += endTransmission(sendStop: true)
            }
            effects.append(.send(.leave(group: group), generation: generation))
            groups.removeValue(forKey: group)
            // No rx_stop arrives after leaving: end those receptions locally.
            let gone = rxSpeakers.filter { $0.stream.kind == .group && Int($0.stream.channel) == group }
            rxSpeakers.removeAll { gone.contains($0) }
            effects += gone.map { .rxStopped($0) }
        }
        for group in after.subtracting(before).sorted() {
            groups[group] = GroupStatus(group: group)
            effects.append(.send(.join(group: group), generation: generation))
        }
        // Re-label receptions (group vs. hardware group) after a change.
        rxSpeakers = rxSpeakers.map { speaker in
            var s = speaker
            if case .group = s.source { s.source = source(forGroup: Int(s.stream.channel)) }
            if case .hardwareGroup = s.source { s.source = source(forGroup: Int(s.stream.channel)) }
            return s
        }
        return effects
    }

    private func source(forGroup group: Int) -> RxSpeaker.Source {
        if group == configuration.group { return .group(group) }
        if group == configuration.hardwareGroup { return .hardwareGroup(group) }
        return .group(group)
    }

    private mutating func receiveStarted(_ event: RxEvent) -> [RadioEffect] {
        let speaker = makeSpeaker(event)
        rxSpeakers.removeAll { $0.id == speaker.id }
        rxSpeakers.append(speaker)
        var effects: [RadioEffect] = [.rxStarted(speaker)]
        // ARCHITECTURE 4.2: an incoming private call becomes the private
        // target (to answer directly) unless we are transmitting privately.
        if event.kind == .privateCall,
           configuration.privateNumber != event.from.number,
           transmitting?.target.isPrivate != true {
            effects += setPrivateNumber(event.from.number)
            effects.append(.privateTargetChanged(event.from.number))
        }
        return effects
    }

    private mutating func receiveStopped(_ event: RxEvent) -> [RadioEffect] {
        let speaker = makeSpeaker(event)
        rxSpeakers.removeAll { $0.id == speaker.id }
        return [.rxStopped(speaker)]
    }

    private func makeSpeaker(_ event: RxEvent) -> RxSpeaker {
        let source: RxSpeaker.Source
        switch event.kind {
        case .group: source = self.source(forGroup: event.group ?? 0)
        case .privateCall: source = .privateCall
        }
        return RxSpeaker(source: source, number: event.from.number, name: event.from.name, stream: event.streamKey)
    }

    private mutating func serverError(_ error: ServerErrorMessage) -> [RadioEffect] {
        lastServerError = error
        var effects: [RadioEffect] = []
        switch error.op {
        case "call_open":
            if let number = error.number ?? privateStatus?.number, privateStatus?.number == number {
                openedCalls.remove(number)
                privateStatus?.ready = false
                switch error.reason {
                case RadioErrorReason.unknownNumber: privateStatus?.problem = .unknownNumber
                case RadioErrorReason.selfCall: privateStatus?.problem = .ownNumber
                case RadioErrorReason.badNumber: privateStatus?.problem = .invalidNumber
                default: break
                }
            }
        case "tx_start":
            if let tx = transmitting {
                let matches: Bool
                switch tx.target {
                case .group(let g): matches = error.group == nil || error.group == g
                case .privateCall(let n): matches = error.number == nil || error.number == n
                }
                if matches { effects += endTransmission(sendStop: false) }
            }
        case "join":
            if let group = error.group {
                groups[group]?.joined = false
            }
        default:
            break
        }
        effects.append(.serverError(error))
        return effects
    }

    private mutating func kicked(_ reason: String, now: TimeInterval) -> [RadioEffect] {
        switch reason {
        case KickReason.banned: return stopRadio(.banned)
        case KickReason.revoked: return stopRadio(.revoked)
        case KickReason.deleted: return stopRadio(.deleted)
        case KickReason.replaced where probeGeneration != nil:
            return [] // expected: our own WebSocket probe replaced this session
        default:
            return connectionLost(now: now, minimumDelay: 1)
        }
    }

    private mutating func endTransmission(sendStop: Bool) -> [RadioEffect] {
        guard let tx = transmitting else { return [] }
        transmitting = nil
        txListeners = nil
        var effects: [RadioEffect] = []
        if sendStop, online, let generation = currentGeneration {
            effects.append(.send(.txStop(tx.target), generation: generation))
        }
        effects.append(.stopTransmit(tx.target))
        return effects
    }

    private mutating func closeAllTransports() -> [RadioEffect] {
        let effects = liveGenerations.sorted().map { RadioEffect.closeTransport(generation: $0) }
        currentGeneration = nil
        probeGeneration = nil
        return effects
    }

    private mutating func resetConnectionState() {
        online = false
        groups = [:]
        openedCalls = []
        rxSpeakers = []
        transmitting = nil
        txListeners = nil
        privateStatus?.ready = false
        keyRing.removeAll()
    }

    private mutating func connectionLost(now: TimeInterval, delay explicitDelay: TimeInterval? = nil, minimumDelay: TimeInterval = 0) -> [RadioEffect] {
        var effects = endTransmission(sendStop: false)
        effects += closeAllTransports()
        resetConnectionState()
        effects.append(.clearRx)
        let delay = max(explicitDelay ?? policy.backoff.delay(forAttempt: attempt), minimumDelay)
        attempt += 1
        if delay <= 0 {
            effects += connect(now: now)
        } else {
            connection = .reconnecting(attempt: attempt)
            effects.append(.scheduleReconnect(after: delay))
        }
        return effects
    }

    private mutating func stopRadio(_ reason: RadioStopReason) -> [RadioEffect] {
        var effects = endTransmission(sendStop: true)
        effects += closeAllTransports()
        effects.append(.cancelReconnect)
        resetConnectionState()
        effects.append(.clearRx)
        isOn = false
        connection = .stopped(reason)
        effects.append(.stopped(reason))
        return effects
    }
}
