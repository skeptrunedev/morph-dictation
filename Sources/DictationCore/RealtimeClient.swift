import Foundation
import Network

public enum ConnectionState: Equatable, Sendable {
    case disconnected, connecting, configuring, ready, blocked(DictationError)
}
public enum ReconnectReason: String, Sendable {
    case manual = "Reconnect requested from menu."
    case wake = "Mac woke from sleep."
}
public struct TranscriptResult: Sendable {
    public let id: UUID
    public let itemID: String
    public let text: String
    public let usage: String
    public var timing: DictationTiming
}
public enum ClientEvent: Sendable {
    case connection(ConnectionState)
    case settingsApplied(TranscriptionSettings)
    case delta(UUID, String)
    case result(TranscriptResult)
    case failed(UUID, DictationError)
    case error(DictationError)
    case log(String, [String: String])
}

/// One actor owns socket generation, PCM replay, buffer ownership, and commit pairing.
/// Only pump() writes application events; its guard prevents interleaved sends across awaits.
public actor RealtimeClient {
    public nonisolated let events: AsyncStream<ClientEvent>
    private let output: AsyncStream<ClientEvent>.Continuation
    private struct Job {
        let id: UUID
        var pcm = Data()
        var offset = 0
        var ended: TimeInterval?
        var committed = false
        var retries = 0
        var retryAfter: TimeInterval = 0
        var settings: TranscriptionSettings
        var timing: DictationTiming
    }
    private enum WireAction {
        case configure(TranscriptionSettings), append(UUID, Int), commit(UUID), clear(UUID)
    }
    private var jobs: [UUID: Job] = [:]
    private var order: [UUID] = []
    private var canceled: Set<UUID> = []
    private var results = OrderedResults<Result<TranscriptResult, DictationError>>()
    private var ledger = CommitLedger()
    private var wireActions: [String: WireAction] = [:]
    private var socket: (any SocketTransport)?
    private let socketFactory: @Sendable (URLRequest) -> any SocketTransport
    private var generation = UUID()
    private var key = ""
    private var desired = TranscriptionSettings()
    private var applied: TranscriptionSettings?
    private var configuring: TranscriptionSettings?
    private var owner: UUID?
    private var state: ConnectionState = .disconnected
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var deadlineTask: Task<Void, Never>?
    private var pumping = false
    private var pumpRequested = false
    private var running = false
    private var reconnectAttempt = 0
    private var monitor: NWPathMonitor?
    private struct PathSnapshot: Sendable {
        let status: NWPath.Status
        let interfaceIndex: Int?
        init(_ path: NWPath) {
            status = path.status
            // availableInterfaces is preference ordered. Restrict it to the
            // type actually used by this path; unrelated VPN/interface entries
            // and expense/constraint flag updates do not identify a route change.
            interfaceIndex = path.availableInterfaces.first(where: { path.usesInterfaceType($0.type) })?.index
        }
    }
    private var lastPath: PathSnapshot?
    private var pathTask: Task<Void, Never>?
    private var pathUpdates: AsyncStream<PathSnapshot>.Continuation?
    private var monitorID = UUID()
    private let enableMonitoring: Bool
    private let reconnectJitter: @Sendable () -> Double
    private static let endpoint = "wss://api.morphllm.com/v1/realtime?intent=transcription&model=morph-transcribe"
    public init(monitorNetwork: Bool = true, jitter: @escaping @Sendable () -> Double = { Double.random(in: 0.8...1.2) }, socketFactory: @escaping @Sendable (URLRequest) -> any SocketTransport = { URLSessionSocket(request: $0) }) {
        let channel = AsyncStream<ClientEvent>.makeStream()
        events = channel.stream
        output = channel.continuation
        enableMonitoring = monitorNetwork; reconnectJitter = jitter; self.socketFactory = socketFactory
    }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private func emit(_ event: ClientEvent) { output.yield(event) }
    private func setState(_ state: ConnectionState) { self.state = state; emit(.connection(state)) }
    private func log(_ type: String, _ fields: [String: String] = [:]) { emit(.log(type, fields)) }

    public func start(key: String, settings: TranscriptionSettings) async throws {
        desired = try settings.validated()
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DictationError.local("Add your Morph API key in Settings.", code: "missing_api_key")
        }
        self.key = key; running = true
        if enableMonitoring && monitor == nil {
            let monitor = NWPathMonitor()
            let updates = AsyncStream<PathSnapshot>.makeStream()
            let id = UUID(); monitorID = id; lastPath = nil
            pathUpdates = updates.continuation
            monitor.pathUpdateHandler = { path in updates.continuation.yield(PathSnapshot(path)) }
            // Consume callbacks in order, rather than racing a new Task for
            // every notification and potentially overwriting a newer baseline.
            pathTask = Task { [weak self] in
                for await path in updates.stream {
                    guard !Task.isCancelled else { return }
                    await self?.networkChanged(path, monitorID: id)
                }
            }
            monitor.start(queue: DispatchQueue(label: "com.morph.dictation.network"))
            self.monitor = monitor
        }
        if socket != nil || !jobs.isEmpty {
            await disconnected(message: "Credentials changed. Reconfiguring the connection.", immediate: true)
        } else { await connect() }
    }
    public func stop() {
        running = false; key = ""
        tearDown(); monitor?.cancel(); monitor = nil
        pathUpdates?.finish(); pathUpdates = nil; pathTask?.cancel(); pathTask = nil
        monitorID = UUID(); lastPath = nil
        setState(.disconnected)
    }
    public func updateSettings(_ settings: TranscriptionSettings) async throws {
        desired = try settings.validated()
        await pump()
    }
    public func reconnectNow(reason: ReconnectReason = .manual) async {
        await requestReconnect(reason: reason.rawValue)
    }
    private func requestReconnect(reason: String) async {
        guard running else { return }
        if case .blocked = state { return }
        await disconnected(message: reason, immediate: true)
    }
    private func networkChanged(_ path: PathSnapshot, monitorID id: UUID) async {
        guard id == monitorID, running else { return }
        let previous = lastPath
        lastPath = path // establish the new baseline before any suspension
        guard let previous else { return }
        guard path.status == .satisfied else {
            log("network_path_update", ["result": "unavailable"])
            return // Let send/ping failures decide whether the socket is dead.
        }
        if previous.status == .unsatisfied {
            await requestReconnect(reason: "Network became reachable.")
        } else if previous.status == .satisfied, let old = previous.interfaceIndex, let current = path.interfaceIndex, old != current {
            await requestReconnect(reason: "Active network interface changed.")
        } else {
            log("network_path_update", ["result": "unchanged"])
        }
    }
    public func begin(id: UUID, at time: TimeInterval, settings: TranscriptionSettings? = nil) {
        guard jobs[id] == nil else { return }
        jobs[id] = Job(id: id, settings: settings ?? applied ?? desired, timing: DictationTiming(down: time))
        order.append(id)
    }
    public func append(id: UUID, pcm: Data) async {
        guard !pcm.isEmpty, pcm.count % 2 == 0, jobs[id]?.ended == nil, !canceled.contains(id), jobs[id] != nil else { return }
        jobs[id]?.pcm.append(pcm)
        await pump()
    }
    public func finish(id: UUID, at time: TimeInterval) async {
        guard var job = jobs[id], job.ended == nil else { return }
        if job.pcm.isEmpty { await cancel(id: id); return }
        job.ended = time; job.timing.up = time; jobs[id] = job
        results.enqueue(id)
        if case .blocked(let error) = state { fail(id, error); return }
        await pump()
    }
    public func cancel(id: UUID) async {
        guard jobs[id] != nil else { return }
        canceled.insert(id)
        await pump()
        if socket == nil { removeJob(id) }
    }
    private func removeJob(_ id: UUID) {
        wireActions = wireActions.filter {
            switch $0.value {
            case .append(let jobID, _), .commit(let jobID), .clear(let jobID): return jobID != id
            case .configure: return true
            }
        }
        jobs.removeValue(forKey: id); order.removeAll { $0 == id }; canceled.remove(id); ledger.remove(id)
    }
    private func tearDown() {
        generation = UUID()
        receiveTask?.cancel(); receiveTask = nil
        pingTask?.cancel(); pingTask = nil
        reconnectTask?.cancel(); reconnectTask = nil
        deadlineTask?.cancel(); deadlineTask = nil
        retryTask?.cancel(); retryTask = nil
        socket?.close(); socket = nil
        applied = nil; configuring = nil; owner = nil
        wireActions = [:]; ledger.reset()
    }
    private func connect() async {
        guard running else { return }
        tearDown()
        setState(.connecting)
        let token = generation
        guard let endpoint = URL(string: Self.endpoint) else {
            block(.local("The built-in Morph realtime URL is invalid. Rebuild the app.", code: "invalid_endpoint"))
            return
        }
        var request = URLRequest(url: endpoint)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30
        let socket = socketFactory(request)
        self.socket = socket
        socket.resume()
        receiveTask = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    await self?.receive(message, generation: token)
                }
            } catch {
                guard !Task.isCancelled else { return }
                await self?.transportFailed(error, task: socket, generation: token)
            }
        }
        deadlineTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.configurationTimedOut(token)
        }
    }
    private func configurationTimedOut(_ token: UUID) async {
        guard generation == token, state != .ready else { return }
        await disconnected(message: "Morph did not finish configuring the session.")
        emit(.error(.local("Morph did not finish configuring the session.", code: "session_configuration_timeout")))
    }
    private func transportFailed(_ error: Error, task: any SocketTransport, generation token: UUID) async {
        guard token == generation, running else { return }
        let status = task.responseStatus
        let refusal = await task.refusalError()
        guard token == generation, running else { return }
        if let status, status == 401 || status == 402 {
            let type = status == 401 ? "authentication_error" : "quota_exceeded_error"
            let failure = refusal ?? DictationError(type: type, code: "http_\(status)", message: "Morph rejected the WebSocket connection (HTTP \(status)).")
            block(failure); return
        }
        log("transport_error", ["http_status": status.map(String.init) ?? "none", "error_code": String((error as NSError).code)])
        await disconnected(message: status == 429 ? "Morph rate limit reached. Reconnecting with backoff." : "Disconnected. Audio will wait for reconnection.")
        emit(.error(refusal ?? .local(error.localizedDescription, code: "transport_error")))
    }
    private func disconnected(message: String, immediate: Bool = false) async {
        guard running else { return }
        tearDown()
        for id in order {
            guard var job = jobs[id] else { continue }
            if canceled.contains(id) { removeJob(id); continue }
            if job.offset > 0 || job.committed {
                if job.retries >= 1 {
                    fail(id, .local("The connection was lost again. This dictation could not be transcribed; please try again.", code: "retry_exhausted"))
                    continue
                }
                job.retries += 1
            }
            job.offset = 0; job.committed = false; jobs[id] = job
        }
        setState(.disconnected)
        log("disconnected", ["reason": message])
        let delay = immediate ? 0 : min(10, 0.5 * pow(2, Double(min(reconnectAttempt, 5)))) * reconnectJitter()
        reconnectAttempt += 1
        reconnectTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            await self?.connect()
        }
    }
    private func block(_ error: DictationError) {
        tearDown(); setState(.blocked(error)); emit(.error(error))
        for id in order where jobs[id]?.ended != nil { fail(id, error) }
    }
    private func startPings() {
        let token = generation
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !Task.isCancelled else { return }
                await self?.ping(token)
            }
        }
    }
    private func ping(_ token: UUID) {
        guard generation == token, let socket else { return }
        let watchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.pingFailed(token)
        }
        socket.ping { [weak self] error in
            watchdog.cancel()
            if error != nil { Task { await self?.pingFailed(token) } }
        }
    }
    private func pingFailed(_ token: UUID) async {
        guard generation == token else { return }
        await disconnected(message: "Morph keepalive timed out.")
        emit(.error(.local("Morph keepalive timed out.", code: "keepalive_timeout")))
    }
    private func send(_ value: [String: Any], action: WireAction?) async throws {
        let id = UUID().uuidString
        var value = value; value["event_id"] = id
        if let action { wireActions[id] = action }
        try await sendData(JSONSerialization.data(withJSONObject: value))
    }
    private func sendData(_ data: Data) async throws {
        guard let socket, let text = String(data: data, encoding: .utf8) else { throw URLError(.notConnectedToInternet) }
        try await socket.send(.string(text))
    }
    private func configure(_ settings: TranscriptionSettings) async throws {
        configuring = settings
        let eventID = UUID().uuidString
        wireActions[eventID] = .configure(settings)
        try await sendData(settings.sessionUpdate(eventID: eventID))
    }
    private func pump() async {
        if pumping { pumpRequested = true; return }
        guard state == .ready, configuring == nil else { return }
        pumping = true
        defer {
            pumping = false
            if pumpRequested { pumpRequested = false; Task { await self.pump() } }
        }
        let token = generation
        do {
            while token == generation, state == .ready, configuring == nil {
                if let id = order.first(where: { canceled.contains($0) && (owner == nil || owner == $0) }) {
                    try await send(["type": "input_audio_buffer.clear"], action: .clear(id))
                    guard token == generation else { break }
                    owner = nil; removeJob(id); continue
                }
                guard let id = owner ?? order.first(where: { id in
                    guard let job = jobs[id] else { return false }
                    return !job.committed && !canceled.contains(id) && job.retryAfter <= now
                }), let job = jobs[id] else {
                    if owner == nil, applied != desired { try await configure(desired) }
                    if let future = jobs.values.filter({ !$0.committed && $0.retryAfter > now }).map(\.retryAfter).min() {
                        retryTask?.cancel()
                        let delay = future - now
                        retryTask = Task { [weak self] in
                            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
                            guard !Task.isCancelled else { return }; await self?.pump()
                        }
                    }
                    break
                }
                // Keep the current open input buffer exclusive, even while other results arrive.
                if let owner, owner != id { break }
                if owner == nil, applied != job.settings {
                    guard owner == nil else { break }
                    try await configure(job.settings); break
                }
                let remaining = job.pcm.count - job.offset
                if remaining >= PCMChunker.chunkBytes || (job.ended != nil && remaining > 0) {
                    let size = min(PCMChunker.chunkBytes, remaining)
                    let bytes = job.pcm.subdata(in: job.offset..<(job.offset + size))
                    owner = id
                    // Mark before awaiting so disconnect knows this dictation may have reached Morph.
                    jobs[id]?.offset += size
                    try await send(["type": "input_audio_buffer.append", "audio": bytes.base64EncodedString()], action: .append(id, size))
                    guard token == generation else { break }
                    if jobs[id]?.timing.firstChunk == nil { jobs[id]?.timing.firstChunk = now }
                    log("input_audio_buffer.append", ["bytes": String(size), "dictation_id": id.uuidString])
                    continue
                }
                if job.ended != nil, remaining == 0, job.offset > 0 {
                    jobs[id]?.committed = true; jobs[id]?.timing.commit = now
                    ledger.sent(id)
                    try await send(["type": "input_audio_buffer.commit"], action: .commit(id))
                    guard token == generation else { break }
                    owner = nil
                    log("input_audio_buffer.commit", ["dictation_id": id.uuidString])
                    continue
                }
                // A session update is allowed during an active dictation. That job retains its snapshot.
                if applied != desired { try await configure(desired) }
                break
            }
        } catch {
            if token == generation { await disconnected(message: "Audio send failed. Reconnecting.") }
        }
    }
    private func receive(_ message: URLSessionWebSocketTask.Message, generation token: UUID) async {
        guard token == generation else { return }
        let data: Data
        switch message { case .string(let text): data = Data(text.utf8); case .data(let bytes): data = bytes; @unknown default: return }
        guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let type = value["type"] as? String else {
            emit(.error(.local("Morph returned an unreadable event.", code: "invalid_server_event"))); return
        }
        let itemID = value["item_id"] as? String ?? ""
        log(type, itemID.isEmpty ? [:] : ["item_id": itemID])
        switch type {
        case "session.created":
            setState(.configuring)
            do { try await configure(desired) } catch { await disconnected(message: "Session setup failed.") }
        case "session.updated":
            applied = configuring ?? desired; configuring = nil
            if let applied { emit(.settingsApplied(applied)) }
            wireActions = wireActions.filter { if case .configure = $0.value { return false }; return true }
            deadlineTask?.cancel(); deadlineTask = nil
            setState(.ready); reconnectAttempt = 0; startPings()
            await pump()
        case "input_audio_buffer.committed":
            if let id = ledger.committed(itemID: itemID) { log("paired", ["dictation_id": id.uuidString, "item_id": itemID]) }
        case "input_audio_buffer.cleared": break
        case "conversation.item.input_audio_transcription.delta":
            if let id = ledger.dictation(for: itemID), let delta = value["delta"] as? String { emit(.delta(id, delta)) }
        case "conversation.item.input_audio_transcription.completed":
            guard let id = ledger.dictation(for: itemID), var job = jobs[id], let text = value["transcript"] as? String else { return }
            job.timing.completed = now
            let usage = (value["usage"].flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .fragmentsAllowed]) }).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            log("usage", ["item_id": itemID, "usage": usage])
            results.resolve(id, with: .success(TranscriptResult(id: id, itemID: itemID, text: text, usage: usage, timing: job.timing)))
            removeJob(id); drainResults()
        case "conversation.item.input_audio_transcription.failed":
            guard let id = ledger.dictation(for: itemID) else { return }
            let error = DictationError.decode(value["error"] as? [String: Any] ?? [:])
            if error.type == "quota_exceeded_error" { block(error) }
            else if error.retryable, var job = jobs[id], job.retries == 0 {
                ledger.remove(id); job.retries += 1; job.offset = 0; job.committed = false; job.retryAfter = now + 1; jobs[id] = job
                retryTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard !Task.isCancelled else { return }; await self?.pump()
                }
            } else { fail(id, error) }
        case "error":
            let error = DictationError.decode(value["error"] as? [String: Any] ?? value)
            log("error", ["error_code": error.code, "error_type": error.type, "param": error.param ?? ""])
            if error.isFatalConnection { block(error); return }
            if let eventID = error.eventID, let action = wireActions.removeValue(forKey: eventID) {
                switch action {
                case .configure:
                    configuring = nil; desired = applied ?? TranscriptionSettings()
                    if applied == nil { setState(.configuring) } else { setState(.ready) }
                case .append(let id, _), .commit(let id):
                    if owner == id { canceled.insert(id) }
                    fail(id, error)
                case .clear: break
                }
            }
            emit(.error(error))
            if applied == nil, configuring == nil {
                do { try await configure(desired) } catch { await disconnected(message: "Session setup failed.") }
            } else { await pump() }
        default: break // Do not invent semantics for undocumented events.
        }
    }
    private func fail(_ id: UUID, _ error: DictationError) {
        let wasRecording = jobs[id]?.ended == nil
        if wasRecording { emit(.failed(id, error)) }
        else { results.resolve(id, with: .failure(error)) }
        if owner == id, socket != nil {
            canceled.insert(id); ledger.remove(id)
            Task { await self.pump() }
        } else { removeJob(id) }
        drainResults()
    }
    private func drainResults() {
        while let (id, result) = results.popReady() {
            switch result { case .success(let result): emit(.result(result)); case .failure(let error): emit(.failed(id, error)) }
        }
    }
}
