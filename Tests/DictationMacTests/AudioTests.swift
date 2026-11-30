import Foundation
import AVFoundation
import Testing
@testable import DictationMac
import DictationCore

@Test func resampleStereo48kTo16k() throws {
    let input = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false))
    let converter = try PCMConverter(input: input)
    var pcm = Data()
    for _ in 0..<10 {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 4800))
        buffer.frameLength = 4800
        for channel in 0..<2 { for i in 0..<4800 { buffer.floatChannelData![channel][i] = Float(sin(Double(i) * 2 * .pi * 440 / 48000) * 0.5) } }
        pcm.append(try converter.convert(buffer))
    }
    pcm.append(try converter.finish())
    #expect(abs(pcm.count - 32000) <= 64)
    #expect(PCMConverter.rms(pcm, previous: 0) > 0.05)
    var chunker = PCMChunker()
    #expect(chunker.append(pcm).allSatisfy { $0.count == 3200 })
}
@Test func silenceAndLittleEndian() throws {
    let input = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 1600))
    buffer.frameLength = 1600
    for i in 0..<1600 { buffer.floatChannelData![0][i] = 0.25 }
    let converter = try PCMConverter(input: input)
    var pcm = try converter.convert(buffer); pcm.append(try converter.finish())
    #expect(pcm.count == 3200)
    let value = pcm.withUnsafeBytes { Int16(littleEndian: $0.loadUnaligned(as: Int16.self)) }
    #expect(abs(Int(value) - 8192) <= 1)
}

@Test func fileDrivenCapturePreservesTailAndDeviceChange() throws {
    let firstFormat = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false))
    let nextFormat = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44100, channels: 1, interleaved: false))
    var chunks: [Data] = []
    let capture = try CaptureProcessor(format: firstFormat) { bytes, _ in chunks.append(bytes) }
    for format in [firstFormat, nextFormat] {
        if format == nextFormat { try capture.changeFormat(nextFormat) }
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate * 0.155)))
        buffer.frameLength = buffer.frameCapacity
        for channel in 0..<Int(format.channelCount) { for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData![channel][i] = 0.1 } }
        try capture.consume(buffer)
    }
    try capture.finish()
    #expect(chunks.count == 4)
    #expect(chunks.dropLast().allSatisfy { $0.count == 3200 })
    #expect(abs(chunks.reduce(0) { $0 + $1.count } - 9920) <= 64)
}
