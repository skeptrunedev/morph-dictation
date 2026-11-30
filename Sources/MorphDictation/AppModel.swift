import Foundation
import AppKit
import AVFoundation
import Combine
import OSLog
import DictationCore
import DictationMac

enum MenuIconState { case idle, recording, transcribing, permission, copied, error, disconnected }
enum NoticeKind { case information, copied, error }

@MainActor final class AppModel: ObservableObject {
    @Published var settings = AppSettings()
    @Published var connection = ConnectionState.disconnected
    @Published var level = 0.0
    @Published var paused = false
    @Published var secureInput = false
    @Published var lastLatency: Double?
    @Published var lastMessage: String?
    @Published var keySuffix = ""
    @Published private(set) var keyCheck = KeyCheck.missing
    @Published private(set) var hasSuccessfulDictation = false
    @Published private(set) var dictationFeedback = DictationFeedback.idle
    @Published private var connectionError: String?
    @Published private var hotkeyError: String?
    @Published var history: [HistoryEntry] = []
    @Published var recovery: [HistoryEntry] = []
    @Published var lastTranscript: HistoryEntry?
    @Published private var postedInsertions: Set<UUID> = []
    @Published var launchAtLogin = LaunchAtLogin.enabled
    @Published var devices: [AudioInputDevice] = []
    @Published private var records: [UUID: Record] = [:]
    @Published private var temporaryMessage: String?
    @Published private var noticeKind = NoticeKind.information
    let permissions = Permissions()
    let client = RealtimeClient()
    let capture = MicrophoneCapture()
    let hotkey = GlobalHotkey()
    let liveTyping = LiveTyping()
    let inserter = TextInserter(clipboard: SystemClipboard(), poster: SystemPastePoster())
    private let logger = RotatingLog()
    private let settingsStore = SettingsStore()
    private let historyStore = HistoryStore()
    private var historyWrite: Task<Void, Never>?
    private var audioTask: Task<Void, Never>?
    private var clientTask: Task<Void, Never>?
    private var limitTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var insertionTask: Task<Void, Never>?
    private var insertionQueue: [TranscriptResult] = []
    private var activeID: UUID?
    private var wakeObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var sleepCancellation: Task<Void, Never>?
    private enum PowerState { case awake, asleep }
    private var powerState = PowerState.awake
    private var feedbackID: UUID?
    private var previewKey = ""
    private var acknowledgedTranscription: TranscriptionSettings?
    private var previews: [UUID: LivePreviewSession] = [:]
    private var previewTasks: [UUID: Task<Void, Never>] = [:]
    private var isShuttingDown = false
    private struct Record {
        var state: DictationState
        var mode: RecordingMode
        var down: TimeInterval
        var transcription: TranscriptionSettings
        var acceptsPreview = true
        var bytes = 0
    }
    var state: DictationState {
        if let temporaryMessage { return .error(temporaryMessage) }
        if let activeID, let record = records[activeID] { return record.state }
        if records.values.contains(where: { $0.state == .inserting }) { return .inserting }
        if records.values.contains(where: { $0.state == .transcribing }) { return .transcribing }
        return .idle
    }
    var hasInFlightDictation: Bool { !records.isEmpty || !insertionQueue.isEmpty || insertionTask != nil }
    var hasPendingDictations: Bool { hasInFlightDictation || (!recovery.isEmpty && !settings.historyEnabled) }
    var menuIconState: MenuIconState {
        if activeID != nil { return .recording }
        if temporaryMessage != nil {
            if noticeKind == .copied { return .copied }
            if noticeKind == .error { return .error }
        }
        if !permissions.ready || permissions.isRepairing { return .permission }
        if hotkeyError != nil { return .error }
        if case .blocked = connection { return .error }
        if connection != .ready { return .disconnected }
        if connectionError != nil { return .error }
        if records.values.contains(where: { $0.state == .transcribing || $0.state == .inserting }) { return .transcribing }
        return .idle
    }
    var overlayID: UUID? {
        if let activeID { return activeID }
        return records.filter { ($0.value.state == .transcribing || $0.value.state == .inserting) && !postedInsertions.contains($0.key) }
            .min(by: { $0.value.down < $1.value.down })?.key
    }
    var overlayState: DictationState {
        if let temporaryMessage, noticeKind == .error || noticeKind == .copied { return .error(temporaryMessage) }
        if let state = overlayID.flatMap({ records[$0]?.state }) { return state }
        return temporaryMessage.map(DictationState.error) ?? .idle
    }
    var overlayCopied: Bool { temporaryMessage != nil && noticeKind == .copied }
    var keyTestStatus: String { keyCheck.message }
    var connectionStatus: String {
        if keyCheck == .waitingForKeychain { return keyCheck.message }
        if let connectionError { return connectionError }
        if case .blocked(let error) = connection { return error.localizedDescription }
        if connection == .ready { return "Connected" }
        if keySuffix.isEmpty { return "Add your API key" }
        return "Reconnecting"
    }
    private var missingRequirement: String? {
        switch keyCheck {
        case .missing: return "Add your API key"
        case .waitingForKeychain: return "Waiting for Keychain access…"
        case .checking: return "Testing your API key…"
        case .failed(let message): return message
        case .passed: break
        }
        if permissions.microphone != .authorized { return "Allow microphone access" }
        if permissions.isRepairing { return "Refreshing Accessibility after rebuild…" }
        if !permissions.accessibility { return "Allow Accessibility access" }
        if paused { return "Resume dictation to continue" }
        if let hotkeyError { return hotkeyError }
        if !hotkey.isRunning { return "The hotkey is not ready. Choose Try again." }
        if secureInput { return "Click in the dictation box or leave the password field" }
        if connection != .ready { return connectionStatus }
        return nil
    }
    var setupHeadline: String {
        missingRequirement ?? (settings.mode == .handsFree
            ? "Double tap \(settings.hotkey.displayName) to dictate"
            : "Press and hold \(settings.hotkey.displayName) to dictate")
    }
    var setupReady: Bool { missingRequirement == nil }
    var status: String {
        switch state {
        case .recording: return connection == .ready ? "Listening…" : "Listening offline — audio waits in memory"
        case .transcribing: return connection == .ready ? "Transcribing…" : "Waiting for connection…"
        case .inserting: return "Inserting…"
        case .error(let message): return missingRequirement ?? message
        case .idle: return missingRequirement ?? (settings.mode == .handsFree
            ? "Double tap \(settings.hotkey.displayName) to dictate"
            : "Hold \(settings.hotkey.displayName) to dictate")
        }
    }
    func start() {
        hasSuccessfulDictation = settingsStore.hasSuccessfulDictation
        do { settings = try settingsStore.load() } catch { notice(error.localizedDescription) }
        logger.onError = { [weak self] message in Task { @MainActor in self?.lastMessage = message } }
        historyWrite = Task {
            do { history = try await historyStore.load(enabled: settings.historyEnabled) }
            catch { notice(error.localizedDescription) }
        }
        devices = AudioDevices.inputs()
        audioTask = Task { [weak self, capture] in
            for await event in capture.events { guard let self else { return }; await self.receiveAudio(event) }
        }
        clientTask = Task { [weak self, client] in
            for await event in client.events { guard let self else { return }; await self.receiveClient(event) }
        }
        liveTyping.log = { [weak self] event, fields in self?.log(event, fields) }
        hotkey.onUserInput = { [weak self] reason in
            guard let self else { return }
            self.liveTyping.interrupt(reason: reason, except: reason == "escape_cancel" ? self.activeID : nil)
        }
        hotkey.onAction = { [weak self] action, time in self?.handle(action, at: time) }
        hotkey.onSecureInput = { [weak self] secure in self?.secureInput = secure }
        permissions.changed = { [weak self] in self?.refreshPermissions() }
        permissions.startPolling()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didWake() }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.willSleep() }
        }
        refreshPermissions()
        Task { await connect() }
    }
    func connect() async {
        guard !keyCheck.isBusy, !isShuttingDown else { return }
        keyCheck = .waitingForKeychain; connectionError = nil; previewKey = ""
        do {
            let storedKey = try await KeychainStore.load(allowInteraction: true)
            guard !isShuttingDown else { return }
            guard let key = storedKey else { keySuffix = ""; keyCheck = .missing; return }
            keySuffix = String(key.suffix(4))
            previewKey = key; keyCheck = .checking
            try await client.start(key: key, settings: settings.transcription)
            if isShuttingDown { await client.stop() }
        } catch {
            guard !isShuttingDown else { return }
            keyCheck = .failed(error.localizedDescription); connectionError = error.localizedDescription
            notice(error.localizedDescription)
        }
    }
    func refreshPermissions() {
        objectWillChange.send()
        if permissions.accessibility, !permissions.isRepairing, !paused, powerState == .awake {
            if !hotkey.isRunning { hotkey.configure(key: settings.hotkey, mode: settings.mode) }
            switch hotkey.start() {
            case .running: hotkeyError = nil
            case .accessibilityRequired: hotkeyError = "Allow Accessibility access"
            case .monitorFailed:
                hotkeyError = "The hotkey event monitors could not be started. Check Accessibility, then choose Try again."
            }
        } else {
            liveTyping.interrupt(reason: "hotkey_monitor_stopped")
            hotkey.stop()
            hotkeyError = nil
        }
        if !permissions.ready, activeID != nil { handle(.cancel, at: ProcessInfo.processInfo.systemUptime) }
        capture.configure(uid: settings.microphoneUID, keepReady: permissions.ready && hotkey.isRunning && !paused && powerState == .awake && settings.keepMicrophoneReady)
    }
    private func willSleep() {
        powerState = .asleep
        liveTyping.interrupt(reason: "sleep")
        if let id = activeID {
            cancelPreview(id, reason: "sleep")
            liveTyping.cancel(id, reason: "sleep")
            records.removeValue(forKey: id); activeID = nil
            updateFeedback(.message("Canceled because the Mac went to sleep."), for: id)
            log("dictation_canceled_for_sleep", ["dictation_id": id.uuidString])
            sleepCancellation = Task { await client.cancel(id: id) }
        }
        limitTask?.cancel(); hotkey.resetGesture(); hotkey.stop(); level = 0
        for preview in previews.values { preview.close() }
        capture.suspend() // releases the input before returning from willSleep
    }
    private func didWake() {
        powerState = .awake
        refreshPermissions()
        Task {
            await sleepCancellation?.value
            sleepCancellation = nil
            await client.reconnectNow(reason: .wake)
        }
    }
    func apply(_ newSettings: AppSettings) {
        do {
            var next = newSettings; next.transcription = try next.transcription.validated()
            let previous = settings; try settingsStore.save(next); settings = next
            if previous.hotkey != next.hotkey || previous.mode != next.mode { hotkey.configure(key: next.hotkey, mode: next.mode) }
            if previous.microphoneUID != next.microphoneUID || previous.keepMicrophoneReady != next.keepMicrophoneReady {
                capture.configure(uid: next.microphoneUID, keepReady: permissions.ready && hotkey.isRunning && next.keepMicrophoneReady && !paused && powerState == .awake)
            }
            if !next.historyEnabled { clearHistory() }
            if previous.livePreview && !next.livePreview {
                for id in Array(previews.keys) { cancelPreview(id, reason: "disabled") }
                for id in Array(records.keys) { liveTyping.stopLive(id, reason: "disabled") }
            }
            Task { do { try await client.updateSettings(next.transcription) } catch { notice(error.localizedDescription) } }
        } catch { notice(error.localizedDescription) }
    }
    @discardableResult func saveKey(_ key: String) async -> Bool {
        guard !keyCheck.isBusy, !isShuttingDown else { return false }
        keyCheck = .waitingForKeychain; connectionError = nil
        do {
            try await KeychainStore.save(key, allowInteraction: true)
            guard !isShuttingDown else { return false }
            let savedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            keySuffix = String(savedKey.suffix(4)); previewKey = savedKey
            keyCheck = .checking
            // The saved value is already in memory; don't request Keychain a
            // second time just to start the live connection test.
            try await client.start(key: savedKey, settings: settings.transcription)
            if isShuttingDown { await client.stop(); return false }
            return true
        } catch {
            guard !isShuttingDown else { return false }
            keyCheck = .failed(error.localizedDescription); notice(error.localizedDescription); return false
        }
    }
    func testKey() {
        guard !hasInFlightDictation, !keyCheck.isBusy, !isShuttingDown else { return }
        // The live session is the test: OK is shown only after session.updated.
        Task { await connect() }
    }
    func togglePause() { paused.toggle(); refreshPermissions() }
    func handle(_ action: HotkeyGesture.Action, at time: TimeInterval) {
        switch action {
        case .begin(let mode):
            guard !paused, !secureInput, powerState == .awake, permissions.ready, hotkey.isRunning, activeID == nil else { return }
            let id = UUID()
            var state = DictationState.idle; state.transition(.begin(mode))
            records[id] = Record(state: state, mode: mode, down: time, transcription: acknowledgedTranscription ?? settings.transcription)
            liveTyping.begin(id, down: time, enabled: settings.livePreview)
            activeID = id; lastMessage = nil; temporaryMessage = nil
            feedbackID = id; dictationFeedback = .listening
            capture.start(id: id, down: time)
            startPreview(id)
            if settings.sounds { NSSound(named: "Tink")?.play() }
            limitTask?.cancel()
            limitTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 59 * 60 * 1_000_000_000)
                guard !Task.isCancelled, let self, self.activeID == id else { return }
                self.handle(.finish, at: ProcessInfo.processInfo.systemUptime)
                self.hotkey.resetGesture()
                self.notice("Stopped at 59 minutes to stay below Morph’s 60-minute limit.")
            }
        case .cancel, .finish:
            guard let id = activeID, var record = records[id] else { return }
            if action == .cancel { record.state.transition(.cancel) }
            else if record.mode == .hold { record.state.transition(.release(duration: time - record.down, hasAudio: true)) }
            else { record.state.transition(.stop(hasAudio: true)) }
            records[id] = record; activeID = nil; limitTask?.cancel(); level = 0
            updateFeedback(record.state == .idle ? .message(action == .cancel ? "Canceled" : "Tap ignored") : .transcribing, for: id)
            if record.state == .idle {
                cancelPreview(id, reason: "canceled")
                liveTyping.cancel(id, reason: "canceled")
            }
            else { previews[id]?.endCapture(at: time) }
            capture.stop(id: id, up: time)
            if settings.sounds && action == .finish { NSSound(named: "Pop")?.play() }
        }
    }
    private func receiveAudio(_ event: AudioCaptureEvent) async {
        switch event {
        case .began(let id, let down):
            // Retain canceled taps until ended so they still send clear. Sleep
            // removes its record, so delayed capture events cannot revive it.
            guard let record = records[id] else { return }
            await client.begin(id: id, at: down, settings: record.transcription)
        case .startup(let id, let milliseconds):
            log("microphone_start", ["dictation_id": id.uuidString, "milliseconds": String(format: "%.1f", milliseconds)])
            if milliseconds > 150, activeID == id {
                notice(String(format: "Microphone startup took %.0f ms. Enable Keep microphone ready in Settings to reduce startup delay; it keeps AirPods in headset mode.", milliseconds), kind: .information)
                log("audio_warning", ["error_code": "slow_microphone_start", "dictation_id": id.uuidString])
            }
        case .firstBuffer(let id, let milliseconds):
            var fields = ["dictation_id": id.uuidString]
            if let milliseconds { fields["down_to_first_buffer_ms"] = String(format: "%.1f", milliseconds) }
            else { fields["result"] = "no_buffer" }
            log("microphone_first_buffer", fields)
        case .pcm(let id, let data, let level):
            guard let record = records[id], record.state != .idle else { return }
            records[id]?.bytes += data.count
            if activeID == id { self.level = level }
            previews[id]?.append(data)
            await client.append(id: id, pcm: data)
        case .ended(let id, let up):
            guard var record = records[id] else { await client.cancel(id: id); return }
            if activeID == id {
                // A removed device stopped capture; commit the audio already collected.
                record.state.transition(.stop(hasAudio: record.bytes > 0)); records[id] = record
                activeID = nil; limitTask?.cancel(); level = 0; hotkey.resetGesture()
                updateFeedback(.transcribing, for: id)
            }
            if record.state == .idle || record.bytes == 0 {
                cancelPreview(id, reason: record.state == .idle ? "canceled" : "no_audio")
                liveTyping.cancel(id, reason: record.state == .idle ? "canceled" : "no_audio")
                await client.cancel(id: id); records.removeValue(forKey: id)
                if record.state != .idle { updateFeedback(.message("No speech"), for: id); notice("No speech", kind: .information) }
            } else {
                previews[id]?.finish(at: up)
                await client.finish(id: id, at: up)
            }
        case .error(let id, let error):
            if let id {
                cancelPreview(id, reason: "capture_failed")
                liveTyping.cancel(id, reason: "capture_failed")
                await client.cancel(id: id)
                records[id]?.state.transition(.fail(error.userMessage))
                if activeID == id { activeID = nil; limitTask?.cancel(); hotkey.resetGesture(); capture.stop(id: id, up: ProcessInfo.processInfo.systemUptime) }
                records.removeValue(forKey: id)
            }
            updateFeedback(.message(error.localizedDescription), for: id)
            notice(error.userMessage); log("audio_error", ["error_code": error.code])
        case .deviceChanged: devices = AudioDevices.inputs()
        case .log(let event, let fields): log(event, fields)
        }
    }
    private func receiveClient(_ event: ClientEvent) async {
        switch event {
        case .connection(let state):
            connection = state
            switch state { case .disconnected, .connecting, .blocked: acknowledgedTranscription = nil; default: break }
            if state == .ready {
                if keyCheck != .waitingForKeychain { keyCheck = .passed; connectionError = nil }
                if let id = activeID { updateFeedback(.listening, for: id) }
                else if let id = feedbackID, let record = records[id], record.state == .transcribing || record.state == .inserting {
                    updateFeedback(.transcribing, for: id)
                }
            }
            if case .blocked(let error) = state {
                if keyCheck != .waitingForKeychain { keyCheck = .failed(error.localizedDescription) }
                connectionError = error.localizedDescription
            }
        case .settingsApplied(let settings): acknowledgedTranscription = settings
        case .log(let type, let fields): log(type, fields)
        case .delta: break // Final-model deltas are never typed.
        case .result(let result):
            records[result.id]?.acceptsPreview = false
            liveTyping.seal(result.id)
            insertionQueue.append(result)
            drainInsertions()
        case .failed(let id, let error):
            cancelPreview(id, reason: "dictation_failed")
            liveTyping.cancel(id, reason: "dictation_failed")
            if activeID == id { activeID = nil; limitTask?.cancel(); hotkey.resetGesture(); capture.stop(id: id, up: ProcessInfo.processInfo.systemUptime) }
            records[id]?.state.transition(.fail(error.userMessage)); records.removeValue(forKey: id)
            updateFeedback(.message(error.localizedDescription), for: id)
            notice(error.userMessage); log("dictation_failed", ["error_code": error.code])
        case .error(let error):
            if connection != .ready || error.isFatalConnection {
                connectionError = error.localizedDescription
                if keyCheck != .passed, keyCheck != .waitingForKeychain { keyCheck = .failed(error.localizedDescription) }
            }
            updateFeedback(.message(error.localizedDescription))
            notice(error.userMessage); log("server_error", ["error_code": error.code])
        }
    }
    private func drainInsertions() {
        guard insertionTask == nil else { return }
        insertionTask = Task {
            while !insertionQueue.isEmpty {
                var result = insertionQueue.removeFirst()
                defer { liveTyping.release(result.id) }
                let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let entry = HistoryEntry(id: result.id, timestamp: Date(), text: text)
                if !text.isEmpty {
                    records[result.id]?.state.transition(.completed(isOldest: true))
                    lastTranscript = entry
                    if settings.historyEnabled { history.insert(entry, at: 0); history = Array(history.prefix(50)); persistHistory() }
                }
                let delivery = await liveTyping.finish(result.id, final: text, trailingSpace: settings.trailingSpace)
                guard !isShuttingDown else { break }
                if text.isEmpty {
                    records[result.id]?.state.transition(.noSpeech); records.removeValue(forKey: result.id)
                    updateFeedback(.message("No speech"), for: result.id)
                    notice("No speech", kind: .information); logTiming(result.timing); continue
                }
                let releasedAt = result.timing.up, insertedID = result.id
                let posted: @MainActor (TimeInterval) -> Void = { [self] posted in
                    if self.noticeKind == .information { self.temporaryMessage = nil }
                    self.postedInsertions.insert(insertedID)
                    if let up = releasedAt { self.lastLatency = (posted - up) * 1000 }
                    self.updateFeedback(.inserted(releasedAt.map { (posted - $0) * 1000 }), for: insertedID)
                }
                let outcome: InsertionOutcome
                switch delivery {
                case .paste:
                    outcome = await inserter.insert(text, trailingSpace: settings.trailingSpace, posted: posted)
                case .inserted(let at):
                    posted(at); outcome = .inserted(at: at, clipboardRestored: false) // clipboard was never touched
                case .copied:
                    do { try SystemClipboard().write(text + (settings.trailingSpace ? " " : "")); outcome = .copied("Copied") }
                    catch { outcome = .clipboardUnavailable(error.localizedDescription) }
                }
                switch outcome {
                case .inserted(let at, _):
                    result.timing.inserted = at
                    if !hasSuccessfulDictation {
                        settingsStore.markSuccessfulDictation(); hasSuccessfulDictation = true
                    }
                case .copied(let message):
                    recovery.insert(entry, at: 0)
                    updateFeedback(.message(message), for: result.id)
                    notice(message, kind: .copied)
                case .clipboardUnavailable(let message):
                    recovery.insert(entry, at: 0)
                    updateFeedback(.message(message), for: result.id)
                    notice(message)
                case .empty: updateFeedback(.message("No speech"), for: result.id); notice("No speech", kind: .information)
                }
                records[result.id]?.state.transition(.inserted); records.removeValue(forKey: result.id); postedInsertions.remove(result.id)
                logTiming(result.timing)
                if settings.debugTranscripts { log("transcript", ["text": text]) }
            }
            insertionTask = nil
        }
    }
    private func updateFeedback(_ feedback: DictationFeedback, for id: UUID? = nil) {
        if id == nil || id == feedbackID { dictationFeedback = feedback }
    }
    private func startPreview(_ id: UUID) {
        guard let record = records[id] else { return }
        guard settings.livePreview else { return }
        let preview = LivePreviewSession(key: previewKey, language: record.transcription.language)
        previews[id] = preview
        previewTasks[id] = Task { [weak self, events = preview.events] in
            for await event in events {
                guard let self else { return }
                switch event {
                case .delta(let text):
                    guard self.settings.livePreview, let record = self.records[id], record.state != .idle,
                          record.acceptsPreview, !self.postedInsertions.contains(id) else { continue }
                    self.liveTyping.append(text, to: id)
                case .unavailable(let error):
                    self.liveTyping.stopLive(id, reason: error.code)
                    self.log("preview_unavailable", ["dictation_id": id.uuidString, "error_code": error.code, "error_type": error.type])
                case .closed(let reason): self.log("preview_closed", ["dictation_id": id.uuidString, "reason": reason])
                case .log(let type, var fields): fields["dictation_id"] = id.uuidString; self.log(type, fields)
                }
            }
            self?.previews.removeValue(forKey: id)
            self?.previewTasks.removeValue(forKey: id)
        }
    }
    private func cancelPreview(_ id: UUID, reason: String) {
        previews[id]?.cancel(); records[id]?.acceptsPreview = false
        liveTyping.stopLive(id, reason: reason)
    }
    func clearHistory() { history = []; persistHistory() }
    private func persistHistory() {
        let entries = history, enabled = settings.historyEnabled, previous = historyWrite
        historyWrite = Task {
            await previous?.value
            do { try await historyStore.save(entries, enabled: enabled) }
            catch { notice(error.localizedDescription) }
        }
    }
    func setLaunchAtLogin(_ enabled: Bool) {
        do { try LaunchAtLogin.setEnabled(enabled); launchAtLogin = LaunchAtLogin.enabled }
        catch { notice(error.localizedDescription) }
    }
    func copy(_ text: String) {
        do { try SystemClipboard().write(text); notice("Copied to clipboard.", kind: .copied) }
        catch { notice(error.localizedDescription) }
    }
    func notice(_ message: String, kind: NoticeKind = .error) {
        noticeKind = kind; temporaryMessage = message; lastMessage = message
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { temporaryMessage = nil }
        }
    }
    private func logTiming(_ timing: DictationTiming) { log("latency", timing.measurements.mapValues { String(format: "%.1f", $0) }) }
    private func log(_ event: String, _ fields: [String: String] = [:]) {
        logger.write(event, fields: fields, debugTranscripts: settings.debugTranscripts)
    }

    func prepareToQuit() async {
        shutdown()
        await historyWrite?.value
        await logger.flush()
        await client.stop()
    }
    func shutdown() {
        // A pending Keychain prompt is not part of shutdown. A late result is
        // ignored and can never restart the socket after Quit has begun.
        isShuttingDown = true
        hotkey.stop(); capture.shutdown(); limitTask?.cancel()
        liveTyping.shutdown()
        for preview in previews.values { preview.close() }
        previewKey = ""
        audioTask?.cancel(); clientTask?.cancel(); noticeTask?.cancel()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
    }
}
