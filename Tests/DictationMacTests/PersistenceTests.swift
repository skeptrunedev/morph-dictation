import Foundation
import Testing
import DictationCore
@testable import DictationMac

@Test func historyLimitClearAndOffSwitch() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = HistoryStore(directory: directory)
    let entries = (0..<60).map { HistoryEntry(text: "Fixture \($0)") }
    try await store.save(entries, enabled: true)
    let loaded = try await store.load(enabled: true)
    #expect(loaded.count == 50)
    #expect(loaded.first == entries.first)
    let off = try await store.load(enabled: false)
    #expect(off.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("history.json").path))
    try await store.save(entries, enabled: false)
    #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("history.json").path))
}
@Test func settingsRoundTripContainsNoCredential() throws {
    let suite = "com.morph.dictation.tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SettingsStore(defaults: defaults)
    var settings = AppSettings(); settings.transcription.language = "ja"; settings.transcription.style = .verbatim
    settings.hotkey = .fn; settings.historyEnabled = false; settings.microphoneUID = "fixture-device"
    try store.save(settings)
    #expect(try store.load() == settings)
    let encoded = String(data: try #require(defaults.data(forKey: "settings.v1")), encoding: .utf8)!
    #expect(!encoded.contains("apiKey"))
}
@Test func logsRedactSecretsAndOmitTranscriptsByDefault() {
    let fields = ["text": "secret transcript", "Authorization": "Bearer private", "error_code": "sk-fakefixturecredential"]
    let safe = RotatingLog.sanitized("error", fields: fields, debugTranscripts: false)
    #expect(safe["text"] == nil); #expect(safe["Authorization"] == nil)
    #expect(safe["error_code"] == "[REDACTED]")
    #expect(RotatingLog.sanitized("transcript", fields: fields, debugTranscripts: true)["text"] == "secret transcript")
}
@Test func logRotatesAndHasNoAudio() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let logger = RotatingLog(directory: directory, limit: 300)
    for _ in 0..<8 { logger.write("latency", fields: ["commit_to_completed_ms": "195", "audio": "must not persist", "text": "must not persist"]) }
    await logger.flush()
    #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("dictation.1.log").path))
    let text = try String(contentsOf: directory.appendingPathComponent("dictation.log"))
    #expect(!text.contains("must not persist"))
}
