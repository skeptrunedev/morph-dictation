import Foundation
import Testing
@testable import DictationCore

private final class FakeSocket: SocketTransport, @unchecked Sendable {
    private let lock = NSLock()
    let stream: AsyncThrowingStream<URLSessionWebSocketTask.Message, Error>
    let input: AsyncThrowingStream<URLSessionWebSocketTask.Message, Error>.Continuation
    private var sentFrames: [[String: Any]] = []
    var responseStatus: Int? = nil
    init() {
        var continuation: AsyncThrowingStream<URLSessionWebSocketTask.Message, Error>.Continuation!
        stream = AsyncThrowingStream { continuation = $0 }; input = continuation
    }
    var frames: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return sentFrames }
    func resume() {}
    func receive() async throws -> URLSessionWebSocketTask.Message {
        var iterator = stream.makeAsyncIterator()
        guard let message = try await iterator.next() else { throw URLError(.networkConnectionLost) }
        return message
    }
    func send(_ message: URLSessionWebSocketTask.Message) async throws {
        guard case .string(let text) = message, let data = text.data(using: .utf8), let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        record(json)
    }
    private func record(_ value: [String: Any]) { lock.lock(); defer { lock.unlock() }; sentFrames.append(value) }
    func ping(_ completion: @escaping @Sendable (Error?) -> Void) { completion(nil) }
    func close() { input.finish() }
    func refusalError() async -> DictationError? { nil }
    func emit(_ event: [String: Any]) {
        let data = try! JSONSerialization.data(withJSONObject: event)
        input.yield(.string(String(data: data, encoding: .utf8)!))
    }
    func count(_ type: String) -> Int { frames.filter { $0["type"] as? String == type }.count }
    func ready() { emit(["type": "session.created"]); emit(["type": "session.updated"]) }
}
private final class SocketFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [FakeSocket] = []
    func make(_ request: URLRequest) -> any SocketTransport {
        lock.lock(); defer { lock.unlock() }
        let socket = FakeSocket(); storage.append(socket); return socket
    }
    var sockets: [FakeSocket] { lock.lock(); defer { lock.unlock() }; return storage }
}
private func eventually(_ condition: @escaping () -> Bool) async -> Bool {
    for _ in 0..<300 {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return false
}
private actor EventRecorder {
    var results: [UUID] = []
    var failures: [UUID] = []
    func take(_ event: ClientEvent) {
        if case .result(let result) = event { results.append(result.id) }
        if case .failed(let id, _) = event { failures.append(id) }
    }
}

@Test func clientGatesAudioFlushesPartialAndNeverCommitsEmpty() async throws {
    let socket = FakeSocket()
    let client = RealtimeClient(monitorNetwork: false, socketFactory: { _ in socket })
    try await client.start(key: "fixture", settings: .init())
    let id = UUID(); await client.begin(id: id, at: 0)
    await client.append(id: id, pcm: Data(repeating: 3, count: 4000))
    #expect(socket.count("input_audio_buffer.append") == 0)
    socket.emit(["type": "session.created"])
    #expect(await eventually { socket.count("session.update") == 1 })
    #expect(socket.count("input_audio_buffer.append") == 0)
    socket.emit(["type": "session.updated"])
    #expect(await eventually { socket.count("input_audio_buffer.append") == 1 })
    await client.finish(id: id, at: 1)
    #expect(socket.count("input_audio_buffer.append") == 2)
    let chunks = socket.frames.filter { $0["type"] as? String == "input_audio_buffer.append" }.map { Data(base64Encoded: $0["audio"] as! String)!.count }
    #expect(chunks == [3200, 800])
    #expect(socket.count("input_audio_buffer.commit") == 1)
    let empty = UUID(); await client.begin(id: empty, at: 2); await client.finish(id: empty, at: 3)
    #expect(socket.count("input_audio_buffer.commit") == 1)
    #expect(socket.count("input_audio_buffer.clear") == 1)
    await client.stop()
}
@Test func clientReplaysDisconnectedPCMOnlyOnce() async throws {
    let factory = SocketFactory()
    let client = RealtimeClient(monitorNetwork: false, jitter: { 1 }, socketFactory: { factory.make($0) })
    let recorder = EventRecorder()
    let collect = Task { for await event in client.events { await recorder.take(event) } }
    try await client.start(key: "fixture", settings: .init())
    let first = factory.sockets[0]; first.ready()
    #expect(await eventually { first.count("session.update") == 1 })
    let id = UUID(); await client.begin(id: id, at: 0)
    await client.append(id: id, pcm: Data(repeating: 17, count: 6400)); await client.finish(id: id, at: 1)
    #expect(await eventually { first.count("input_audio_buffer.commit") == 1 })
    await client.reconnectNow()
    #expect(await eventually { factory.sockets.count == 2 })
    let second = factory.sockets[1]; second.ready()
    #expect(await eventually { second.count("input_audio_buffer.commit") == 1 })
    let replay = second.frames.filter { $0["type"] as? String == "input_audio_buffer.append" }.reduce(Data()) { $0 + Data(base64Encoded: $1["audio"] as! String)! }
    #expect(replay == Data(repeating: 17, count: 6400))
    await client.reconnectNow()
    try? await Task.sleep(nanoseconds: 30_000_000)
    #expect(await recorder.failures == [id])
    await client.stop(); collect.cancel()
}
@Test func clientOrdersOutOfOrderCompletions() async throws {
    let socket = FakeSocket(); let client = RealtimeClient(monitorNetwork: false, socketFactory: { _ in socket })
    let recorder = EventRecorder(); let collect = Task { for await event in client.events { await recorder.take(event) } }
    try await client.start(key: "fixture", settings: .init()); socket.ready()
    #expect(await eventually { socket.count("session.update") == 1 })
    let first = UUID(), second = UUID()
    for id in [first, second] {
        await client.begin(id: id, at: 0); await client.append(id: id, pcm: Data(repeating: 0, count: 3200)); await client.finish(id: id, at: 1)
    }
    #expect(await eventually { socket.count("input_audio_buffer.commit") == 2 })
    socket.emit(["type": "input_audio_buffer.committed", "item_id": "one"])
    socket.emit(["type": "input_audio_buffer.committed", "item_id": "two"])
    socket.emit(["type": "conversation.item.input_audio_transcription.completed", "item_id": "two", "transcript": "Second"])
    try? await Task.sleep(nanoseconds: 20_000_000)
    #expect(await recorder.results.isEmpty)
    socket.emit(["type": "conversation.item.input_audio_transcription.completed", "item_id": "one", "transcript": "First"])
    try? await Task.sleep(nanoseconds: 20_000_000)
    #expect(await recorder.results == [first, second])
    await client.stop(); collect.cancel()
}
@Test func cancelClearsAndSettingsUpdateDoesNotStallActiveAudio() async throws {
    let socket = FakeSocket(); let client = RealtimeClient(monitorNetwork: false, socketFactory: { _ in socket })
    try await client.start(key: "fixture", settings: .init()); socket.ready()
    #expect(await eventually { socket.count("session.update") == 1 })
    let id = UUID(); await client.begin(id: id, at: 0)
    await client.append(id: id, pcm: Data(repeating: 0, count: 3200))
    try await client.updateSettings(.init(language: "es"))
    #expect(socket.count("session.update") == 2)
    socket.emit(["type": "session.updated"])
    await client.append(id: id, pcm: Data(repeating: 0, count: 3200))
    #expect(await eventually { socket.count("input_audio_buffer.append") == 2 })
    await client.cancel(id: id)
    #expect(await eventually { socket.count("input_audio_buffer.clear") == 1 })
    #expect(socket.count("input_audio_buffer.commit") == 0)
    await client.stop()
}

@Test func failedDictationRetriesWhileAnotherRecordingOwnsBuffer() async throws {
    let socket = FakeSocket(); let client = RealtimeClient(monitorNetwork: false, socketFactory: { _ in socket })
    try await client.start(key: "fixture", settings: .init()); socket.ready()
    #expect(await eventually { socket.count("session.update") == 1 })
    let first = UUID(), second = UUID()
    await client.begin(id: first, at: 0); await client.append(id: first, pcm: Data(repeating: 1, count: 3200)); await client.finish(id: first, at: 1)
    socket.emit(["type": "input_audio_buffer.committed", "item_id": "first"])
    await client.begin(id: second, at: 2); await client.append(id: second, pcm: Data(repeating: 2, count: 3200))
    socket.emit(["type": "conversation.item.input_audio_transcription.failed", "item_id": "first", "error": ["type": "server_error", "code": "fixture", "message": "Try once"]])
    try? await Task.sleep(nanoseconds: 1_100_000_000)
    await client.append(id: second, pcm: Data(repeating: 2, count: 3200))
    await client.finish(id: second, at: 3)
    #expect(await eventually { socket.count("input_audio_buffer.commit") == 3 })
    let markers = socket.frames.filter { $0["type"] as? String == "input_audio_buffer.append" }.map { Data(base64Encoded: $0["audio"] as! String)!.first! }
    #expect(markers == [1, 2, 2, 1]) // A retry must never be appended into the second recording.
    await client.stop()
}
@Test func recordingWhileOfflineFlushesAfterConfiguration() async throws {
    let socket = FakeSocket(); let client = RealtimeClient(monitorNetwork: false, socketFactory: { _ in socket })
    let id = UUID(); await client.begin(id: id, at: 0)
    await client.append(id: id, pcm: Data(repeating: 4, count: 3400)); await client.finish(id: id, at: 1)
    try await client.start(key: "fixture", settings: .init())
    #expect(await eventually { socket.count("session.update") == 0 })
    socket.ready()
    #expect(await eventually { socket.count("input_audio_buffer.commit") == 1 })
    #expect(socket.count("input_audio_buffer.append") == 2)
    await client.stop()
}
@Test func allLifecyclePairsAreExplicit() {
    let states: [DictationState] = [.idle, .recording(.hold), .recording(.handsFree), .transcribing, .inserting, .error("fixture")]
    let events: [DictationState.Event] = [.begin(.hold), .begin(.handsFree), .cancel, .release(duration: 1, hasAudio: true), .stop(hasAudio: true), .completed(isOldest: true), .completed(isOldest: false), .inserted, .noSpeech, .fail("error"), .dismissError]
    let allowed: [Set<Int>] = [[0,1,9], [2,3,4,9], [2,4,9], [5,8,9], [7,9], [9,10]]
    for (stateIndex, initial) in states.enumerated() {
        for (eventIndex, event) in events.enumerated() {
            var state = initial
            let changed = state.transition(event)
            #expect(changed == allowed[stateIndex].contains(eventIndex))
            if !changed { #expect(state == initial) }
        }
    }
}
