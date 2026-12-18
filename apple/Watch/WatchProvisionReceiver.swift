import Foundation
import WatchConnectivity
import WatchPTTKit

/// Receives the enrollment data from the iPhone (PROTOCOL 5.1, key
/// `provision`), sent with `transferUserInfo` and `updateApplicationContext`.
@MainActor
final class WatchProvisionReceiver: NSObject, WCSessionDelegate {
    /// Called on the main actor for every received provision.
    var onProvision: ((WatchProvision) -> Void)?

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    /// Re-reads the last application context (e.g. after signing out).
    func checkApplicationContext() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        if let provision = WatchProvision(watchConnectivityPayload: WCSession.default.receivedApplicationContext) {
            onProvision?(provision)
        }
    }

    private func deliver(_ provision: WatchProvision?) {
        guard let provision else { return }
        onProvision?(provision)
    }

    // MARK: WCSessionDelegate (called on a background queue)

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        guard activationState == .activated else { return }
        let provision = WatchProvision(watchConnectivityPayload: session.receivedApplicationContext)
        Task { @MainActor in self.deliver(provision) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let provision = WatchProvision(watchConnectivityPayload: applicationContext)
        Task { @MainActor in self.deliver(provision) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let provision = WatchProvision(watchConnectivityPayload: userInfo)
        Task { @MainActor in self.deliver(provision) }
    }
}
