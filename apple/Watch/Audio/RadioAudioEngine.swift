import AVFoundation
import Foundation
import OpusKit
import WatchPTTKit

/// Audio of the radio (ARCHITECTURE 4.1, 4.3):
///
/// - `AVAudioSession` `.playAndRecord`, mode `.default`, activated with
///   `activate(options:completionHandler:)` when the user turns the radio on
///   in the foreground. Mode `.default` instead of `.voiceChat`: the effect of
///   `.voiceChat` on watchOS is not documented; echo is avoided by muting the
///   receive playout during the own transmission (half duplex like a radio).
/// - Capture: `AVAudioEngine` input tap → `AVAudioConverter` (48 kHz mono
///   Float32) → 20 ms frames → Opus → AES-GCM frame → `frameSink`.
///   The microphone runs for the whole radio session (it has to be started in
///   the foreground, watchOS); samples are only encoded while transmitting.
/// - Playout: `AVAudioSourceNode` pulls 20 ms frames from the `StreamMixer`
///   (all received streams mixed) plus signal tones.
///
/// Not isolated: `start`/`stop`/`reactivate` are called from the main actor,
/// the tap and render blocks run on audio threads and only touch thread-safe
/// objects (`Locked`, `StreamMixer`, `TxFrameSealer`).
///
/// Swift 6: AVFoundation's render and tap block types are not `@Sendable`, so
/// a closure literal written inside a `@MainActor` method would be inferred
/// main-actor isolated and trap in the runtime isolation check when the
/// engine calls it on its real-time threads. Every callback that AVFoundation
/// or `NotificationCenter` may call on another thread is therefore created
/// in a nonisolated static factory (`makeRenderBlock`, `makeTapBlock`) or
/// written as an explicit `@Sendable` closure.
final class RadioAudioEngine: @unchecked Sendable {
    enum StartError: Error, Equatable {
        case microphonePermissionDenied
        case activationFailed(String)
        case noInput
        case engineFailed(String)
    }

    static let sampleRate: Double = 48_000

    let mixer: StreamMixer
    let tones = TonePlayer(sampleRate: RadioAudioEngine.sampleRate)
    let sealer: TxFrameSealer

    /// Receives every sealed audio frame (capture thread).
    private let frameSink: @Sendable (Data) -> Void
    /// Interruption / engine failure (main thread).
    var onInterruption: (@MainActor @Sendable () -> Void)?

    private let session = AVAudioSession.sharedInstance()
    private let engine = AVAudioEngine()
    private let format: AVAudioFormat
    private var sourceNode: AVAudioSourceNode?
    private var observers: [NSObjectProtocol] = []
    private var running = false
    private let transmitting = Locked(false)
    /// Opus bit rate for the next encoded frames (PROTOCOL 9.4: the server's
    /// audio profile from `auth_ok` is authoritative). Read on the tap thread.
    private let bitrate = Locked(Int32(AudioProfile.standard.bitrate))

    init(keyRing: KeyRing, frameSink: @escaping @Sendable (Data) -> Void) {
        self.mixer = StreamMixer(frameSamples: Opus.frameSamples20ms) { OpusStreamDecoder() }
        self.sealer = TxFrameSealer(keyRing: keyRing)
        self.frameSink = frameSink
        self.format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.sampleRate, channels: 1, interleaved: false)!
    }

    var isRunning: Bool { running }

    // MARK: - Start / stop

    /// Requests microphone access, configures and activates the audio session
    /// and starts the engine. Must be called while the app is in the
    /// foreground (watchOS: recording can only start there).
    @MainActor
    func start(bitrate: Int) async throws {
        if running { return }
        setBitrate(bitrate)
        guard await AVAudioApplication.requestRecordPermission() else {
            throw StartError.microphonePermissionDenied
        }
        do {
            try session.setCategory(.playAndRecord, mode: .default, policy: .default, options: [])
        } catch {
            throw StartError.activationFailed(error.localizedDescription)
        }
        try await activateSession()
        try startEngine()
        observeSession()
        running = true
    }

    /// Stops capture and playout and deactivates the audio session.
    @MainActor
    func stop() {
        endTransmit()
        tones.stop()
        mixer.removeAll()
        removeObservers()
        if running {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        running = false
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Re-activates the running audio session. Workaround for watchOS
    /// 26.5/26.6 withdrawing the network path about 36 s after activation
    /// (Apple FB24377808, unofficial; ARCHITECTURE 4.3). Harmless when the
    /// session is already active.
    @MainActor
    func reactivate() async {
        guard running else { return }
        try? await activateSession()
        if !engine.isRunning {
            try? engine.start()
        }
    }

    /// Sets the Opus bit rate from the server's audio profile (`auth_ok`).
    /// Clamped to the range the server accepts for `OPUS_BITRATE`; applied by
    /// the capture thread before the next frame is encoded.
    func setBitrate(_ bitsPerSecond: Int) {
        let clamped = Int32(AudioProfile.clampedBitrate(bitsPerSecond))
        bitrate.withLock { $0 = clamped }
    }

    @MainActor
    private func activateSession() async throws {
        let session = self.session
        let activated: Bool = try await withCheckedThrowingContinuation { continuation in
            // @Sendable: the completion handler may run on any thread.
            session.activate(options: []) { @Sendable success, error in
                if let error {
                    continuation.resume(throwing: StartError.activationFailed(error.localizedDescription))
                } else {
                    continuation.resume(returning: success)
                }
            }
        }
        guard activated else { throw StartError.activationFailed("not activated") }
    }

    @MainActor
    private func startEngine() throws {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw StartError.noInput }
        guard let converter = AVAudioConverter(from: inputFormat, to: format) else {
            throw StartError.engineFailed("no converter for \(inputFormat)")
        }
        let initialBitrate = bitrate.current
        let encoder: OpusEncoder
        do {
            encoder = try OpusEncoder.watchPTT(bitrate: initialBitrate)
        } catch {
            throw StartError.engineFailed(String(describing: error))
        }

        // Playout: source node → main mixer → output.
        if sourceNode == nil {
            let renderBlock = Self.makeRenderBlock(renderer: PlayoutRenderer(mixer: mixer), tones: tones)
            let node = AVAudioSourceNode(format: format, renderBlock: renderBlock)
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            sourceNode = node
        }

        // Capture: tap → converter → framer → Opus → sealed frame.
        let processor = CaptureProcessor(
            converter: converter,
            outputFormat: format,
            encoder: encoder,
            encoderBitrate: initialBitrate,
            targetBitrate: bitrate
        )
        let tapBlock = Self.makeTapBlock(
            processor: processor,
            transmitting: transmitting,
            sealer: sealer,
            tones: tones,
            sink: frameSink
        )
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1_024, format: inputFormat, block: tapBlock)

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw StartError.engineFailed(error.localizedDescription)
        }
    }

    // MARK: - Audio thread callbacks

    /// Render block of the playout source node. Nonisolated and `@Sendable`:
    /// AVAudioEngine calls it on its real-time render thread.
    private static func makeRenderBlock(renderer: PlayoutRenderer, tones: TonePlayer) -> AVAudioSourceNodeRenderBlock {
        return { @Sendable isSilence, _, frameCount, bufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            guard let first = buffers.first, let data = first.mData else { return noErr }
            let count = Int(frameCount)
            let out = data.assumingMemoryBound(to: Float.self)
            renderer.render(into: out, count: count)
            tones.mix(into: out, count: count)
            for index in 1..<max(1, buffers.count) {
                if let other = buffers[index].mData {
                    other.copyMemory(from: data, byteCount: count * MemoryLayout<Float>.size)
                }
            }
            isSilence.pointee = false
            return noErr
        }
    }

    /// Input tap block. Nonisolated and `@Sendable`: AVAudioEngine calls it
    /// on its capture thread.
    private static func makeTapBlock(
        processor: CaptureProcessor,
        transmitting: Locked<Bool>,
        sealer: TxFrameSealer,
        tones: TonePlayer,
        sink: @escaping @Sendable (Data) -> Void
    ) -> AVAudioNodeTapBlock {
        return { @Sendable buffer, _ in
            let active = transmitting.current
            let packets = processor.process(buffer, transmitting: active, silence: tones.isPlaying)
            for packet in packets {
                if let frame = sealer.seal(opus: packet) {
                    sink(frame)
                }
            }
        }
    }

    // MARK: - Transmit

    /// Starts encoding for `target`; the sequence number restarts at 0.
    func beginTransmit(_ target: TxTarget) {
        sealer.begin(target)
        transmitting.withLock { $0 = true }
    }

    /// Transport switch during a transmission: restart the sequence at 0.
    func restartTransmit(_ target: TxTarget) {
        sealer.begin(target)
    }

    func endTransmit() {
        transmitting.withLock { $0 = false }
        sealer.end()
    }

    // MARK: - Session notifications

    @MainActor
    private func observeSession() {
        removeObservers()
        let center = NotificationCenter.default
        let interrupted: @Sendable (Notification) -> Void = { [weak self] notification in
            guard let self else { return }
            if notification.name == AVAudioSession.interruptionNotification {
                let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                guard raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .began else { return }
            }
            Task { @MainActor in
                // ARCHITECTURE 4.3: after an interruption the app has to come
                // to the foreground once; the radio stops and shows why.
                self.onInterruption?()
            }
        }
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: nil, using: interrupted))
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: nil, using: interrupted))
        // @Sendable: posted on an arbitrary thread (queue nil).
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { @Sendable [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                guard self.running else { return }
                // Route change: the engine stopped; restart it if possible.
                if !self.engine.isRunning {
                    do {
                        try self.engine.start()
                    } catch {
                        self.onInterruption?()
                    }
                }
            }
        })
    }

    @MainActor
    private func removeObservers() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
    }
}

/// Converts captured buffers to 48 kHz mono, cuts 20 ms frames and encodes
/// them. Used only from the input tap thread (calls are serialized).
private final class CaptureProcessor: @unchecked Sendable {
    private final class InputBox: @unchecked Sendable {
        var buffer: AVAudioPCMBuffer?
        init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
    }

    private let converter: AVAudioConverter
    private let outputFormat: AVAudioFormat
    private let encoder: OpusEncoder
    /// Bit rate requested by the server profile (written on the main actor).
    private let targetBitrate: Locked<Int32>
    /// Bit rate currently configured in `encoder`.
    private var encoderBitrate: Int32
    private var framer = PCMFramer(frameSamples: Opus.frameSamples20ms)
    private var wasTransmitting = false

    init(converter: AVAudioConverter, outputFormat: AVAudioFormat, encoder: OpusEncoder, encoderBitrate: Int32, targetBitrate: Locked<Int32>) {
        self.converter = converter
        self.outputFormat = outputFormat
        self.encoder = encoder
        self.encoderBitrate = encoderBitrate
        self.targetBitrate = targetBitrate
    }

    /// Returns the Opus packets completed by `buffer` (empty when idle).
    func process(_ buffer: AVAudioPCMBuffer, transmitting: Bool, silence: Bool) -> [[UInt8]] {
        guard transmitting else {
            if wasTransmitting {
                wasTransmitting = false
                framer.reset()
            }
            return []
        }
        if !wasTransmitting {
            // New transmission: fresh encoder state and no stale samples.
            wasTransmitting = true
            framer.reset()
            try? encoder.reset()
            converter.reset()
        }
        applyBitrate()
        guard let converted = convert(buffer), let channel = converted.floatChannelData?[0] else { return [] }
        let count = Int(converted.frameLength)
        let samples: [Float] = silence
            ? [Float](repeating: 0, count: count)
            : Array(UnsafeBufferPointer(start: channel, count: count))
        var packets: [[UInt8]] = []
        for frame in framer.append(samples) {
            if let packet = try? encoder.encode(frame), !packet.isEmpty {
                packets.append(packet)
            }
        }
        return packets
    }

    /// Applies a changed server bit rate (Opus allows changing it between
    /// frames; the encoder is confined to this thread).
    private func applyBitrate() {
        let target = targetBitrate.current
        guard target != encoderBitrate else { return }
        if (try? encoder.setBitrate(target)) != nil {
            encoderBitrate = target
        }
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }
        let input = InputBox(buffer)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            guard let next = input.buffer else {
                inputStatus.pointee = .noDataNow
                return nil
            }
            input.buffer = nil
            inputStatus.pointee = .haveData
            return next
        }
        guard status != .error, error == nil else { return nil }
        return output
    }
}
