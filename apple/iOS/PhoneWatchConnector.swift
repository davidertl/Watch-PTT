import Foundation
import Observation
import WatchConnectivity
import WatchPTTKit

/// Sends the enrollment data to the Apple Watch (PROTOCOL 5.1):
/// `transferUserInfo` (queued, delivered in the background) and
/// `updateApplicationContext` (latest state), both with key `provision`.
@MainActor
@Observable
final class PhoneWatchConnector: NSObject, WCSessionDelegate {
    enum SendError: Error {
        case notSupported
        case notActivated
        case notPaired
        case appNotInstalled
    }

    let isSupported = WCSession.isSupported()
    private(set) var isActivated = false
    private(set) var isPaired = false
    private(set) var isWatchAppInstalled = false

    func activate() {
        guard isSupported else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func send(_ provision: WatchProvision) throws {
        guard isSupported else { throw SendError.notSupported }
        let session = WCSession.default
        guard session.activationState == .activated else { throw SendError.notActivated }
        guard session.isPaired else { throw SendError.notPaired }
        guard session.isWatchAppInstalled else { throw SendError.appNotInstalled }
        let payload = provision.watchConnectivityPayload
        session.transferUserInfo(payload)
        try session.updateApplicationContext(payload)
    }

    private func update(activated: Bool, paired: Bool, installed: Bool) {
        isActivated = activated
        isPaired = paired
        isWatchAppInstalled = installed
    }

    // MARK: WCSessionDelegate (called on a background queue)

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        let activated = activationState == .activated
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        Task { @MainActor in self.update(activated: activated, paired: paired, installed: installed) }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        let activated = session.activationState == .activated
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        Task { @MainActor in self.update(activated: activated, paired: paired, installed: installed) }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        // Switching between paired watches: activate the new session.
        session.activate()
    }
}
