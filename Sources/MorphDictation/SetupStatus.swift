import Foundation
import DictationCore

enum KeyCheck: Equatable {
    case missing, waitingForKeychain, checking, passed, failed(String)
    var isBusy: Bool { self == .waitingForKeychain || self == .checking }
    var message: String {
        switch self {
        case .missing: return "Add your API key"
        case .waitingForKeychain: return "Waiting for Keychain access… Approve or deny the macOS Keychain prompt if shown."
        case .checking: return "Testing connection…"
        case .passed: return "OK — live connection verified"
        case .failed(let message): return message
        }
    }
}

enum DictationFeedback {
    case idle, listening, transcribing, inserted(Double?), message(String)
    var showsSetupStatus: Bool { if case .listening = self { return false }; return true }
    var message: String {
        switch self {
        case .idle: return "Click in the box, then try a dictation."
        case .listening: return "Listening"
        case .transcribing: return "Transcribing"
        case .inserted(let milliseconds):
            return milliseconds.map { String(format: "Inserted in %.0f ms", $0) } ?? "Inserted"
        case .message(let message): return message
        }
    }
}

extension Hotkey {
    var displayName: String { self == .rightOption ? "Right Option" : "Fn / Globe" }
}
