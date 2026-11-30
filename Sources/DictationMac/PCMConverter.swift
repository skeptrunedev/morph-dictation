import Foundation
import AVFoundation
import DictationCore

/// Stateful AVAudioConverter: preserves resampler history across input buffers.
public final class PCMConverter {
    private let converter: AVAudioConverter
    public let inputFormat: AVAudioFormat
    public let outputFormat: AVAudioFormat
    public init(input: AVAudioFormat) throws {
        guard input.sampleRate > 0, input.channelCount > 0,
              let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: input, to: output) else {
            throw DictationError.local("The microphone audio format is unavailable.", code: "audio_format_unavailable")
        }
        inputFormat = input; outputFormat = output; self.converter = converter
    }
    public func convert(_ buffer: AVAudioPCMBuffer) throws -> Data { try process(buffer, ending: false) }
    public func finish() throws -> Data { try process(nil, ending: true) }
    private func process(_ input: AVAudioPCMBuffer?, ending: Bool) throws -> Data {
        let capacity = AVAudioFrameCount(max(4096, ceil(Double(input?.frameLength ?? 0) * 16000 / inputFormat.sampleRate) + 256))
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            throw DictationError.local("Could not allocate audio conversion buffer.", code: "audio_allocation_failed")
        }
        var supplied = false
        var result = Data()
        while true {
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, status in
                if let input, !supplied { supplied = true; status.pointee = .haveData; return input }
                status.pointee = ending ? .endOfStream : .noDataNow
                return nil
            }
            if let error { throw error }
            if output.frameLength > 0, let bytes = output.int16ChannelData {
                result.append(Data(bytes: bytes[0], count: Int(output.frameLength) * 2))
            }
            if status == .error { throw DictationError.local("Audio conversion failed.", code: "audio_conversion_failed") }
            if status == .inputRanDry || status == .endOfStream || output.frameLength == 0 { break }
        }
        return result
    }
    public static func readWAV(_ url: URL) throws -> Data {
        let file = try AVAudioFile(forReading: url)
        let converter = try PCMConverter(input: file.processingFormat)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else {
            throw DictationError.local("Could not read WAV audio.", code: "wav_read_failed")
        }
        var pcm = Data()
        while file.framePosition < file.length {
            try file.read(into: buffer)
            pcm.append(try converter.convert(buffer))
        }
        pcm.append(try converter.finish())
        return pcm
    }
    public static func rms(_ pcm: Data, previous: Double) -> Double {
        guard pcm.count >= 2 else { return previous * 0.8 }
        let sum = pcm.withUnsafeBytes { raw -> Double in
            var sum = 0.0
            for offset in stride(from: 0, to: raw.count - 1, by: 2) {
                let sample = Double(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: Int16.self))) / 32768
                sum += sample * sample
            }
            return sum
        }
        return previous * 0.65 + sqrt(sum / Double(pcm.count / 2)) * 0.35
    }
}
