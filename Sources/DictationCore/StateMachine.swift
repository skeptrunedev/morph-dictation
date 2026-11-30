import Foundation

public enum RecordingMode: String, Sendable, Equatable { case hold, handsFree }
public enum DictationState: Equatable, Sendable {
    case idle
    case recording(RecordingMode)
    case transcribing
    case inserting
    case error(String)

    public enum Event: Equatable, Sendable {
        case begin(RecordingMode), cancel, release(duration: TimeInterval, hasAudio: Bool)
        case stop(hasAudio: Bool), completed(isOldest: Bool), inserted, noSpeech
        case fail(String), dismissError
    }
    /// The only mutator for dictation lifecycle state. Invalid transitions are rejected.
    @discardableResult public mutating func transition(_ event: Event) -> Bool {
        switch (self, event) {
        case (_, .fail(let message)): self = .error(message)
        case (.idle, .begin(let mode)): self = .recording(mode)
        case (.recording, .cancel): self = .idle
        case (.recording(.hold), .release(let duration, let audio)):
            self = duration < 0.2 || !audio ? .idle : .transcribing
        case (.recording, .stop(let audio)): self = audio ? .transcribing : .idle
        case (.transcribing, .completed(true)): self = .inserting
        case (.transcribing, .noSpeech): self = .idle
        case (.inserting, .inserted): self = .idle
        case (.error, .dismissError): self = .idle
        default: return false
        }
        return true
    }
}

public struct PCMChunker: Sendable {
    public static let sampleRate = 16000
    public static let chunkBytes = 3200
    private var pending = Data()
    public init() {}
    public mutating func append(_ bytes: Data) -> [Data] {
        pending.append(bytes)
        var chunks: [Data] = []
        while pending.count >= Self.chunkBytes {
            chunks.append(Data(pending.prefix(Self.chunkBytes)))
            pending.removeFirst(Self.chunkBytes)
        }
        return chunks
    }
    public mutating func finish() -> Data {
        let result = pending; pending = Data(); return result
    }
    public var bufferedBytes: Int { pending.count }
}

public struct DictationTiming: Sendable {
    public var down: TimeInterval
    public var firstChunk: TimeInterval?
    public var up: TimeInterval?
    public var commit: TimeInterval?
    public var completed: TimeInterval?
    public var inserted: TimeInterval?
    public init(down: TimeInterval = ProcessInfo.processInfo.systemUptime) { self.down = down }
    public var measurements: [String: Double] {
        var result: [String: Double] = [:]
        if let firstChunk { result["down_to_first_chunk_ms"] = (firstChunk - down) * 1000 }
        if let up, let commit { result["up_to_commit_ms"] = (commit - up) * 1000 }
        if let commit, let completed { result["commit_to_completed_ms"] = (completed - commit) * 1000 }
        if let completed, let inserted { result["completed_to_inserted_ms"] = (inserted - completed) * 1000 }
        if let up, let inserted { result["up_to_inserted_ms"] = (inserted - up) * 1000 }
        return result
    }
}

/// Assignments survive out-of-order completion, but are reset on a new socket generation.
public struct CommitLedger: Sendable {
    private var awaiting: [UUID] = []
    private var items: [String: UUID] = [:]
    public init() {}
    public mutating func sent(_ id: UUID) { awaiting.append(id) }
    public mutating func committed(itemID: String) -> UUID? {
        guard !awaiting.isEmpty else { return nil }
        let id = awaiting.removeFirst(); items[itemID] = id; return id
    }
    public func dictation(for itemID: String) -> UUID? { items[itemID] }
    public mutating func remove(_ id: UUID) { items = items.filter { $0.value != id }; awaiting.removeAll { $0 == id } }
    public mutating func reset() { awaiting = []; items = [:] }
}

public struct OrderedResults<Value> {
    private var order: [UUID] = []
    private var results: [UUID: Value] = [:]
    public init() {}
    public mutating func enqueue(_ id: UUID) { if !order.contains(id) { order.append(id) } }
    public mutating func resolve(_ id: UUID, with value: Value) { if order.contains(id) { results[id] = value } }
    public mutating func popReady() -> (UUID, Value)? {
        guard let id = order.first, let value = results.removeValue(forKey: id) else { return nil }
        order.removeFirst(); return (id, value)
    }
}
