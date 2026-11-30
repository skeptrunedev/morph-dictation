import Foundation

public enum LivePreviewEvent: Sendable {
    case delta(String)
    case unavailable(DictationError)
    case closed(String)
    case log(String, [String: String])
}

/// One disposable session per dictation. These methods only enqueue commands;
/// neither capture nor the final-transcript client ever awaits preview I/O.
public final class LivePreviewSession: Sendable {
    public let events: AsyncStream<LivePreviewEvent>
    private let input: AsyncStream<PreviewCommand>.Continuation
    private let worker: Task<Void, Never>

    public init(key: String, language: String?) {
        let commands = AsyncStream<PreviewCommand>.makeStream()
        let output = AsyncStream<LivePreviewEvent>.makeStream()
        input = commands.continuation; events = output.stream
        let connection = PreviewConnection(output: output.continuation, input: commands.continuation)
        worker = Task { await connection.run(commands.stream, key: key, language: language) }
    }
    public func append(_ pcm: Data) { input.yield(.pcm(pcm)) }
    /// Start the one-second close deadline at key-up, before draining capture.
    public func endCapture(at time: TimeInterval) { input.yield(.endCapture(time)) }
    /// Call after the final partial chunk has been enqueued.
    public func finish(at time: TimeInterval) { input.yield(.finish(time)) }
    public func cancel() { input.yield(.cancel) }
    public func close() { input.yield(.close) }
    deinit { input.finish(); worker.cancel() }
}

private enum PreviewCommand: Sendable {
    case pcm(Data), endCapture(TimeInterval), finish(TimeInterval), cancel, close
}

private actor PreviewConnection {
    private enum Session { case awaitingCreated, awaitingUpdate, ready, closed }
    private enum Turn { case recording, draining, readyToCommit, committed, canceling }
    private enum Write { case configure(Data), append(Data), commit, clear }
    private var session = Session.awaitingCreated
    private var turn = Turn.recording
    private var socket: URLSessionSocket?
    private var configuration: Data?
    private var chunks: [Data] = []
    private var queuedBytes = 0
    private var sentBytes = 0
    private var receiver: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    private var startupDeadline: Task<Void, Never>?
    private var endDeadline: Task<Void, Never>?
    private var sendDeadline: Task<Void, Never>?
    private var pingLoop: Task<Void, Never>?
    private var pongDeadline: Task<Void, Never>?
    private let output: AsyncStream<LivePreviewEvent>.Continuation
    private let input: AsyncStream<PreviewCommand>.Continuation
    private static let languages = Set("ar bg cs da de en es et fi fr hi hr hu it ja ko nl pl pt ro ru sk sv tr uk vi zh".split(separator: " ").map(String.init))

    init(output: AsyncStream<LivePreviewEvent>.Continuation, input: AsyncStream<PreviewCommand>.Continuation) {
        self.output = output; self.input = input
    }
    func run(_ commands: AsyncStream<PreviewCommand>, key: String, language: String?) async {
        guard !Task.isCancelled else { close(reason: "closed"); return }
        guard !key.isEmpty, let url = URL(string: "wss://api.morphllm.com/v1/realtime?intent=transcription&model=morph-transcribe-live") else {
            fail(.local("Live preview has no API key or endpoint.", code: "preview_configuration_failed")); return
        }
        do {
            var transcription: [String: Any] = ["model": "morph-transcribe-live", "chunk_ms": 320]
            if let language, Self.languages.contains(language) { transcription["language"] = language }
            configuration = try JSONSerialization.data(withJSONObject: ["type": "session.update", "session": ["type": "transcription", "audio": ["input": [
                "format": ["type": "audio/pcm", "rate": 16000], "turn_detection": NSNull(), "transcription": transcription
            ]]]])
        } catch { fail(.local(error.localizedDescription, code: "preview_configuration_failed")); return }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        let socket = URLSessionSocket(request: request); self.socket = socket
        socket.resume()
        output.yield(.log("preview_opened", [:]))
        receiver = Task {
            do {
                while !Task.isCancelled { receive(try await socket.receive()) }
            } catch { transportFailed(error) }
        }
        startupDeadline = Task {
            do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
            fail(.local("Live preview session configuration timed out.", code: "preview_configuration_timeout"))
        }
        for await command in commands {
            guard !Task.isCancelled, session != .closed else { break }
            switch command {
            case .pcm(let pcm):
                guard turn == .recording || turn == .draining else { continue }
                guard !pcm.isEmpty else { continue }
                // A stalled preview must not accumulate a whole dictation or
                // backpressure the real client. Ten seconds is also its setup deadline.
                guard queuedBytes + pcm.count <= PCMChunker.chunkBytes * 100 else {
                    fail(.local("Live preview could not keep up with audio.", code: "preview_backpressure")); continue
                }
                chunks.append(pcm); queuedBytes += pcm.count; pump()
            case .endCapture(let time):
                if turn == .recording { turn = .draining }
                startEndDeadline(at: time)
            case .finish(let time):
                guard turn == .recording || turn == .draining else { continue }
                turn = .readyToCommit; startEndDeadline(at: time); pump()
            case .cancel:
                turn = .canceling; chunks.removeAll(); queuedBytes = 0
                startEndDeadline(at: ProcessInfo.processInfo.systemUptime)
                pump() // Best-effort clear, then close; never wait for a reply.
            case .close: close(reason: "closed")
            }
        }
        close(reason: "closed")
    }
    private func startEndDeadline(at time: TimeInterval) {
        guard endDeadline == nil else { return }
        let remaining = max(0, time + 1 - ProcessInfo.processInfo.systemUptime)
        endDeadline = Task {
            do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) } catch { return }
            close(reason: turn == .canceling ? "canceled" : "end_timeout")
        }
    }
    private func pump() {
        guard writer == nil, session != .closed, let socket else { return }
        writer = Task {
            defer { writer = nil }
            do {
                while session != .closed, let action = nextWrite() {
                    let data: Data
                    switch action {
                    case .configure(let value): data = value
                    case .append(let pcm): data = try JSONSerialization.data(withJSONObject: ["type": "input_audio_buffer.append", "audio": pcm.base64EncodedString()])
                    case .commit: data = try JSONSerialization.data(withJSONObject: ["type": "input_audio_buffer.commit"])
                    case .clear: data = try JSONSerialization.data(withJSONObject: ["type": "input_audio_buffer.clear"])
                    }
                    sendDeadline = Task {
                        do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
                        fail(.local("Live preview send timed out.", code: "preview_send_timeout"))
                    }
                    try await socket.send(.string(String(decoding: data, as: UTF8.self)))
                    sendDeadline?.cancel(); sendDeadline = nil
                    guard session != .closed else { return }
                    if case .clear = action { close(reason: "canceled"); return }
                }
            } catch { transportFailed(error) }
        }
    }
    private func nextWrite() -> Write? {
        if turn == .canceling { return .clear }
        if session == .awaitingUpdate, let data = configuration { configuration = nil; return .configure(data) }
        guard session == .ready else { return nil }
        if !chunks.isEmpty {
            let chunk = chunks.removeFirst(); queuedBytes -= chunk.count; sentBytes += chunk.count
            return .append(chunk)
        }
        if turn == .readyToCommit {
            if sentBytes == 0 { turn = .canceling; return .clear }
            turn = .committed
            output.yield(.log("preview_commit", [:]))
            return .commit
        }
        return nil
    }
    private func receive(_ message: URLSessionWebSocketTask.Message) {
        guard session != .closed, turn != .canceling else { return }
        let data: Data
        switch message { case .string(let text): data = Data(text.utf8); case .data(let bytes): data = bytes; @unknown default: return }
        guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let type = value["type"] as? String else {
            fail(.local("Live preview returned an unreadable event.", code: "preview_invalid_event")); return
        }
        output.yield(.log("preview_" + type, (value["item_id"] as? String).map { ["item_id": $0] } ?? [:]))
        switch type {
        case "session.created":
            guard session == .awaitingCreated else { return }
            session = .awaitingUpdate; pump()
        case "session.updated":
            guard session == .awaitingUpdate else { return }
            session = .ready; startupDeadline?.cancel(); startupDeadline = nil
            startPings(); pump()
        case "conversation.item.input_audio_transcription.delta":
            if let delta = value["delta"] as? String, !delta.isEmpty { output.yield(.delta(delta)) }
        case "conversation.item.input_audio_transcription.completed":
            // Preview completion never supplies the inserted transcript.
            if turn == .committed {
                if let usage = value["usage"], let bytes = try? JSONSerialization.data(withJSONObject: usage, options: [.sortedKeys, .fragmentsAllowed]) {
                    output.yield(.log("preview_usage", ["usage": String(decoding: bytes, as: UTF8.self)]))
                }
                close(reason: "completed")
            }
        case "conversation.item.input_audio_transcription.failed", "error":
            fail(DictationError.decode(value["error"] as? [String: Any] ?? value))
        default: break
        }
    }
    private func startPings() {
        pingLoop = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 20_000_000_000) } catch { return }
                guard session != .closed, let socket else { return }
                pongDeadline = Task {
                    do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
                    fail(.local("Live preview keepalive timed out.", code: "preview_keepalive_timeout"))
                }
                socket.ping { error in Task { await self.pong(error) } }
            }
        }
    }
    private func pong(_ error: Error?) {
        pongDeadline?.cancel(); pongDeadline = nil
        if let error { transportFailed(error) }
    }
    private func transportFailed(_ error: Error) {
        guard session != .closed else { return }
        // Never call refusalError(): its diagnostic upgrade would open another
        // live connection. A capacity refusal is final for this dictation.
        if let status = socket?.responseStatus, status != 101 {
            fail(.local("Live preview connection refused (HTTP \(status)).", code: "preview_http_\(status)"))
        } else { fail(.local(error.localizedDescription, code: "preview_transport_error")) }
    }
    private func fail(_ error: DictationError) {
        guard session != .closed else { return }
        output.yield(.unavailable(error)); close(reason: "failed")
    }
    private func close(reason: String) {
        guard session != .closed else { return }
        session = .closed
        receiver?.cancel(); writer?.cancel(); startupDeadline?.cancel(); endDeadline?.cancel()
        sendDeadline?.cancel(); pingLoop?.cancel(); pongDeadline?.cancel()
        socket?.close(); socket = nil; configuration = nil; chunks.removeAll(); queuedBytes = 0
        output.yield(.closed(reason)); output.finish(); input.finish()
    }
}
