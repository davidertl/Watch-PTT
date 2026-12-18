import Foundation

/// The two radio transports (PROTOCOL 9).
public enum TransportKind: String, Sendable, Codable, Equatable {
    /// `wss://<domain>/v1/radio` (NWConnection on watchOS).
    case webSocket
    /// HTTPS fallback with record streaming (PROTOCOL 9.6).
    case https
}

/// Why a transport connection ended.
public enum TransportCloseReason: Equatable, Sendable {
    /// WebSocket did not reach `ready` within the connect timeout (PROTOCOL 10: 5 s).
    case connectTimeout
    /// The network path is unsatisfied (e.g. low-level networking not allowed).
    case pathUnsatisfied
    /// `auth_error` (WebSocket) or the mapped REST error (HTTPS session creation).
    case authFailed(reason: String)
    /// The server closed the connection (close code if known).
    case closedByServer(code: Int?, reason: String?)
    /// Network or protocol failure.
    case networkError(String)
    /// The client closed the transport.
    case closedByClient
}

/// Events delivered by a transport. `.opened` always comes first, `.closed`
/// last and exactly once.
public enum TransportEvent: Sendable {
    /// Authenticated (`auth_ok` or HTTPS session created).
    case opened(AuthOk)
    /// A JSON control message from the server.
    case message(ServerMessage)
    /// A binary audio frame (PROTOCOL 9.4), not yet validated.
    case audio(Data)
    case closed(TransportCloseReason)
}

/// A radio connection. Implementations (WebSocket via NWConnection, HTTPS
/// fallback via URLSession) live in the watch app; the protocol logic is in
/// `RadioSession`. A transport is used for exactly one connection attempt.
public protocol RadioTransport: AnyObject, Sendable {
    var kind: TransportKind { get }
    /// Identifies the connection attempt in `RadioSession` events.
    var generation: Int { get }
    /// Connects and authenticates. Events go to the handler given on creation.
    func start()
    /// Sends a JSON control message (ignored when not open).
    func send(_ message: ClientMessage)
    /// Sends one audio frame (ignored when not open).
    func sendAudio(_ frame: Data)
    /// Closes the connection; emits `.closed(.closedByClient)` if still open.
    func close()
}

/// Reconnect delays.
public struct Backoff: Equatable, Sendable {
    public var delays: [TimeInterval]

    public init(delays: [TimeInterval] = [0, 1, 2, 4, 8, 15]) {
        precondition(!delays.isEmpty)
        self.delays = delays
    }

    /// Delay before reconnect attempt number `attempt` (0-based).
    public func delay(forAttempt attempt: Int) -> TimeInterval {
        delays[min(max(0, attempt), delays.count - 1)]
    }
}
