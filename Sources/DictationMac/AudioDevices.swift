import Foundation
import CoreAudio
import AudioToolbox
import AVFoundation
import DictationCore

public struct AudioInputDevice: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let deviceID: AudioDeviceID
}
struct InputHardwareFormat: Equatable {
    struct Stream: Equatable {
        let rate: Double
        let fields: [UInt32]
        init(_ format: AudioStreamBasicDescription) {
            rate = format.mSampleRate
            fields = [format.mFormatID, format.mFormatFlags, format.mBytesPerPacket, format.mFramesPerPacket,
                      format.mBytesPerFrame, format.mChannelsPerFrame, format.mBitsPerChannel]
        }
    }
    let streams: [Stream]
    var summary: String { streams.map { "\($0.rate):" + $0.fields.map(String.init).joined(separator: ",") }.joined(separator: ";") }
}
public enum AudioDevices {
    public static func inputs() -> [AudioInputDevice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0,
                  let uid = string(id, selector: kAudioDevicePropertyDeviceUID), let name = string(id, selector: kAudioObjectPropertyName) else { return nil }
            return AudioInputDevice(id: uid, name: name, deviceID: id)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    private static func string(_ id: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
    public static func resolve(uid: String?, devices: [AudioInputDevice]) throws -> AudioInputDevice {
        if let uid, let device = devices.first(where: { $0.id == uid }) { return device }
        // A missing selected device follows the default, not an arbitrary input.
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        guard status == noErr, let device = devices.first(where: { $0.deviceID == id }) else {
            throw DictationError.local("No microphone is available. Connect a microphone or choose System Default.", code: "microphone_unavailable")
        }
        return device
    }
    public static func currentInputID(engine: AVAudioEngine) throws -> AudioDeviceID {
        guard let unit = engine.inputNode.audioUnit else { throw DictationError.local("The microphone audio unit is unavailable.", code: "audio_device_unavailable") }
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, &size)
        guard status == noErr, id != kAudioObjectUnknown else {
            throw DictationError.local("Could not read the active microphone (\(status)).", code: "audio_device_query_failed")
        }
        return id
    }
    static func hardwareFormat(deviceID: AudioDeviceID) throws -> InputHardwareFormat {
        // Read the actual input streams, not only AVAudioEngine's cached node
        // formats: the engine can leave its old graph formats attached when
        // stopping itself in response to a hardware-format change.
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size)
        guard status == noErr, size > 0 else { throw formatFailure(status) }
        var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
        status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &streams)
        guard status == noErr else { throw formatFailure(status) }
        let formats = try streams.prefix(Int(size) / MemoryLayout<AudioStreamID>.size).sorted().map { stream -> InputHardwareFormat.Stream in
            var property = AudioObjectPropertyAddress(mSelector: kAudioStreamPropertyVirtualFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var format = AudioStreamBasicDescription()
            var bytes = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            let result = AudioObjectGetPropertyData(stream, &property, 0, nil, &bytes, &format)
            guard result == noErr, format.mSampleRate > 0, format.mChannelsPerFrame > 0 else { throw formatFailure(result) }
            return InputHardwareFormat.Stream(format)
        }
        guard !formats.isEmpty else { throw formatFailure(noErr) }
        return InputHardwareFormat(streams: formats)
    }
    private static func formatFailure(_ status: OSStatus) -> DictationError {
        .local("Could not read the microphone's hardware input format (\(status)).", code: "audio_device_query_failed")
    }
    public static func select(_ device: AudioInputDevice, engine: AVAudioEngine) throws {
        guard let unit = engine.inputNode.audioUnit else { throw DictationError.local("The microphone audio unit is unavailable.", code: "audio_device_unavailable") }
        var id = device.deviceID
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else { throw DictationError.local("Could not select microphone (\(status)). Choose System Default in Settings.", code: "audio_device_selection_failed") }
    }
}

public enum AudioDeviceChange: String { case defaultInput = "default_input", deviceList = "device_list" }

/// Device notifications never open a microphone. The capture object chooses when to rebuild.
public final class AudioDeviceObserver {
    private let queue: DispatchQueue
    private let handler: AudioObjectPropertyListenerBlock
    private var addresses = [
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain),
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    ]
    public init(queue: DispatchQueue, changed: @escaping (AudioDeviceChange) -> Void) {
        self.queue = queue
        handler = { count, addresses in
            for index in 0..<Int(count) {
                switch addresses[index].mSelector {
                case kAudioHardwarePropertyDefaultInputDevice: changed(.defaultInput)
                case kAudioHardwarePropertyDevices: changed(.deviceList)
                default: break
                }
            }
        }
        for index in addresses.indices { AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addresses[index], queue, handler) }
    }
    deinit {
        for index in addresses.indices { AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addresses[index], queue, handler) }
    }
}
