import AppKit
import Carbon
import DictationCore

public enum HotkeyStartResult { case running, accessibilityRequired, monitorFailed }

@MainActor public final class GlobalHotkey {
    public var onAction: ((HotkeyGesture.Action, TimeInterval) -> Void)?
    public var onSecureInput: ((Bool) -> Void)?
    public var onUserInput: ((String) -> Void)?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var timer: Timer?
    private var gesture = HotkeyGesture()
    private var hotkey: Hotkey = .rightOption
    private var secureInput = false
    public init() {}
    public var isRunning: Bool { globalMonitor != nil && localMonitor != nil }
    public func configure(key: Hotkey, mode: HotkeyMode) {
        for action in gesture.escape() { onAction?(action, ProcessInfo.processInfo.systemUptime) }
        hotkey = key; gesture = HotkeyGesture(mode: mode)
    }
    public func start() -> HotkeyStartResult {
        guard !isRunning else { return .running }
        guard AXIsProcessTrusted() else { return .accessibilityRequired }
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        // Global monitors exclude this app; the local monitor covers setup and
        // Settings. AppKit delivers both on the main thread. Never swallow keys.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.receive(event) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.receive(event) }
            return event
        }
        guard isRunning else { stop(); return .monitorFailed }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollSecureInput() }
        }
        pollSecureInput()
        return .running
    }
    public func resetGesture() { gesture.reset() }
    public func stop() {
        for action in gesture.escape() { onAction?(action, ProcessInfo.processInfo.systemUptime) }
        timer?.invalidate(); timer = nil
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil; localMonitor = nil
    }
    private func pollSecureInput() {
        let enabled = IsSecureEventInputEnabled()
        if enabled != secureInput {
            secureInput = enabled
            if enabled { onUserInput?("secure_input") }
            // Secure Input can hide the upcoming hotkey-up. End capture now,
            // retaining the final transcript for delivery/recovery instead of
            // clearing a turn whose live text may already be in the old input.
            if enabled { for _ in gesture.escape() { onAction?(.finish, ProcessInfo.processInfo.systemUptime) } }
            onSecureInput?(enabled)
        }
    }
    private func receive(_ event: NSEvent) {
        guard !PostedKeyboardEvent.isOurs(event) else { return }
        guard !secureInput else { return }
        if event.type == .keyDown, event.keyCode == hotkey.rawValue { return }
        if event.type == .keyDown, event.isARepeat {
            if event.keyCode != 53 { onUserInput?("user_key") }
            return
        }
        let time = event.timestamp
        let actions: [HotkeyGesture.Action]
        if event.type == .keyDown, event.keyCode == 53 {
            actions = gesture.escape() // Only an active gesture produces cancel.
            onUserInput?(actions.isEmpty ? "user_key" : "escape_cancel")
        } else if event.type == .flagsChanged, event.keyCode == hotkey.rawValue {
            // Only code 61 drives Right Option; Left Option (58) is ignored.
            let down = hotkey == .rightOption ? event.modifierFlags.contains(.option) : event.modifierFlags.contains(.function)
            actions = down ? gesture.down(at: time) : gesture.up(at: time)
        } else {
            onUserInput?(event.type == .keyDown || event.type == .flagsChanged ? "user_key" : "user_pointer")
            return
        }
        for action in actions { onAction?(action, time) }
    }
}
