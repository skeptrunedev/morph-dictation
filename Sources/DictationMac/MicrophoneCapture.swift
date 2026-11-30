import Foundation
import AVFoundation
import AudioToolbox
import DictationCore

public enum AudioCaptureEvent: Sendable {
    case began(UUID, down: TimeInterval)
    case startup(UUID, milliseconds: Double)
    case firstBuffer(UUID, milliseconds: Double?)
    case pcm(UUID, Data, level: Double)
    case ended(UUID, up: TimeInterval)
    case error(UUID?, DictationError)
    case deviceChanged
}

/// Resamples hardware buffers and emits the same PCM chunks used by the client.
/// All calls are serialized on the audio processing queue.
public final class CaptureProcessor {
    private var converter: PCMConverter
    private var chunker = PCMChunker()
    private var level = 0.0
    private let emit: (Data, Double) -> Void
    public init(format: AVAudioFormat, emit: @escaping (Data, Double) -> Void) throws {
        converter = try PCMConverter(input: format); self.emit = emit
    }
    public func consume(_ buffer: AVAudioPCMBuffer) throws { process(try converter.convert(buffer)) }
    public func changeFormat(_ format: AVAudioFormat) throws {
        process(try converter.finish())
        converter = try PCMConverter(input: format)
    }
    public func finish() throws {
        process(try converter.finish())
        let final = chunker.finish()
        if !final.isEmpty { emit(final, level) }
    }
    private func process(_ pcm: Data) {
        level = PCMConverter.rms(pcm, previous: level)
        for chunk in chunker.append(pcm) { emit(chunk, level) }
    }
}

public final class MicrophoneCapture: @unchecked Sendable {
    public let events: AsyncStream<AudioCaptureEvent>
    private let output: AsyncStream<AudioCaptureEvent>.Continuation
    private let control = DispatchQueue(label: "com.morph.dictation.capture", qos: .userInteractive)
    private let processing = DispatchQueue(label: "com.morph.dictation.audio", qos: .userInteractive)
    private enum Mode { case stopped, ready, recording(UUID) }
    private var mode = Mode.stopped // control queue only
    private var engine: AVAudioEngine?
    private var processor: CaptureProcessor? // processing queue only
    private struct CaptureTiming {
        let id: UUID
        let down: TimeInterval
        var reported = false
    }
    private var timing: CaptureTiming? // processing queue only
    private var inputGeneration: UUID? // processing queue only
    private var configurationObserver: NSObjectProtocol?
    private var deviceObserver: AudioDeviceObserver?
    private var selectedUID: String?
    private var keepReady = false
    private var tapInstalled = false
    public init() {
        let channel = AsyncStream<AudioCaptureEvent>.makeStream()
        events = channel.stream; output = channel.continuation
        deviceObserver = AudioDeviceObserver(queue: control) { [weak self] in self?.rebuild() }
    }
    deinit {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
    }
    public func configure(uid: String?, keepReady: Bool) {
        control.async {
            let changed = uid != self.selectedUID
            self.selectedUID = uid; self.keepReady = keepReady
            if changed { self.rebuild() }
            if case .ready = self.mode, !keepReady { self.destroyEngine(); self.mode = .stopped }
            // Keeping ready only starts after the user has granted microphone access.
            if case .stopped = self.mode, keepReady, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
                do { try self.prepareEngine(); self.mode = .ready }
                catch { self.destroyEngine(); self.report(error, id: nil) }
            }
        }
    }
    public func start(id: UUID, down: TimeInterval) {
        control.async { [self] in
            guard case .recording = self.mode else {
                guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                    self.output.yield(.error(id, .local("Microphone access is required. Choose Open Morph Dictation from the menu.", code: "microphone_permission_required")))
                    self.output.yield(.firstBuffer(id, milliseconds: nil)); return
                }
                do {
                    let start = ProcessInfo.processInfo.systemUptime
                    if self.engine == nil { try self.prepareEngine(start: false) }
                    guard let engine = self.engine else { return }
                    let format = engine.inputNode.inputFormat(forBus: 0)
                    try self.processing.sync {
                        self.processor = try CaptureProcessor(format: format) { [weak self] data, level in self?.output.yield(.pcm(id, data, level: level)) }
                        self.timing = CaptureTiming(id: id, down: down)
                        self.output.yield(.began(id, down: down))
                    }
                    self.mode = .recording(id)
                    try engine.start()
                    let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
                    self.output.yield(.startup(id, milliseconds: elapsed))
                } catch {
                    self.mode = .stopped; self.destroyEngine()
                    self.processing.sync {
                        if self.timing == nil { self.output.yield(.firstBuffer(id, milliseconds: nil)) }
                        self.finishTiming(); self.processor = nil
                    }
                    self.report(error, id: id)
                }
                return
            }
        }
    }
    public func stop(id: UUID, up: TimeInterval) {
        control.async { [self] in
            guard case .recording(let current) = self.mode, current == id else {
                self.output.yield(.ended(id, up: up)); return
            }
            // Stop delivery first, then drain all buffers already copied from the tap.
            self.engine?.stop()
            if self.tapInstalled { self.engine?.inputNode.removeTap(onBus: 0); self.tapInstalled = false }
            self.processing.sync {
                do { try self.processor?.finish() } catch { self.report(error, id: id) }
                self.processor = nil; self.finishTiming()
                self.output.yield(.ended(id, up: up))
            }
            self.mode = .stopped
            self.destroyEngine()
            if self.keepReady {
                do { try self.prepareEngine(); self.mode = .ready }
                catch { self.destroyEngine(); self.report(error, id: nil) }
            }
        }
    }
    public func shutdown() {
        suspend()
    }
    /// A sleep notification must not return while a prepared input still owns
    /// the device. Discard the converter tail; the coordinator clears this turn.
    public func suspend() {
        control.sync {
            keepReady = false; destroyEngine(); mode = .stopped
            processing.sync { processor = nil; finishTiming() }
        }
    }
    private func prepareEngine(start: Bool = true) throws {
        let engine = AVAudioEngine()
        self.engine = engine // teardown also owns partially prepared engines
        try AudioDevices.select(uid: selectedUID, engine: engine)
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw DictationError.local("No microphone is available. Connect a microphone or choose System Default.", code: "microphone_unavailable")
        }
        let generation = UUID()
        processing.sync { inputGeneration = generation }
        // Plain hardware input: never enable voice processing.
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 100), format: format) { [weak self] buffer, _ in
            let capturedAt = ProcessInfo.processInfo.systemUptime
            guard let self, let copy = Self.copy(buffer) else { return }
            self.processing.async {
                guard self.inputGeneration == generation, let timing = self.timing,
                      capturedAt >= timing.down, copy.frameLength > 0 else { return }
                if !timing.reported {
                    self.timing?.reported = true
                    self.output.yield(.firstBuffer(timing.id, milliseconds: (capturedAt - timing.down) * 1000))
                }
                do { try self.processor?.consume(copy) } catch { self.report(error, id: nil) }
            }
        }
        tapInstalled = true
        configurationObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            self?.control.async { [weak self] in self?.rebuild() }
        }
        engine.prepare()
        if start { try engine.start() }
    }
    private func destroyEngine() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver); self.configurationObserver = nil }
        engine?.stop()
        if tapInstalled { engine?.inputNode.removeTap(onBus: 0); tapInstalled = false }
        engine?.reset()
        if let unit = engine?.inputNode.audioUnit {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
        }
        processing.sync { inputGeneration = nil }
        engine = nil
    }
    private func rebuild() {
        guard engine != nil else { output.yield(.deviceChanged); return }
        let previous = mode
        destroyEngine()
        do {
            try prepareEngine(start: false)
            if case .recording = previous, let format = engine?.inputNode.inputFormat(forBus: 0) {
                try processing.sync { try processor?.changeFormat(format) }
            }
            try engine?.start()
            output.yield(.deviceChanged)
        } catch {
            destroyEngine()
            // Preserve processor tail and all PCM already sent to the coordinator.
            if case .recording(let id) = previous {
                processing.sync { try? processor?.finish(); processor = nil; finishTiming() }
                output.yield(.ended(id, up: ProcessInfo.processInfo.systemUptime))
                report(error, id: nil)
            } else { report(error, id: nil) }
            mode = .stopped
        }
    }
    private func finishTiming() {
        if let timing, !timing.reported { output.yield(.firstBuffer(timing.id, milliseconds: nil)) }
        timing = nil
    }
    private func report(_ error: Error, id: UUID?) {
        output.yield(.error(id, (error as? DictationError) ?? .local("Microphone capture failed: \(error.localizedDescription)", code: "microphone_capture_failed")))
    }
    private static func copy(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else { return nil }
        copy.frameLength = source.frameLength
        let from = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: source.audioBufferList))
        let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (input, output) in zip(from, to) {
            if let source = input.mData, let target = output.mData { memcpy(target, source, Int(min(input.mDataByteSize, output.mDataByteSize))) }
        }
        return copy
    }
}
