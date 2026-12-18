import Foundation
import Observation
import WatchKit
import WatchPTTKit

/// App state of the watch app: setup (enrollment) and the radio.
@MainActor
@Observable
final class WatchAppModel {
    enum Phase: Equatable {
        case setup
        case ready
    }

    /// State of the setup screen.
    struct SetupState: Equatable {
        enum Step: Equatable {
            case waiting
            case enrolling
            case pairing(code: String, expiresAt: Date)
            case pairingExpired
        }

        var step: Step = .waiting
        var error: String?
    }

    private(set) var phase: Phase
    var setup = SetupState()
    /// Shown after the watch was signed out by the server.
    private(set) var signOutReason: RadioStopReason?

    let settings: WatchSettings
    let radio: RadioController

    private let store = CredentialStore()
    private let provisionReceiver = WatchProvisionReceiver()
    @ObservationIgnored private var pairingTask: Task<Void, Never>?

    init() {
        let settings = WatchSettings()
        self.settings = settings
        self.radio = RadioController(settings: settings)
        if let credentials = store.load() {
            radio.credentials = credentials
            phase = .ready
        } else {
            phase = .setup
        }
        radio.onSignOutRequired = { [weak self] reason in
            self?.signOutLocally(reason: reason)
        }
        provisionReceiver.onProvision = { [weak self] provision in
            self?.received(provision)
        }
        provisionReceiver.activate()
        HardwareTransmitBridge.handler = { [weak self] transmit in
            await self?.radio.setHardwareTransmit(transmit)
        }
    }

    // MARK: - Server

    var serverURLString: String {
        get { store.serverURLString }
        set { store.serverURLString = newValue }
    }

    /// Sets the server for the pairing code (only while not signed in).
    func setServer(_ input: String) -> Bool {
        guard phase == .setup, let url = ServerURL.normalize(input) else { return false }
        store.serverURLString = ServerURL.display(url)
        return true
    }

    // MARK: - Enrollment (PROTOCOL 5)

    private var deviceDescriptor: DeviceDescriptor {
        let name = Validation.normalizeDeviceName(WKInterfaceDevice.current().name) ?? "Apple Watch"
        return DeviceDescriptor(platform: .watchos, name: name)
    }

    /// Automatic transfer from the iPhone (5.1).
    private func received(_ provision: WatchProvision) {
        guard phase == .setup, setup.step != .enrolling, !settings.wasUsed(enrollCode: provision.enrollCode) else { return }
        Task { await enroll(provision) }
    }

    private func enroll(_ provision: WatchProvision) async {
        guard let url = ServerURL.normalize(provision.serverUrl) else {
            setup.error = UserMessages.text(for: APIError.invalidServerURL)
            return
        }
        cancelPairing()
        setup.step = .enrolling
        setup.error = nil
        settings.markUsed(enrollCode: provision.enrollCode)
        do {
            let result = try await APIClient(baseURL: url).enroll(enrollCode: provision.enrollCode, device: deviceDescriptor)
            signedIn(result, serverURL: url)
        } catch {
            setup.step = .waiting
            setup.error = UserMessages.text(for: error)
        }
    }

    /// Pairing code (5.2): show a code, the phone app confirms it.
    func startPairing() {
        guard phase == .setup else { return }
        guard let url = ServerURL.normalize(store.serverURLString) else {
            setup.error = UserMessages.text(for: APIError.invalidServerURL)
            return
        }
        cancelPairing()
        setup.error = nil
        let api = APIClient(baseURL: url)
        let device = deviceDescriptor
        pairingTask = Task { [weak self] in
            do {
                let start = try await api.startPairing(device: device)
                let expiresAt = Date(timeIntervalSince1970: TimeInterval(start.expiresAt) / 1_000)
                self?.setup.step = .pairing(code: start.code, expiresAt: expiresAt)
                let interval = Duration.milliseconds(max(1_000, start.pollIntervalMs))
                while !Task.isCancelled {
                    try await Task.sleep(for: interval)
                    switch try await api.pollPairing(pairingId: start.pairingId) {
                    case .pending:
                        continue
                    case .approved(let result):
                        self?.signedIn(result, serverURL: url)
                        return
                    case .expired:
                        self?.setup.step = .pairingExpired
                        return
                    }
                }
            } catch is CancellationError {
                return
            } catch let error as APIError where error == .cancelled {
                return
            } catch {
                self?.setup.step = .waiting
                self?.setup.error = UserMessages.text(for: error)
            }
        }
    }

    func cancelPairing() {
        pairingTask?.cancel()
        pairingTask = nil
        if case .pairing = setup.step { setup.step = .waiting }
        if setup.step == .pairingExpired { setup.step = .waiting }
    }

    private func signedIn(_ result: AuthResult, serverURL: URL) {
        let credentials = StoredCredentials(serverURL: serverURL, token: result.deviceToken)
        do {
            try store.save(credentials)
        } catch {
            setup.step = .waiting
            setup.error = String(localized: "The sign-in could not be stored on this watch.")
            return
        }
        settings.deviceId = result.device.id
        settings.userName = result.user.displayName
        settings.callNumber = result.user.callNumber
        radio.credentials = credentials
        pairingTask = nil
        setup = SetupState()
        signOutReason = nil
        phase = .ready
        WKInterfaceDevice.current().play(.success)
    }

    // MARK: - Sign out

    /// "Geräteabmeldung": revokes this watch on the server, then forgets it.
    func signOut() async {
        if let credentials = radio.credentials, let deviceId = settings.deviceId {
            let api = APIClient(baseURL: credentials.serverURL, token: credentials.token)
            try? await api.revokeDevice(id: deviceId)
        }
        signOutLocally(reason: nil)
    }

    private func signOutLocally(reason: RadioStopReason?) {
        if radio.isOn { radio.turnOff() }
        radio.credentials = nil
        store.clearToken()
        settings.clearAccount()
        signOutReason = reason
        setup = SetupState()
        phase = .setup
    }

    // MARK: - Lifecycle

    /// The app became active: run a hardware request stored by the control.
    func becameActive() async {
        guard phase == .ready else {
            _ = SharedRadioState.takePendingHardwareRequest()
            return
        }
        await radio.handlePendingHardwareRequest()
    }

    /// `watchptt://radio/on` from the complication.
    func handle(_ url: URL) async {
        guard url.scheme == AppConstants.urlScheme, phase == .ready else { return }
        if url.host() == "radio", url.path() == "/on", !radio.isOn {
            await radio.turnOn()
        }
    }
}
