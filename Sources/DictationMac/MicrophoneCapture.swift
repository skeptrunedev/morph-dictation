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
    case log(String, [String: String])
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
    public func consume(_ buffer: AVAudioPCMBuffer) throws {
        // Hardware can change format before its notification reaches control.
        // Preserve this buffer and the existing PCM chunker's partial output.
        try changeFormat(buffer.format)
        process(try converter.convert(buffer))
    }
    public func changeFormat(_ format: AVAudioFormat) throws {
        guard !format.isEqual(converter.inputFormat) else { return }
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

/// Serializes copying/enqueueing a tap buffer with retiring its input. Once
/// close() returns, a processing-queue barrier drains every accepted old buffer;
/// none can arrive behind the new converter and be discarded as a stale generation.
private final class TapDelivery: @unchecked Sendable {
    private let lock = NSLock()
    private var accepting = true
    func submit(_ body: () -> Void) {
        lock.lock(); defer { lock.unlock() }
        if accepting { body() }
    }
    func close() { lock.lock(); accepting = false; lock.unlock() }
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
    private struct InputConfiguration {
        let device: AudioInputDevice
        let format: AVAudioFormat
        let hardware: InputHardwareFormat
    }
    private var inputConfiguration: InputConfiguration? // control queue only
    private var engineGeneration: UUID?
    private var tapDelivery: TapDelivery?
    private var knownDevices: [AudioInputDevice] = []
    private var configurationObserver: NSObjectProtocol?
    private var deviceObserver: AudioDeviceObserver?
    private var selectedUID: String?
    private var keepReady = false
    private var tapInstalled = false
    public init() {
        let channel = AsyncStream<AudioCaptureEvent>.makeStream()
        events = channel.stream; output = channel.continuation
        deviceObserver = AudioDeviceObserver(queue: control) { [weak self] change in self?.refreshInput(reason: change.rawValue) }
    }
    deinit {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
    }
    public func configure(uid: String?, keepReady: Bool) {
        control.async {
            let changed = uid != self.selectedUID
            self.selectedUID = uid; self.keepReady = keepReady
            if changed { self.refreshInput(reason: "selected_input") }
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
                    try self.updateStartedFormat(engine)
                    let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
                    self.output.yield(.startup(id, milliseconds: elapsed))
                } catch {
                    if case .recording = self.mode {
                        // Startup may have delivered buffers before a subsequent
                        // hardware-format query failed. Finish that audio too.
                        self.finishAfterFailure(error)
                    } else {
                        self.mode = .stopped; self.destroyEngine()
                        self.processing.sync {
                            if self.timing == nil { self.output.yield(.firstBuffer(id, milliseconds: nil)) }
                            self.finishTiming(); self.processor = nil
                        }
                        self.report(error, id: id)
                    }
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
            self.stopInputDelivery()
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
        let devices = AudioDevices.inputs()
        updateDeviceList(devices)
        let device = try AudioDevices.resolve(uid: selectedUID, devices: devices)
        try AudioDevices.select(device, engine: engine)
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw DictationError.local("No microphone is available. Connect a microphone or choose System Default.", code: "microphone_unavailable")
        }
        let generation = UUID()
        engineGeneration = generation
        inputConfiguration = InputConfiguration(device: device, format: format, hardware: try AudioDevices.hardwareFormat(deviceID: device.deviceID))
        let delivery = TapDelivery(); tapDelivery = delivery
        // Plain hardware input: never enable voice processing.
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 100), format: format) { [weak self] buffer, _ in
            let capturedAt = ProcessInfo.processInfo.systemUptime
            guard let self else { return }
            delivery.submit {
                guard let copy = Self.copy(buffer) else {
                    self.report(DictationError.local("Could not copy a microphone buffer.", code: "audio_allocation_failed"), id: nil)
                    return
                }
                self.processing.async {
                    guard let timing = self.timing, capturedAt >= timing.down, copy.frameLength > 0 else { return }
                    if !timing.reported {
                        self.timing?.reported = true
                        self.output.yield(.firstBuffer(timing.id, milliseconds: (capturedAt - timing.down) * 1000))
                    }
                    do { try self.processor?.consume(copy) } catch { self.report(error, id: nil) }
                }
            }
        }
        tapInstalled = true
        configurationObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            self?.control.async { [weak self] in
                guard let self else { return }
                guard self.engineGeneration == generation else {
                    self.output.yield(.log("audio_configuration_notification", ["reason": "engine_configuration", "result": "retired_engine"]))
                    return
                }
                self.refreshInput(reason: "engine_configuration")
            }
        }
        engine.prepare()
        if start { try engine.start(); try updateStartedFormat(engine) }
    }
    private func updateStartedFormat(_ engine: AVAudioEngine) throws {
        if let configuration = inputConfiguration {
            // Starting Bluetooth input can itself negotiate a new hardware
            // format. Compare later notifications against that settled start,
            // not against the pre-start format and another restart loop.
            inputConfiguration = InputConfiguration(device: configuration.device, format: engine.inputNode.inputFormat(forBus: 0),
                hardware: try AudioDevices.hardwareFormat(deviceID: configuration.device.deviceID))
        }
    }
    private func stopInputDelivery() {
        engine?.stop()
        if tapInstalled { engine?.inputNode.removeTap(onBus: 0); tapInstalled = false }
        tapDelivery?.close(); tapDelivery = nil
        processing.sync {} // including copies that were in flight when stop began
    }
    private func destroyEngine() {
        engineGeneration = nil
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver); self.configurationObserver = nil }
        stopInputDelivery()
        engine?.reset()
        if let unit = engine?.inputNode.audioUnit {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
        }
        engine = nil; inputConfiguration = nil
    }
    private func updateDeviceList(_ devices: [AudioInputDevice]) {
        guard devices != knownDevices else { return }
        knownDevices = devices; output.yield(.deviceChanged)
    }
    private func refreshInput(reason: String) {
        let devices = AudioDevices.inputs()
        updateDeviceList(devices)
        guard let engine, let previous = inputConfiguration else { return }
        do {
            let desired = try AudioDevices.resolve(uid: selectedUID, devices: devices)
            // Default-device/list notifications are hints. An unrelated device
            // arriving does not justify tearing down a healthy selected input.
            let targetChanged = desired.id != previous.device.id || desired.deviceID != previous.device.deviceID
            let hardware = try AudioDevices.hardwareFormat(deviceID: desired.deviceID)
            if targetChanged {
                output.yield(.log("audio_device_changed", ["reason": reason, "result": "device",
                    "previous_device_id": String(previous.device.deviceID), "device_id": String(desired.deviceID),
                    "previous_hardware_format": previous.hardware.summary, "hardware_format": hardware.summary]))
                rebuild(); return
            }
            let currentID = try AudioDevices.currentInputID(engine: engine)
            let format = engine.inputNode.inputFormat(forBus: 0)
            guard currentID != previous.device.deviceID || hardware != previous.hardware || !format.isEqual(previous.format) else {
                output.yield(.log("audio_configuration_notification", ["reason": reason, "result": "unchanged_input"]))
                if !engine.isRunning {
                    // AVAudioEngine also stops for output-side changes. Resume
                    // the existing graph/tap/converter when input is unchanged.
                    try engine.start(); try updateStartedFormat(engine)
                    output.yield(.log("audio_engine_resumed", ["reason": reason]))
                }
                return
            }
            output.yield(.log("audio_device_changed", ["reason": reason, "result": "input_format_or_route",
                "previous_device_id": String(previous.device.deviceID), "device_id": String(desired.deviceID),
                "previous_hardware_format": previous.hardware.summary, "hardware_format": hardware.summary,
                "previous_sample_rate": String(previous.format.sampleRate), "sample_rate": String(format.sampleRate),
                "previous_channels": String(previous.format.channelCount), "channels": String(format.channelCount)]))
            rebuild()
        } catch {
            output.yield(.log("audio_configuration_probe_failed", ["reason": reason, "error_code": (error as? DictationError)?.code ?? "audio_device_query_failed"]))
            // A transient read failure is not evidence of a changed input.
            // If hardware has stopped, finish the captured audio explicitly.
            if !engine.isRunning { finishAfterFailure(error) }
        }
    }
    private func rebuild() {
        let previous = mode
        destroyEngine()
        do {
            try prepareEngine(start: false)
            if case .recording = previous, let format = engine?.inputNode.inputFormat(forBus: 0) {
                try processing.sync { try processor?.changeFormat(format) }
            }
            try engine?.start()
            if let engine { try updateStartedFormat(engine) }
        } catch {
            finishAfterFailure(error)
        }
    }
    private func finishAfterFailure(_ error: Error) {
        let previous = mode
        destroyEngine()
        // Preserve the resampler tail, the partial 100 ms chunk, and sent PCM.
        if case .recording(let id) = previous {
            processing.sync {
                do { try processor?.finish() } catch { report(error, id: nil) }
                processor = nil; finishTiming()
            }
            output.yield(.ended(id, up: ProcessInfo.processInfo.systemUptime))
        }
        mode = .stopped; report(error, id: nil)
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
