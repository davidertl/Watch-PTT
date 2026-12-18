import Foundation
import Network

/// Reports network path changes (PROTOCOL 10: an unsatisfied path while on
/// the WebSocket switches to the HTTPS fallback).
///
/// A cancelled `NWPathMonitor` cannot be restarted, so every `start` creates
/// a new monitor.
@MainActor
final class NetworkPathObserver {
    private let queue = DispatchQueue(label: "watchptt.path")
    private var monitor: NWPathMonitor?

    /// `onChange` runs on the main actor with `true` when the path is satisfied.
    func start(onChange: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let satisfied = path.status == .satisfied
            Task { @MainActor in onChange(satisfied) }
        }
        monitor.start(queue: queue)
        self.monitor = monitor
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
    }
}
