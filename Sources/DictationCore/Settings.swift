import Foundation

public enum TranscriptionStyle: String, Codable, CaseIterable, Sendable { case clean, verbatim }
public enum HotkeyMode: String, Codable, CaseIterable, Sendable { case hold, handsFree, both }
public enum Hotkey: UInt16, Codable, CaseIterable, Sendable { case rightOption = 61, fn = 63 }

public struct TranscriptionSettings: Codable, Equatable, Sendable {
    public var language: String?
    public var style: TranscriptionStyle
    public var keyterms: [String]
    public init(language: String? = nil, style: TranscriptionStyle = .clean, keyterms: [String] = []) {
        self.language = language; self.style = style; self.keyterms = keyterms
    }
    public static let languages = "ar bg bn cs da de el en es et fi fr he hi hr hu id it ja ko lt lv mr mt nl pl pt ro ru sk sl sv ta te th tl tr uk vi zh".split(separator: " ").map(String.init)
    public func validated() throws -> Self {
        if let language, !Self.languages.contains(language) { throw DictationError.local("Unsupported language: \(language)", code: "invalid_language") }
        let clean = keyterms.map { term in
            String(term.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0 != "<" && $0 != ">" }).trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        guard clean.count <= 100 else { throw DictationError.local("Vocabulary allows at most 100 terms.", code: "too_many_keyterms") }
        guard clean.reduce(0, { $0 + $1.count }) < 2000 else { throw DictationError.local("Vocabulary must contain fewer than 2,000 characters.", code: "keyterms_too_long") }
        return Self(language: language, style: style, keyterms: clean)
    }
    public func sessionUpdate(eventID: String) throws -> Data {
        let settings = try validated()
        var transcription: [String: Any] = ["model": "morph-transcribe", "style": settings.style.rawValue, "keyterms": settings.keyterms]
        if let language = settings.language { transcription["language"] = language }
        return try JSONSerialization.data(withJSONObject: ["type": "session.update", "event_id": eventID, "session": ["type": "transcription", "audio": ["input": ["format": ["type": "audio/pcm", "rate": 16000], "turn_detection": NSNull(), "transcription": transcription]]]])
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var transcription = TranscriptionSettings()
    public var hotkey: Hotkey = .rightOption
    public var mode: HotkeyMode = .both
    public var microphoneUID: String? = nil
    public var sounds = false
    public var trailingSpace = true
    public var historyEnabled = true
    public var keepMicrophoneReady = false
    public var livePreview = true // persisted legacy key for the "Type as I talk" preference
    public var debugTranscripts = false
    public init() {}
    private enum CodingKeys: String, CodingKey {
        case transcription, hotkey, mode, microphoneUID, sounds, trailingSpace, historyEnabled, keepMicrophoneReady, livePreview, debugTranscripts
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        transcription = try values.decode(TranscriptionSettings.self, forKey: .transcription)
        hotkey = try values.decode(Hotkey.self, forKey: .hotkey)
        mode = try values.decode(HotkeyMode.self, forKey: .mode)
        microphoneUID = try values.decodeIfPresent(String.self, forKey: .microphoneUID)
        sounds = try values.decode(Bool.self, forKey: .sounds)
        trailingSpace = try values.decode(Bool.self, forKey: .trailingSpace)
        historyEnabled = try values.decode(Bool.self, forKey: .historyEnabled)
        keepMicrophoneReady = try values.decode(Bool.self, forKey: .keepMicrophoneReady)
        livePreview = try values.decodeIfPresent(Bool.self, forKey: .livePreview) ?? true
        debugTranscripts = try values.decode(Bool.self, forKey: .debugTranscripts)
    }
}

public struct DictationError: Error, LocalizedError, Equatable, Sendable {
    public var type: String
    public var code: String
    public var message: String
    public var param: String?
    public var eventID: String?
    public var errorDescription: String? { message + (param.map { " (\($0))" } ?? "") }
    public var isFatalConnection: Bool { type == "authentication_error" || type == "quota_exceeded_error" }
    public var retryable: Bool { type == "server_error" || type == "rate_limit_error" }
    public init(type: String, code: String, message: String, param: String? = nil, eventID: String? = nil) {
        self.type = type; self.code = code; self.message = message; self.param = param; self.eventID = eventID
    }
    public static func local(_ message: String, code: String) -> Self { .init(type: "local_error", code: code, message: message) }
    public static func decode(_ value: [String: Any]) -> Self {
        .init(type: value["type"] as? String ?? "server_error", code: value["code"] as? String ?? "unknown_error", message: value["message"] as? String ?? "Morph returned an unknown error.", param: value["param"] as? String, eventID: value["event_id"] as? String)
    }
    public var userMessage: String {
        switch type {
        case "authentication_error": return "Invalid Morph API key. Open Settings and save a valid key. \(message)"
        case "quota_exceeded_error": return "Morph billing limit reached. Check https://www.morphllm.com/dashboard. \(message)"
        default: return errorDescription ?? message
        }
    }
}
