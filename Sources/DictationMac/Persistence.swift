import Foundation
import OSLog
import ServiceManagement
import DictationCore

public enum AppPaths {
    public static func applicationSupport() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("Morph Dictation", isDirectory: true)
    }
    public static var logs: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Morph Dictation", isDirectory: true) }
}
public struct HistoryEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var text: String
    public init(id: UUID = UUID(), timestamp: Date = Date(), text: String) { self.id = id; self.timestamp = timestamp; self.text = text }
}
public struct SettingsStore {
    private let defaults: UserDefaults
    // A named suite is for another domain/app group. Passing the current app's
    // bundle identifier to init(suiteName:) is an error and can return nil.
    // .standard already owns com.morph.dictation inside the installed app.
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    public func load() throws -> AppSettings {
        guard let data = defaults.data(forKey: "settings.v1") else { return AppSettings() }
        do { return try JSONDecoder().decode(AppSettings.self, from: data) }
        catch { throw DictationError.local("Saved settings could not be read. Defaults are active; save Settings to repair them.", code: "settings_read_failed") }
    }
    public func save(_ settings: AppSettings) throws { defaults.set(try JSONEncoder().encode(settings), forKey: "settings.v1") }
    // Separate from AppSettings' Codable payload, preserving older settings.
    public var hasSuccessfulDictation: Bool { defaults.bool(forKey: "setup.firstSuccessfulDictation") }
    public func markSuccessfulDictation() { defaults.set(true, forKey: "setup.firstSuccessfulDictation") }
}
public actor HistoryStore {
    private let directory: URL?
    public init(directory: URL? = nil) { self.directory = directory }
    public var file: URL {
        get throws { try (directory ?? AppPaths.applicationSupport()).appendingPathComponent("history.json") }
    }
    public func load(enabled: Bool) throws -> [HistoryEntry] {
        guard enabled else { try clear(); return [] }
        let file = try file
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        do { return Array(try JSONDecoder().decode([HistoryEntry].self, from: Data(contentsOf: file)).prefix(50)) }
        catch { throw DictationError.local("History could not be read. Use Clear history in Settings to repair it.", code: "history_read_failed") }
    }
    public func save(_ entries: [HistoryEntry], enabled: Bool) throws {
        guard enabled else { try clear(); return }
        do {
            let file = try file
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(Array(entries.prefix(50))).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch { throw DictationError.local("History could not be saved: \(error.localizedDescription)", code: "history_write_failed") }
    }
    public func clear() throws {
        let file = try file
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do { try FileManager.default.removeItem(at: file) }
        catch { throw DictationError.local("History could not be cleared: \(error.localizedDescription)", code: "history_clear_failed") }
    }
}
public enum LaunchAtLogin {
    public static var enabled: Bool { SMAppService.mainApp.status == .enabled }
    public static func setEnabled(_ enabled: Bool) throws {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { throw DictationError.local("Launch at login could not be changed: \(error.localizedDescription). Check System Settings → General → Login Items.", code: "login_item_failed") }
    }
}

public final class RotatingLog: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.morph.dictation.log", qos: .utility)
    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "dictation")
    private let directory: URL
    private let limit: Int
    public var onError: (@Sendable (String) -> Void)?
    public init(directory: URL = AppPaths.logs, limit: Int = 5 * 1024 * 1024) { self.directory = directory; self.limit = limit }
    public static func sanitized(_ event: String, fields: [String: String], debugTranscripts: Bool) -> [String: String] {
        let allowed: Set<String> = ["item_id", "dictation_id", "error_code", "error_type", "param", "http_status", "bytes", "usage", "reason", "result", "device_id", "previous_device_id", "hardware_format", "previous_hardware_format", "sample_rate", "previous_sample_rate", "channels", "previous_channels", "milliseconds", "down_to_first_live_typed_ms", "kept", "deleted", "typed", "down_to_first_buffer_ms", "down_to_first_chunk_ms", "up_to_commit_ms", "commit_to_completed_ms", "completed_to_inserted_ms", "up_to_inserted_ms"]
        var safe = fields.filter { allowed.contains($0.key) || (debugTranscripts && event == "transcript" && $0.key == "text") }
        safe = safe.mapValues { $0.replacingOccurrences(of: "sk-[A-Za-z0-9_-]{8,}", with: "[REDACTED]", options: .regularExpression) }
        return safe
    }
    public func write(_ event: String, fields: [String: String] = [:], debugTranscripts: Bool = false) {
        let safe = Self.sanitized(event, fields: fields, debugTranscripts: debugTranscripts)
        if event == "transcript" && !debugTranscripts { return }
        queue.async {
            let record: [String: Any] = ["timestamp": ISO8601DateFormatter().string(from: Date()), "event": event, "fields": safe]
            guard var data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) else { return }
            data.append(0x0a)
            if let line = String(data: data, encoding: .utf8) { self.logger.info("\(line, privacy: .public)") }
            do {
                try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let file = self.directory.appendingPathComponent("dictation.log")
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if size + data.count > self.limit {
                    let previous = self.directory.appendingPathComponent("dictation.1.log")
                    if FileManager.default.fileExists(atPath: previous.path) { try FileManager.default.removeItem(at: previous) }
                    if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.moveItem(at: file, to: previous) }
                }
                if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.seekToEnd(); try handle.write(contentsOf: data)
            } catch { self.onError?("Debug log could not be written: \(error.localizedDescription)") }
        }
    }
    public func flush() async { await withCheckedContinuation { continuation in queue.async { continuation.resume() } } }
}
