import Foundation
import Network
import WatchPTTKit

/// Transport 1: WebSocket `wss://<server>/v1/radio` with Network.framework
/// (`NWConnection` + `NWProtocolWebSocket`, PROTOCOL 9 and 10).
///
/// watchOS only grants this low-level networking while an audio session is
/// active (TN3135); the radio controller therefore creates this transport only
/// after the audio session was activated. `URLSessionWebSocketTask` is not
/// used on purpose (PROTOCOL 10 names `NWConnection`).
///
/// All state is confined to `queue`.
final class WebSocketTransport: RadioTransport, @unchecked Sendable {
    let kind: TransportKind = .webSocket
    let generation: Int

    /// PROTOCOL 10: the connection must be `ready` within 5 s.
    static let readyTimeout: TimeInterval = 5
    /// The server closes unauthenticated connections after 10 s (PROTOCOL 9.1).
    static let authTimeout: TimeInterval = 10

    private enum State {
        case idle
        case connecting
        case authenticating
        case open
        case closed
    }

    private let url: URL
    private let token: String
    private let client: ClientInfo
    private let queue: DispatchQueue
    private let onEvent: @Sendable (TransportEvent) -> Void

    private var state: State = .idle
    private var connection: NWConnection?
    private var timeoutWork: DispatchWorkItem?
    private var heartbeat: DispatchSourceTimer?

    /// - Parameters:
    ///   - url: `wss://…/v1/radio` (`ws://` only for loopback development servers).
    ///   - onEvent: receives the transport events on `queue`.
    init(generation: Int, url: URL, token: String, client: ClientInfo, queue: DispatchQueue, onEvent: @escaping @Sendable (TransportEvent) -> Void) {
        self.generation = generation
        self.url = url
        self.token = token
        self.client = client
        self.queue = queue
        self.onEvent = onEvent
    }

    func start() {
        queue.async { self.startOnQueue() }
    }

    func send(_ message: ClientMessage) {
        queue.async {
            guard self.state == .open || (self.state == .authenticating && message.type == "auth") else { return }
            guard let data = try? message.jsonData() else { return }
            self.write(data, opcode: .text)
        }
    }

    func sendAudio(_ frame: Data) {
        queue.async {
            guard self.state == .open else { return }
            self.write(frame, opcode: .binary)
        }
    }

    func close() {
        queue.async { self.finish(.closedByClient) }
    }

    // MARK: - Connection

    private func startOnQueue() {
        guard state == .idle else { return }
        let webSocket = NWProtocolWebSocket.Options()
        webSocket.autoReplyPing = true
        webSocket.maximumMessageSize = 64 * 1024

        let parameters: NWParameters = url.scheme?.lowercased() == "ws" ? .tcp : .tls
        parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)

        let connection = NWConnection(to: .url(url), using: parameters)
        connection.stateUpdateHandler = { [weak self] newState in
            self?.handle(newState)
        }
        self.connection = connection
        state = .connecting
        schedule(timeout: Self.readyTimeout) { [weak self] in
            // Not ready in time: the radio session switches to HTTPS.
            self?.finish(.connectTimeout)
        }
        connection.start(queue: queue)
    }

    private func handle(_ newState: NWConnection.State) {
        switch newState {
        case .ready:
            guard state == .connecting else { return }
            state = .authenticating
            schedule(timeout: Self.authTimeout) { [weak self] in
                self?.finish(.networkError("authentication timeout"))
            }
            receiveNext()
            if let data = try? ClientMessage.auth(token: token, client: client).jsonData() {
                write(data, opcode: .text)
            }
        case .waiting(let error):
            // watchOS without permission for low-level networking: the path
            // is unsatisfied (PROTOCOL 10: switch to HTTPS right away).
            if connection?.currentPath?.status == .unsatisfied {
                finish(.pathUnsatisfied)
            } else if state == .open || state == .authenticating {
                finish(.networkError(error.localizedDescription))
            }
            // Otherwise keep waiting until the ready timeout fires.
        case .failed(let error):
            if state == .connecting {
                // Never became ready: treated like the ready timeout.
                finish(.connectTimeout)
            } else {
                finish(.networkError(error.localizedDescription))
            }
        case .cancelled:
            finish(.closedByClient)
        default:
            break
        }
    }

    private func receiveNext() {
        connection?.receiveMessage { [weak self] content, context, _, error in
            guard let self else { return }
            if let error {
                self.finish(.networkError(error.localizedDescription))
                return
            }
            if let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata {
                switch metadata.opcode {
                case .text:
                    self.handleText(content ?? Data())
                case .binary:
                    if let content, self.state == .open {
                        self.onEvent(.audio(content))
                    }
                case .close:
                    self.finish(.closedByServer(code: Self.closeCode(metadata.closeCode), reason: nil))
                    return
                default:
                    break
                }
            }
            // End of stream without a close frame (peer closed the TCP/TLS
            // connection): stop here instead of re-arming the receive, which
            // would complete again immediately.
            if context?.isFinal == true || (content == nil && context == nil) {
                self.finish(.closedByServer(code: nil, reason: nil))
                return
            }
            if self.state == .authenticating || self.state == .open {
                self.receiveNext()
            }
        }
    }

    private func handleText(_ data: Data) {
        guard let message = try? ServerMessage.decode(data) else { return }
        switch state {
        case .authenticating:
            switch message {
            case .authOk(let authOk):
                state = .open
                cancelTimeout()
                startHeartbeat(milliseconds: authOk.heartbeatMs)
                onEvent(.opened(authOk))
            case .authError(let reason):
                finish(.authFailed(reason: reason))
            default:
                break
            }
        case .open:
            onEvent(.message(message))
        default:
            break
        }
    }

    private func write(_ data: Data, opcode: NWProtocolWebSocket.Opcode) {
        guard let connection else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: opcode)
        let context = NWConnection.ContentContext(identifier: opcode == .text ? "text" : "binary", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { [weak self] error in
            guard let self, let error else { return }
            self.queue.async { self.finish(.networkError(error.localizedDescription)) }
        })
    }

    // MARK: - Timers

    private func schedule(timeout: TimeInterval, _ action: @escaping @Sendable () -> Void) {
        cancelTimeout()
        let work = DispatchWorkItem(block: action)
        timeoutWork = work
        queue.asyncAfter(deadline: .now() + timeout, execute: work)
    }

    private func cancelTimeout() {
        timeoutWork?.cancel()
        timeoutWork = nil
    }

    private func startHeartbeat(milliseconds: Int) {
        let interval = Double(max(1_000, milliseconds)) / 1_000
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            guard let self, self.state == .open, let data = try? ClientMessage.ping.jsonData() else { return }
            self.write(data, opcode: .text)
        }
        heartbeat = timer
        timer.resume()
    }

    // MARK: - Closing

    /// Ends the transport once; `.closed` is the last event.
    private func finish(_ reason: TransportCloseReason) {
        guard state != .closed else { return }
        state = .closed
        cancelTimeout()
        heartbeat?.cancel()
        heartbeat = nil
        if let connection {
            connection.stateUpdateHandler = nil
            connection.cancel()
        }
        connection = nil
        onEvent(.closed(reason))
    }

    private static func closeCode(_ code: NWProtocolWebSocket.CloseCode) -> Int? {
        switch code {
        case .protocolCode(let defined): return Int(defined.rawValue)
        case .applicationCode(let value): return Int(value)
        case .privateCode(let value): return Int(value)
        @unknown default: return nil
        }
    }
}
