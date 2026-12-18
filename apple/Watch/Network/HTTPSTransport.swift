import Foundation
import WatchPTTKit

/// Transport 2: HTTPS fallback (PROTOCOL 9.6). Always allowed on watchOS,
/// higher latency than the WebSocket.
///
/// - `POST /v1/radio/http/session` creates the session (= `auth_ok`).
/// - `GET …/down?cursor=n` is streamed with a `URLSessionDataDelegate`;
///   records are decoded as they arrive, then the next request starts
///   immediately with `cursor = X-Cursor-Start + records received`.
/// - `POST …/up` carries batched records: control messages immediately,
///   audio frames every 100 ms; requests are serialized.
/// - `DELETE …/:sessionId` on close.
///
/// All state is confined to `queue` (also the URLSession delegate queue).
final class HTTPSTransport: NSObject, RadioTransport, URLSessionDataDelegate, @unchecked Sendable {
    let kind: TransportKind = .https
    let generation: Int

    /// PROTOCOL 9.6: recommended audio batching interval.
    static let uploadInterval: TimeInterval = 0.1
    /// PROTOCOL 9.6: maximum body of one `up` request.
    static let maxUploadBytes = 64 * 1024

    private enum State {
        case idle
        case creating
        case open
        case closed
    }

    private let api: APIClient
    private let client: ClientInfo
    private let queue: DispatchQueue
    private let operationQueue: OperationQueue
    private let onEvent: @Sendable (TransportEvent) -> Void
    private var urlSession: URLSession?

    private var state: State = .idle
    private var sessionId: String?
    private var pollTimeout: TimeInterval = Double(WatchPTTProtocol.defaultPollTimeoutMs) / 1_000

    // Downstream
    private var cursor = 0
    private var downTask: URLSessionDataTask?
    private var downDecoder = RecordStreamDecoder()
    private var downCursorStart: Int?
    private var downRecordCount = 0
    private var downErrorBody = Data()

    // Upstream
    private var pendingUp: [Record] = []
    private var pendingUpBytes = 0
    private var uploadInFlight = false
    private var flushTimer: DispatchSourceTimer?

    init(generation: Int, api: APIClient, client: ClientInfo, queue: DispatchQueue, onEvent: @escaping @Sendable (TransportEvent) -> Void) {
        self.generation = generation
        self.api = api
        self.client = client
        self.queue = queue
        self.onEvent = onEvent
        let operationQueue = OperationQueue()
        operationQueue.underlyingQueue = queue
        operationQueue.maxConcurrentOperationCount = 1
        self.operationQueue = operationQueue
        super.init()
    }

    func start() {
        queue.async { self.startOnQueue() }
    }

    func send(_ message: ClientMessage) {
        queue.async {
            guard self.state == .open, let record = try? Record.control(message) else { return }
            self.enqueue(record)
            self.flushUploads()
        }
    }

    func sendAudio(_ frame: Data) {
        queue.async {
            guard self.state == .open else { return }
            self.enqueue(Record(type: .audio, body: frame))
            // Sent by the 100 ms flush timer.
        }
    }

    func close() {
        queue.async { self.finish(.closedByClient, deleteSession: true) }
    }

    // MARK: - Session

    private func startOnQueue() {
        guard state == .idle else { return }
        state = .creating
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        urlSession = URLSession(configuration: configuration, delegate: self, delegateQueue: operationQueue)

        let api = self.api
        let client = self.client
        Task {
            let result: Result<AuthOk, any Error>
            do {
                result = .success(try await api.createRadioHTTPSession(client: client))
            } catch {
                result = .failure(error)
            }
            self.queue.async { self.sessionCreationFinished(result) }
        }
    }

    private func sessionCreationFinished(_ result: Result<AuthOk, any Error>) {
        switch result {
        case .success(let authOk):
            sessionCreated(authOk)
        case .failure(let error as APIError):
            if let reason = error.radioAuthErrorReason {
                finish(.authFailed(reason: reason), deleteSession: false)
            } else {
                finish(.networkError(String(describing: error)), deleteSession: false)
            }
        case .failure(let error):
            finish(.networkError(error.localizedDescription), deleteSession: false)
        }
    }

    private func sessionCreated(_ authOk: AuthOk) {
        guard state == .creating else {
            // Closed while creating: end the server session right away.
            deleteRemoteSession(authOk.sessionId)
            return
        }
        state = .open
        sessionId = authOk.sessionId
        if let ms = authOk.pollTimeoutMs { pollTimeout = Double(ms) / 1_000 }
        startFlushTimer()
        onEvent(.opened(authOk))
        startDown()
    }

    // MARK: - Downstream

    private func startDown() {
        guard state == .open, let sessionId, let urlSession else { return }
        guard var request = try? api.makeRequest(method: "GET", path: "v1/radio/http/\(sessionId)/down", body: nil, auth: true).urlRequest,
              var components = request.url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }) else {
            finish(.networkError("invalid down URL"), deleteSession: false)
            return
        }
        components.queryItems = [URLQueryItem(name: "cursor", value: String(cursor))]
        request.url = components.url
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        // Idle timeout between data: the response ends after pollTimeoutMs.
        request.timeoutInterval = pollTimeout + 15
        downDecoder.reset()
        downCursorStart = nil
        downRecordCount = 0
        downErrorBody = Data()
        let task = urlSession.dataTask(with: request)
        downTask = task
        task.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard dataTask === downTask, state == .open else { return }
        guard let response = dataTask.response as? HTTPURLResponse else { return }
        guard response.statusCode == 200 else {
            if downErrorBody.count < 4_096 { downErrorBody.append(data) }
            return
        }
        if downCursorStart == nil {
            downCursorStart = (response.value(forHTTPHeaderField: "X-Cursor-Start")).flatMap(Int.init) ?? cursor
        }
        let records: [Record]
        do {
            records = try downDecoder.feed(data)
        } catch {
            finish(.networkError("malformed records"), deleteSession: true)
            return
        }
        for record in records {
            downRecordCount += 1
            switch record.type {
            case .json:
                if let message = try? ServerMessage.decode(record.body) {
                    onEvent(.message(message))
                }
            case .audio:
                onEvent(.audio(record.body))
            }
            guard state == .open else { return }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard task === downTask else { return }
        downTask = nil
        guard state == .open else { return }
        if let error {
            finish(.networkError(error.localizedDescription), deleteSession: false)
            return
        }
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200:
            if let start = downCursorStart {
                cursor = start + downRecordCount
            }
            startDown()
        case 404:
            // `session_closed`: the server ended the session (kicked, timeout).
            finish(.closedByServer(code: nil, reason: "session_closed"), deleteSession: false)
        case 401:
            finish(.authFailed(reason: AuthErrorReason.invalidToken), deleteSession: false)
        default:
            finish(.networkError("down: HTTP \(status)"), deleteSession: false)
        }
    }

    // MARK: - Upstream

    private func enqueue(_ record: Record) {
        let size = Record.headerLength + record.body.count
        // Never let a stalled upload grow without bound (about 2 s of audio).
        if pendingUpBytes + size > Self.maxUploadBytes * 2, record.type == .audio { return }
        pendingUp.append(record)
        pendingUpBytes += size
    }

    private func startFlushTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let interval = Self.uploadInterval
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.flushUploads() }
        flushTimer = timer
        timer.resume()
    }

    private func flushUploads() {
        guard state == .open, !uploadInFlight, !pendingUp.isEmpty, let sessionId, let urlSession else { return }
        var batch: [Record] = []
        var bytes = 0
        while let next = pendingUp.first {
            let size = Record.headerLength + next.body.count
            if !batch.isEmpty, bytes + size > Self.maxUploadBytes { break }
            batch.append(next)
            bytes += size
            pendingUp.removeFirst()
        }
        pendingUpBytes -= bytes
        guard var request = try? api.makeRequest(method: "POST", path: "v1/radio/http/\(sessionId)/up", body: nil, auth: true).urlRequest else { return }
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.httpBody = Record.encode(batch)
        request.timeoutInterval = 15
        uploadInFlight = true
        let task = urlSession.dataTask(with: request) { [weak self] _, response, error in
            // Completion handlers run on the delegate queue (= `queue`).
            guard let self else { return }
            self.uploadInFlight = false
            guard self.state == .open else { return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if error != nil {
                self.finish(.networkError("up failed"), deleteSession: false)
            } else if status == 404 {
                self.finish(.closedByServer(code: nil, reason: "session_closed"), deleteSession: false)
            } else if status == 401 {
                self.finish(.authFailed(reason: AuthErrorReason.invalidToken), deleteSession: false)
            } else if status == 429 {
                // Rate limited: drop the batch, keep going.
                self.flushUploads()
            } else if !(200..<300).contains(status) {
                self.finish(.networkError("up: HTTP \(status)"), deleteSession: false)
            } else {
                self.flushUploads()
            }
        }
        task.resume()
    }

    // MARK: - Closing

    private func finish(_ reason: TransportCloseReason, deleteSession: Bool) {
        guard state != .closed else { return }
        state = .closed
        flushTimer?.cancel()
        flushTimer = nil
        downTask?.cancel()
        downTask = nil
        pendingUp.removeAll()
        pendingUpBytes = 0
        if deleteSession, let sessionId {
            deleteRemoteSession(sessionId)
        }
        // Releases the delegate (self) once the cancelled tasks finished.
        urlSession?.finishTasksAndInvalidate()
        urlSession = nil
        onEvent(.closed(reason))
    }

    /// Best effort: the server also ends the session after 60 s without a
    /// `down` call. Uses the transport's `APIClient` and thereby its shared
    /// HTTP client (no `URLSession` per request).
    private func deleteRemoteSession(_ sessionId: String) {
        let api = self.api
        Task.detached {
            try? await api.deleteRadioHTTPSession(sessionId: sessionId)
        }
    }
}
