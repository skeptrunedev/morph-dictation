import Foundation
import DictationCore
import DictationMac

@main struct Smoke {
    static func main() async {
        do { try await run() } catch {
            fputs("Smoke test failed: \(error.localizedDescription)\n", stderr); exit(1)
        }
    }
    static func run() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.contains("--store-key-stdin") {
            let input = FileHandle.standardInput.readDataToEndOfFile()
            guard let key = String(data: input, encoding: .utf8) else { throw DictationError.local("Invalid key input.", code: "invalid_key_input") }
            try KeychainStore.save(key)
            print("API key stored in Keychain."); return
        }
        guard let path = arguments.first, !path.hasPrefix("--") else {
            throw DictationError.local("Usage: dictation-smoke <speech.wav> [--key-stdin]", code: "usage")
        }
        let key: String
        if arguments.contains("--key-stdin") {
            key = String(data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        } else { key = try KeychainStore.load() ?? "" }
        guard !key.isEmpty else { throw DictationError.local("No Morph key in Keychain. Use --key-stdin with a secure input pipe.", code: "missing_api_key") }
        let pcm = try PCMConverter.readWAV(URL(fileURLWithPath: path))
        guard !pcm.isEmpty else { throw DictationError.local("WAV contains no audio.", code: "empty_wav") }
        let client = RealtimeClient(monitorNetwork: false)
        let id = UUID()
        var readyContinuation: AsyncStream<Void>.Continuation!
        let ready = AsyncStream<Void> { readyContinuation = $0 }
        let readySignal = readyContinuation!
        let resultTask = Task { () throws -> TranscriptResult in
            for await event in client.events {
                switch event {
                case .result(let result): return result
                case .failed(_, let error): readySignal.finish(); throw error
                case .error(let error): readySignal.finish(); throw error
                case .connection(let state):
                    print("Connection: \(state)"); fflush(stdout)
                    if state == .ready { readySignal.yield(()); readySignal.finish() }
                case .log(let type, let fields) where type == "transport_error" || type == "disconnected": print("\(type): \(fields)"); fflush(stdout)
                case .log(let type, let fields) where type == "usage": print("Usage: \(fields["usage"] ?? "{}")")
                default: break
                }
            }
            throw DictationError.local("Connection ended before a transcript arrived.", code: "missing_transcript")
        }
        let timeout = Task {
            try? await Task.sleep(nanoseconds: 90_000_000_000)
            if !Task.isCancelled { fputs("Smoke test timed out after 90 seconds.\n", stderr); exit(2) }
        }
        try await client.start(key: key, settings: .init(language: "en", keyterms: ["Morph"]))
        var readiness = ready.makeAsyncIterator()
        guard await readiness.next() != nil else { _ = try await resultTask.value; return }
        await client.begin(id: id, at: ProcessInfo.processInfo.systemUptime)
        var chunker = PCMChunker()
        let chunks = chunker.append(pcm)
        for chunk in chunks {
            try await Task.sleep(nanoseconds: 100_000_000)
            await client.append(id: id, pcm: chunk)
        }
        let tail = chunker.finish()
        if !tail.isEmpty {
            try await Task.sleep(nanoseconds: UInt64(Double(tail.count) / 32000 * 1_000_000_000))
            await client.append(id: id, pcm: tail)
        }
        await client.finish(id: id, at: ProcessInfo.processInfo.systemUptime)
        let result = try await resultTask.value
        timeout.cancel(); await client.stop()
        print("Transcript: \(result.text)")
        for (name, value) in result.timing.measurements.sorted(by: { $0.key < $1.key }) { print(String(format: "%@: %.1f", name, value)) }
        guard !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw DictationError.local("The generated speech returned an empty transcript.", code: "empty_transcript") }
    }
}
