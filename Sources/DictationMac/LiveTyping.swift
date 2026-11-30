import AppKit
import ApplicationServices
import Carbon
import DictationCore

public enum LiveTypingFinal {
    case paste
    case inserted(TimeInterval)
    case copied
}

private struct TextPosition: Equatable {
    let text: String
    let range: NSRange
}

/// Read-only ownership checks. Editing always uses tagged keyboard events,
/// including in our own NSTextView; AX never sets a value or moves the caret.
@MainActor private final class TypingTarget {
    let pid: pid_t
    let element: AXUIElement?
    weak var native: NSTextView?
    let initial: TextPosition
    private let prefix: String
    private let suffix: String

    init() async throws {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              let app = NSWorkspace.shared.frontmostApplication else { throw Self.failure("permission_or_secure_input") }
        pid = app.processIdentifier
        if pid == ProcessInfo.processInfo.processIdentifier {
            guard let view = NSApp.keyWindow?.firstResponder as? NSTextView, view.isEditable else { throw Self.failure("not_an_editable_input") }
            native = view; element = nil
            initial = TextPosition(text: view.string, range: view.selectedRange())
        } else {
            let processID = pid
            let result = await Self.readAX { Result { try Self.editableFocus(processID) } }
            let (focused, position) = try result.get()
            element = focused; initial = position
        }
        guard initial.range.length == 0, let range = Range(initial.range, in: initial.text) else { throw Self.failure("selection_not_a_caret") }
        prefix = String(initial.text[..<range.lowerBound]); suffix = String(initial.text[range.upperBound...])
    }
    func matchesFocus() async -> Bool {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        if let native { return native.window?.isKeyWindow == true && NSApp.keyWindow?.firstResponder === native && native.isEditable }
        guard let element else { return false }
        let processID = pid
        let same = await Self.readAX {
            guard let focused = Self.focused(processID) else { return false }
            return CFEqual(element, focused)
        }
        return same && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && AXIsProcessTrusted() && !IsSecureEventInputEnabled()
    }
    func position() async -> TextPosition? {
        if let native { return TextPosition(text: native.string, range: native.selectedRange()) }
        let element = element
        return await Self.readAX { element.flatMap(Self.position) }
    }
    func expected(_ owned: String) -> TextPosition? {
        // Don't let an initial combining mark/ZWJ attach to someone else's
        // Character, or let a suffix join ours: Delete could then erase theirs.
        guard (prefix + owned).count == prefix.count + owned.count,
              (owned + suffix).count == owned.count + suffix.count else { return nil }
        return TextPosition(text: prefix + owned + suffix, range: NSRange(location: prefix.utf16.count + owned.utf16.count, length: 0))
    }
    // AX IPC can wait for a hung application. Never run it on the UI/audio
    // coordinator's executor; even the 50 ms per-call deadline adds up there.
    private nonisolated static let axQueue = DispatchQueue(label: "com.morph.dictation.live-typing-ax", qos: .userInitiated)
    private nonisolated static func readAX<T>(_ operation: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            axQueue.async { continuation.resume(returning: operation()) }
        }
    }
    private nonisolated static func editableFocus(_ pid: pid_t) throws -> (AXUIElement, TextPosition) {
        guard let focused = focused(pid) else { throw failure("focus_unavailable") }
        let role = attribute(focused, kAXRoleAttribute) as? String
        let editable = attribute(focused, kAXIsEditableAttribute) as? Bool
        guard editable != false,
              editable == true || [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role ?? ""),
              (attribute(focused, kAXSubroleAttribute) as? String) != kAXSecureTextFieldSubrole,
              let position = position(focused) else { throw failure("unverifiable_text_input") }
        return (focused, position)
    }
    private nonisolated static func focused(_ pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        guard let value = attribute(app, kAXFocusedUIElementAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeBitCast(value, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(element, 0.05)
        return element
    }
    private nonisolated static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    private nonisolated static func position(_ element: AXUIElement) -> TextPosition? {
        guard let text = attribute(element, kAXValueAttribute) as? String,
              let value = attribute(element, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let selection = unsafeBitCast(value, to: AXValue.self)
        var range = CFRange()
        guard AXValueGetType(selection) == .cfRange, AXValueGetValue(selection, .cfRange, &range), range.location >= 0, range.length >= 0,
              range.location <= text.utf16.count, range.length <= text.utf16.count - range.location else { return nil }
        return TextPosition(text: text, range: NSRange(location: range.location, length: range.length))
    }
    nonisolated static func failure(_ reason: String) -> DictationError { .local(reason, code: reason) }
}

/// Only the oldest turn may edit. It keeps the lane until final delivery (also
/// the fallback paste's clipboard restoration) finishes. Capture/network I/O
/// never wait for this worker. A stopped turn can never resume live typing.
@MainActor public final class LiveTyping {
    public var log: ((String, [String: String]) -> Void)?
    private enum Phase { case collecting, sealed, final(String, Bool), canceled(String), delivered }
    private final class Turn {
        let id: UUID, down: TimeInterval
        var phase = Phase.collecting
        var pending = "", typed = ""
        var target: TypingTarget?
        var skipReason: String?
        var interrupted: String?
        var hasPosted = false
        var firstReported = false
        var continuation: CheckedContinuation<LiveTypingFinal, Never>?
        init(id: UUID, down: TimeInterval, enabled: Bool) { self.id = id; self.down = down; skipReason = enabled ? nil : "off" }
    }
    private var turns: [UUID: Turn] = [:]
    private var order: [UUID] = []
    private var worker: Task<Void, Never>?
    private var activationObserver: NSObjectProtocol?
    private var nativeObservers: [NSObjectProtocol] = []
    private var focusObserver: AXObserver?
    private var stopped = false
    public init() {}
    public func begin(_ id: UUID, down: TimeInterval, enabled: Bool) {
        guard !stopped else { return }
        turns[id] = Turn(id: id, down: down, enabled: enabled); order.append(id)
    }
    public func append(_ delta: String, to id: UUID) {
        guard let turn = turns[id], case .collecting = turn.phase, turn.skipReason == nil, turn.interrupted == nil else { return }
        turn.pending += delta; pump()
    }
    public func stopLive(_ id: UUID, reason: String) {
        guard let turn = turns[id] else { return }
        turn.skipReason = reason; turn.pending = "" // retain ownership of text already posted
    }
    public func seal(_ id: UUID) {
        guard let turn = turns[id], case .collecting = turn.phase else { return }
        turn.phase = .sealed; turn.pending = "" // final wins immediately, including queued deltas
    }
    public func finish(_ id: UUID, final: String, trailingSpace: Bool) async -> LiveTypingFinal {
        guard let turn = turns[id], !stopped else { return .paste }
        return await withCheckedContinuation { continuation in
            turn.phase = .final(final, trailingSpace); turn.pending = ""; turn.continuation = continuation; pump()
        }
    }
    public func cancel(_ id: UUID, reason: String) {
        guard let turn = turns[id] else { return }
        turn.phase = .canceled(reason); turn.pending = ""; pump()
    }
    public func release(_ id: UUID) {
        if order.first == id { removeWatch() }
        turns.removeValue(forKey: id); order.removeAll { $0 == id }; pump()
    }
    public func interrupt(reason: String, except excluded: UUID? = nil) {
        guard let id = order.first, id != excluded, let turn = turns[id], turn.hasPosted else { return }
        turn.interrupted = turn.interrupted ?? reason; turn.pending = ""
    }
    public func shutdown() {
        stopped = true; worker?.cancel(); removeWatch()
        for turn in turns.values {
            timing(turn, reason: "shutdown")
            if case .delivered = turn.phase {} else { emit("live_swap", turn, ["result": "none", "reason": "shutdown"]) }
            turn.continuation?.resume(returning: .copied); turn.continuation = nil
        }
        turns.removeAll(); order.removeAll()
    }
    private func pump() {
        guard worker == nil, !stopped else { return }
        worker = Task {
            while !Task.isCancelled, let id = order.first, let turn = turns[id] {
                switch turn.phase {
                case .delivered, .sealed: worker = nil; return
                case .canceled(let reason):
                    await reconcile(turn, final: "", trailingSpace: false, cancelReason: reason)
                    guard !stopped, order.first == id else { worker = nil; return }
                    timing(turn, reason: reason)
                    turn.continuation?.resume(returning: .copied); turn.continuation = nil
                    removeWatch(); turns.removeValue(forKey: id); order.removeFirst()
                case .final(let text, let trailing):
                    let result = await reconcile(turn, final: text, trailingSpace: trailing)
                    guard !stopped else { worker = nil; return }
                    turn.phase = .delivered; timing(turn, reason: turn.skipReason ?? turn.interrupted ?? "no_live_text")
                    turn.continuation?.resume(returning: result); turn.continuation = nil
                case .collecting:
                    guard !turn.pending.isEmpty, turn.skipReason == nil, turn.interrupted == nil else { worker = nil; return }
                    let delta = turn.pending; turn.pending = ""
                    do {
                        if turn.target == nil {
                            let target = try await TypingTarget()
                            guard !stopped, !Task.isCancelled else { worker = nil; return }
                            guard case .collecting = turn.phase, turn.skipReason == nil else { continue }
                            try watch(target)
                            turn.target = target
                        }
                        // Validate every chunk before posting the first one.
                        let chunks = try UnicodeTyping.chunks(delta)
                        let events = try chunks.map(PostedKeyboardEvent.text)
                        for (chunk, batch) in zip(chunks, events) {
                            guard case .collecting = turn.phase, turn.skipReason == nil else { break }
                            guard await type(chunk, events: batch, turn: turn, liveDelta: true) else { break }
                        }
                    } catch { turn.skipReason = (error as? DictationError)?.code ?? "live_typing_unavailable"; turn.pending = "" }
                }
            }
            worker = nil
        }
    }
    private func valid(_ turn: Turn) async -> Bool {
        guard !stopped, !Task.isCancelled, turn.interrupted == nil, let target = turn.target else { return false }
        guard await target.matchesFocus() else { turn.interrupted = turn.interrupted ?? "focus_or_permission_changed"; return false }
        guard let expected = target.expected(turn.typed), await target.position() == expected else { turn.interrupted = turn.interrupted ?? "text_or_caret_changed"; return false }
        return !stopped && !Task.isCancelled && turn.interrupted == nil
    }
    private func type(_ text: String, events: [CGEvent], turn: Turn, liveDelta: Bool = false) async -> Bool {
        guard await valid(turn), let target = turn.target, let previous = target.expected(turn.typed),
              let expected = target.expected(turn.typed + text) else {
            turn.skipReason = turn.skipReason ?? "unverifiable_character_boundary"; return false
        }
        // An AX read yields the main actor. The final/cancel/disable can arrive
        // during it, and must win before this delta posts any keyboard event.
        if liveDelta {
            guard case .collecting = turn.phase, turn.skipReason == nil else { return false }
        }
        turn.typed += text
        turn.hasPosted = true
        for event in events { event.post(tap: .cghidEventTap) }
        guard await confirm(turn, previous: previous, expected: expected) else { return false }
        if !turn.firstReported {
            turn.firstReported = true
            emit("live_typing_latency", turn, ["down_to_first_live_typed_ms": String(format: "%.1f", (ProcessInfo.processInfo.systemUptime - turn.down) * 1000)])
        }
        return true
    }
    /// CGEvent posting has no delivery acknowledgement. Wait only for the
    /// target's value/caret to reflect the event, never guess that Delete is safe.
    private func confirm(_ turn: Turn, previous: TextPosition, expected: TextPosition) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.5
        await Task.yield()
        while !stopped, !Task.isCancelled, turn.interrupted == nil, let target = turn.target {
            guard await target.matchesFocus() else { turn.interrupted = turn.interrupted ?? "focus_or_permission_changed"; return false }
            let current = await target.position()
            guard !stopped, !Task.isCancelled, turn.interrupted == nil else { return false }
            if current == expected { return true }
            guard current == previous else { turn.interrupted = turn.interrupted ?? "text_or_caret_changed"; return false }
            guard ProcessInfo.processInfo.systemUptime < deadline else { turn.interrupted = turn.interrupted ?? "typing_not_acknowledged"; return false }
            do { try await Task.sleep(nanoseconds: 10_000_000) } catch { return false }
        }
        return false
    }
    @discardableResult private func reconcile(_ turn: Turn, final: String, trailingSpace: Bool, cancelReason: String? = nil) async -> LiveTypingFinal {
        guard !turn.typed.isEmpty else {
            emit("live_swap", turn, ["result": "none", "reason": cancelReason ?? turn.skipReason ?? turn.interrupted ?? "no_live_text"])
            return .paste
        }
        let swap = LiveTextSwap(live: turn.typed, final: final, trailingSpace: trailingSpace)
        var deleted = 0, typed = 0
        var result = "copied"
        defer {
            emit("live_swap", turn, ["kept": String(swap.kept), "deleted": String(deleted), "typed": String(typed),
                "result": result, "reason": turn.interrupted ?? turn.skipReason ?? cancelReason ?? "final"])
        }
        guard await valid(turn) else { return .copied }
        do {
            let chunks = try UnicodeTyping.chunks(swap.replacement)
            let replacementEvents = try chunks.map(PostedKeyboardEvent.text)
            // Allocate one pair at a time, so a long dictation whose prefix
            // changed does not allocate thousands of CGEvents on the UI thread.
            for _ in 0..<swap.deleted {
                let events = try PostedKeyboardEvent.delete()
                guard await valid(turn), let target = turn.target, let previous = target.expected(turn.typed) else { return .copied }
                let remaining = String(turn.typed.dropLast())
                guard let expected = target.expected(remaining) else { turn.interrupted = turn.interrupted ?? "unverifiable_character_boundary"; return .copied }
                turn.typed = remaining
                for event in events { event.post(tap: .cghidEventTap) }
                deleted += 1
                guard await confirm(turn, previous: previous, expected: expected) else { return .copied }
            }
            for (chunk, events) in zip(chunks, replacementEvents) {
                guard await type(chunk, events: events, turn: turn) else { return .copied }
                typed += chunk.count
            }
            result = cancelReason == nil ? "applied" : "canceled"
            return .inserted(ProcessInfo.processInfo.systemUptime)
        } catch { turn.skipReason = (error as? DictationError)?.code ?? "live_typing_unavailable"; return .copied }
    }
    private func timing(_ turn: Turn, reason: String) {
        guard !turn.firstReported else { return }
        turn.firstReported = true; emit("live_typing_latency", turn, ["result": reason])
    }
    private func emit(_ event: String, _ turn: Turn, _ fields: [String: String]) {
        var fields = fields; fields["dictation_id"] = turn.id.uuidString; log?(event, fields)
    }
    private func watch(_ target: TypingTarget) throws {
        removeWatch()
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] notification in
            let activated = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                // Use the notification's process, so away-and-back changes
                // still stop a turn even if both notifications were queued.
                if let activated, activated != target.pid { self?.interrupt(reason: "focus_changed") }
                else { self?.checkFocus() }
            }
        }
        if let native = target.native {
            nativeObservers.append(NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: native.window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkFocus() }
            })
            nativeObservers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: native.window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.interrupt(reason: "focus_changed") }
            })
            nativeObservers.append(NotificationCenter.default.addObserver(forName: NSText.didEndEditingNotification, object: native, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.interrupt(reason: "focus_changed") }
            })
        } else {
            var observer: AXObserver?
            let status = AXObserverCreate(target.pid, { _, _, _, context in
                guard let context else { return }
                MainActor.assumeIsolated { Unmanaged<LiveTyping>.fromOpaque(context).takeUnretainedValue().interrupt(reason: "focus_changed") }
            }, &observer)
            guard status == .success, let observer else { removeWatch(); throw TypingTarget.failure("focus_monitor_unavailable") }
            let app = AXUIElementCreateApplication(target.pid)
            AXUIElementSetMessagingTimeout(app, 0.05)
            guard AXObserverAddNotification(observer, app, kAXFocusedUIElementChangedNotification as CFString, Unmanaged.passUnretained(self).toOpaque()) == .success else {
                removeWatch(); throw TypingTarget.failure("focus_monitor_unavailable")
            }
            focusObserver = observer
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }
    private func checkFocus() {
        guard let id = order.first, let target = turns[id]?.target else { return }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != target.pid {
            interrupt(reason: "focus_changed"); return
        }
        Task { [weak self] in
            let matches = await target.matchesFocus()
            guard let self, self.order.first == id else { return }
            if !matches { self.interrupt(reason: "focus_changed") }
        }
    }
    private func removeWatch() {
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        for observer in nativeObservers { NotificationCenter.default.removeObserver(observer) }
        if let focusObserver { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(focusObserver), .commonModes) }
        activationObserver = nil; nativeObservers = []; focusObserver = nil
    }
}
