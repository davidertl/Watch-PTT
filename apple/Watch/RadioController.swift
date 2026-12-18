import Foundation
import Observation
import WatchKit
import WatchPTTKit
import WidgetKit

/// Drives the radio on the watch: executes the effects of the transport
/// independent `RadioSession` state machine (WatchPTTKit) with the audio
/// engine, the WebSocket / HTTPS transports, timers and haptics.
@MainActor
@Observable
final class RadioController {
    /// Transport + generation that receives captured audio and whose received
    /// audio is played (read by the network and capture threads).
    private struct AudioRoute: Sendable {
        var generation: Int?
        var transport: (any RadioTransport)?
    }

    /// Weak reference usable from the network queue.
    private final class WeakRef: @unchecked Sendable {
        weak var controller: RadioController?
        init(_ controller: RadioController) { self.controller = controller }
    }

    // MARK: Observable state

    private(set) var session: RadioSession
    /// Last refused PTT press (shown briefly in the UI).
    private(set) var lastRejection: TransmitRejection?
    /// Why the audio could not be started.
    private(set) var audioProblem: RadioAudioEngine.StartError?
    /// End of the automatic stop of a hardware group transmission.
    private(set) var hardwareTransmitEndsAt: Date?

    // MARK: Collaborators

    let settings: WatchSettings
    @ObservationIgnored var credentials: StoredCredentials?
    /// The stored credentials are no longer valid (revoked, deleted, invalid).
    @ObservationIgnored var onSignOutRequired: ((RadioStopReason) -> Void)?

    private let keyRing: KeyRing
    private let audio: RadioAudioEngine
    private let route: Locked<AudioRoute>
    private let networkQueue = DispatchQueue(label: "watchptt.radio.network", qos: .userInitiated)
    private let pathObserver = NetworkPathObserver()
    @ObservationIgnored private var transports: [Int: any RadioTransport] = [:]
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var reactivationTask: Task<Void, Never>?
    /// Time-out timer of the current transmission (any source).
    @ObservationIgnored private var transmitLimitTask: Task<Void, Never>?
    @ObservationIgnored private var rejectionResetTask: Task<Void, Never>?
    private var starting = false

    /// FB24377808 workaround interval (unofficial, ARCHITECTURE 4.3).
    static let reactivationInterval: Duration = .seconds(30)

    init(settings: WatchSettings) {
        let keyRing = KeyRing()
        let route = Locked(AudioRoute())
        self.settings = settings
        self.keyRing = keyRing
        self.route = route
        self.audio = RadioAudioEngine(keyRing: keyRing) { frame in
            route.current.transport?.sendAudio(frame)
        }
        self.session = RadioSession(configuration: settings.configuration, keyRing: keyRing)
        audio.mixer.gain = Float(settings.volume)
        audio.onInterruption = { [weak self] in
            self?.audioInterrupted()
        }
    }

    // MARK: - UI state

    var isOn: Bool { session.isOn }
    var isStarting: Bool { starting }
    var connection: ConnectionState { session.connection }
    var configuration: RadioConfiguration { session.configuration }
    var transmitting: TransmitState? { session.transmitting }
    var rxSpeakers: [RxSpeaker] { session.rxSpeakers }
    var privateStatus: PrivateStatus? { session.privateStatus }

    func groupStatus(_ group: Int?) -> GroupStatus? {
        group.flatMap { session.groups[$0] }
    }

    /// Listener count of the active transmission (`tx_ack`).
    var txListeners: Int? { session.txListeners }

    // MARK: - Radio on/off

    /// "Funk an": activate audio (foreground), then connect.
    func turnOn() async {
        guard !session.isOn, !starting, credentials != nil else { return }
        starting = true
        defer { starting = false }
        audioProblem = nil
        do {
            try await audio.start(bitrate: session.audioProfile.bitrate)
        } catch let error as RadioAudioEngine.StartError {
            audioProblem = error
            perform(session.stop(.audioUnavailable))
            return
        } catch {
            audioProblem = .engineFailed(error.localizedDescription)
            perform(session.stop(.audioUnavailable))
            return
        }
        audio.mixer.gain = Float(settings.volume)
        startMaintenance()
        perform(session.turnOn(now: Self.now))
        refreshPrivatePeer()
    }

    /// "Funk aus".
    func turnOff() {
        perform(session.turnOff())
        shutdown()
    }

    func toggleRadio() async {
        if session.isOn {
            turnOff()
        } else {
            await turnOn()
        }
    }

    // MARK: - Configuration

    func setGroup(_ group: Int?) {
        perform(session.setGroup(group))
    }

    func setHardwareGroup(_ group: Int?) {
        perform(session.setHardwareGroup(group))
    }

    func setPrivateNumber(_ number: Int?) {
        perform(session.setPrivateNumber(number))
        refreshPrivatePeer()
    }

    func select(_ selection: TargetSelection) {
        session.select(selection)
        persistConfiguration()
    }

    func setVolume(_ volume: Double) {
        settings.volume = volume
        audio.mixer.gain = Float(volume)
    }

    // MARK: - PTT

    /// On-screen button pressed (press and hold).
    func pttPressed() {
        perform(session.pttPressed(.screen))
    }

    /// On-screen button released, or the press ended any other way (gesture
    /// cancelled, view gone, app left the foreground). Only ends a
    /// transmission started from the screen; a no-op otherwise.
    func pttReleased() {
        perform(session.pttReleased(.screen))
    }

    /// Hardware group toggle (Action button control, Double Tap): starts or
    /// stops transmitting to the hardware group, auto-stop after 60 s.
    func setHardwareTransmit(_ on: Bool) async {
        if !on {
            perform(session.pttReleased(.hardware))
            return
        }
        guard session.transmitting == nil else { return }
        if !session.isOn {
            await turnOn()
        }
        guard await waitUntilHardwareReady(timeout: .seconds(8)) else {
            perform(session.pttPressed(.hardware))  // reports the refusal
            return
        }
        perform(session.pttPressed(.hardware))
    }

    func toggleHardwareTransmit() async {
        await setHardwareTransmit(session.transmitting?.source != .hardware)
    }

    private func waitUntilHardwareReady(timeout: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if let target = session.target(for: .hardware), session.canTransmit(to: target) { return true }
            if !session.isOn { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// Executes a hardware request stored by the control while the app was
    /// not running (App Group fallback).
    func handlePendingHardwareRequest() async {
        guard let request = SharedRadioState.takePendingHardwareRequest() else { return }
        await setHardwareTransmit(request)
    }

    // MARK: - Effects

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func perform(_ effects: [RadioEffect]) {
        // Stop capturing before the tx_stop goes out, so no frame follows it.
        if effects.contains(where: { if case .stopTransmit = $0 { return true } else { return false } }) {
            audio.endTransmit()
        }
        for effect in effects {
            switch effect {
            case .openTransport(let kind, let generation):
                openTransport(kind, generation: generation)
            case .closeTransport(let generation):
                transports.removeValue(forKey: generation)?.close()
            case .send(let message, let generation):
                transports[generation]?.send(message)
            case .scheduleReconnect(let delay):
                scheduleReconnect(after: delay)
            case .cancelReconnect:
                reconnectTask?.cancel()
                reconnectTask = nil
            case .startTransmit(let target):
                startTransmitAudio(target)
            case .restartTransmit(let target):
                audio.restartTransmit(target)
            case .stopTransmit:
                stopTransmitAudio()
            case .transmitRejected(let rejection):
                rejected(rejection)
            case .rxStarted(let speaker):
                // The mixer stream was already reset on the network queue.
                if session.transmitting == nil, speaker.number != session.user?.callNumber {
                    WKInterfaceDevice.current().play(.click)
                }
            case .rxStopped(let speaker):
                audio.mixer.endStream(speaker.stream)
            case .clearRx:
                audio.mixer.removeAll()
            case .privateTargetChanged:
                refreshPrivatePeer()
            case .serverError:
                break
            case .stopped(let reason):
                stopped(reason)
            }
        }
        updateRoute()
        persistConfiguration()
        publishSharedState()
    }

    private func startTransmitAudio(_ target: TxTarget) {
        audio.mixer.muted = true  // half duplex: no echo of received audio
        if settings.tonesEnabled { audio.tones.play(.transmitStart) }
        WKInterfaceDevice.current().play(.start)
        audio.beginTransmit(target)
        guard let source = session.transmitting?.source else { return }
        // Hardware toggle: auto-stop (ARCHITECTURE 1). Screen: safety
        // time-out like a radio's TOT, in case a release is ever missed.
        let limit: TimeInterval
        switch source {
        case .hardware:
            limit = AppConstants.hardwareTransmitLimit
            hardwareTransmitEndsAt = Date().addingTimeInterval(limit)
        case .screen:
            limit = AppConstants.screenTransmitLimit
        }
        transmitLimitTask?.cancel()
        transmitLimitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(limit))
            guard !Task.isCancelled, let self else { return }
            self.transmitLimitTask = nil
            self.perform(self.session.pttReleased(source))
        }
    }

    private func stopTransmitAudio() {
        audio.endTransmit()
        audio.mixer.muted = false
        transmitLimitTask?.cancel()
        transmitLimitTask = nil
        hardwareTransmitEndsAt = nil
        if settings.tonesEnabled, session.isOn { audio.tones.play(.transmitEnd) }
        WKInterfaceDevice.current().play(.stop)
    }

    private func rejected(_ rejection: TransmitRejection) {
        lastRejection = rejection
        if settings.tonesEnabled, audio.isRunning { audio.tones.play(.refused) }
        WKInterfaceDevice.current().play(.failure)
        rejectionResetTask?.cancel()
        rejectionResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.lastRejection = nil
        }
    }

    private func stopped(_ reason: RadioStopReason) {
        shutdown()
        WKInterfaceDevice.current().play(.failure)
        if reason.requiresSignOut {
            onSignOutRequired?(reason)
        }
    }

    private func audioInterrupted() {
        guard session.isOn else { return }
        perform(session.stop(.audioInterrupted))
    }

    // MARK: - Transports

    private func openTransport(_ kind: TransportKind, generation: Int) {
        guard let credentials else {
            perform(session.transportClosed(generation: generation, reason: .authFailed(reason: AuthErrorReason.invalidToken), now: Self.now))
            return
        }
        let client = ClientInfo(platform: .watchos, app: AppConstants.appVersion)
        let handler = makeEventHandler(generation: generation)
        let transport: any RadioTransport
        switch kind {
        case .webSocket:
            guard let url = ServerURL.webSocketURL(for: credentials.serverURL) else {
                let effects = session.transportClosed(generation: generation, reason: .connectTimeout, now: Self.now)
                perform(effects)
                return
            }
            transport = WebSocketTransport(generation: generation, url: url, token: credentials.token, client: client, queue: networkQueue, onEvent: handler)
        case .https:
            let api = APIClient(baseURL: credentials.serverURL, token: credentials.token)
            transport = HTTPSTransport(generation: generation, api: api, client: client, queue: networkQueue, onEvent: handler)
        }
        transports[generation] = transport
        transport.start()
    }

    /// Events arrive on the network queue. Audio is decrypted and pushed to
    /// the mixer right there; `rx_start` / `rx_stop` update the mixer there as
    /// well (same order as the audio frames). Everything else goes to the
    /// main actor in order.
    private func makeEventHandler(generation: Int) -> @Sendable (TransportEvent) -> Void {
        let route = self.route
        let mixer = audio.mixer
        let opener = RxFrameOpener(keyRing: keyRing)
        let ref = WeakRef(self)
        return { event in
            switch event {
            case .audio(let data):
                guard route.current.generation == generation, let received = opener.open(data) else { return }
                mixer.push(received)
                return
            case .message(.rxStart(let rx)):
                if route.current.generation == generation { mixer.startStream(rx.streamKey) }
            case .message(.rxStop(let rx)):
                if route.current.generation == generation { mixer.endStream(rx.streamKey) }
            default:
                break
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    ref.controller?.handle(event, generation: generation)
                }
            }
        }
    }

    private func handle(_ event: TransportEvent, generation: Int) {
        switch event {
        case .opened(let authOk):
            perform(session.transportOpened(generation: generation, authOk: authOk, now: Self.now))
            // PROTOCOL 9.4: the server's audio profile is authoritative; the
            // encoder picks up the bit rate before its next frame.
            if session.isOn {
                audio.setBitrate(session.audioProfile.bitrate)
            }
            if let user = session.user {
                settings.userName = user.displayName
                settings.callNumber = user.callNumber
            }
        case .message(let message):
            perform(session.transportMessage(generation: generation, message: message, now: Self.now))
        case .audio:
            break
        case .closed(let reason):
            transports.removeValue(forKey: generation)
            perform(session.transportClosed(generation: generation, reason: reason, now: Self.now))
        }
    }

    private func updateRoute() {
        let generation = session.activeGeneration
        let transport = generation.flatMap { transports[$0] }
        route.withLock { $0 = AudioRoute(generation: generation, transport: transport) }
    }

    private func scheduleReconnect(after delay: TimeInterval) {
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.reconnectTask = nil
            self.perform(self.session.reconnectTimerFired(now: Self.now))
        }
    }

    // MARK: - Timers and monitors

    private func startMaintenance() {
        pathObserver.start { [weak self] satisfied in
            guard let self else { return }
            self.perform(self.session.pathChanged(satisfied: satisfied, now: Self.now))
        }
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                self.perform(self.session.tick(now: Self.now))
            }
        }
        reactivationTask?.cancel()
        reactivationTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.reactivationInterval)
                guard let self, !Task.isCancelled else { return }
                await self.audio.reactivate()
            }
        }
    }

    /// Stops audio, timers and every transport (radio off or stopped).
    private func shutdown() {
        tickTask?.cancel()
        tickTask = nil
        reactivationTask?.cancel()
        reactivationTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        transmitLimitTask?.cancel()
        transmitLimitTask = nil
        hardwareTransmitEndsAt = nil
        pathObserver.stop()
        for transport in transports.values {
            transport.close()
        }
        transports.removeAll()
        updateRoute()
        audio.stop()
        publishSharedState()
    }

    // MARK: - Persistence and widgets

    private func persistConfiguration() {
        if settings.configuration != session.configuration {
            settings.configuration = session.configuration
        }
    }

    private func publishSharedState() {
        let snapshot = SharedRadioState.Snapshot(
            radioOn: session.isOn,
            group: session.configuration.group,
            hardwareGroup: session.configuration.hardwareGroup,
            hardwareTransmitting: session.transmitting?.source == .hardware
        )
        guard snapshot != SharedRadioState.read() else { return }
        SharedRadioState.write(snapshot)
        ControlCenter.shared.reloadControls(ofKind: AppConstants.hardwareControlKind)
        WidgetCenter.shared.reloadTimelines(ofKind: AppConstants.quickStartWidgetKind)
    }

    // MARK: - Directory

    /// Looks up name and reachability of the private target (`GET /v1/directory/:number`).
    func refreshPrivatePeer() {
        guard let number = session.configuration.privateNumber, let credentials else { return }
        let api = APIClient(baseURL: credentials.serverURL, token: credentials.token)
        Task { [weak self] in
            do {
                let entry = try await api.directory(number: number)
                self?.session.updatePeer(number: entry.callNumber, name: entry.displayName, online: entry.online)
            } catch let error as APIError where error.code == APIErrorCode.notFound {
                self?.session.markPeerUnknown(number: number)
            } catch {
                // Offline or server problem: keep what we know.
            }
        }
    }
}
