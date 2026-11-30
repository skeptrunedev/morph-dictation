import AppKit
import Carbon
import DictationCore

public enum HotkeyStartResult { case running, accessibilityRequired, tapFailed }

@MainActor public final class GlobalHotkey {
    public var onAction: ((HotkeyGesture.Action, TimeInterval) -> Void)?
    public var onSecureInput: ((Bool) -> Void)?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var timer: Timer?
    private var gesture = HotkeyGesture()
    private var hotkey: Hotkey = .rightOption
    private var secureInput = false
    public init() {}
    public var isRunning: Bool { tap != nil }
    public func configure(key: Hotkey, mode: HotkeyMode) {
        for action in gesture.escape() { onAction?(action, ProcessInfo.processInfo.systemUptime) }
        hotkey = key; gesture = HotkeyGesture(mode: mode)
    }
    public func start() -> HotkeyStartResult {
        guard tap == nil else { return .running }
        guard AXIsProcessTrusted() else { return .accessibilityRequired }
        // Accessibility can be sufficient on this OS. Only an actual failed
        // tap creation is evidence that we should offer Input Monitoring.
        let mask = (CGEventMask(1) << CGEventType.flagsChanged.rawValue) | (CGEventMask(1) << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let instance = Unmanaged<GlobalHotkey>.fromOpaque(context).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                // Callback and tap lifecycle both live on the main run loop.
                MainActor.assumeIsolated { if let tap = instance.tap { CGEvent.tapEnable(tap: tap, enable: true) } }
            } else {
                let key = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                let flags = event.flags.rawValue
                let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                let time = ProcessInfo.processInfo.systemUptime
                DispatchQueue.main.async { instance.receive(type: type, key: key, flags: flags, repeated: repeated, at: time) }
            }
            return Unmanaged.passUnretained(event) // Listen only: never swallow or modify an event.
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                        eventsOfInterest: mask, callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return .tapFailed }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return .tapFailed
        }
        self.tap = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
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
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil; source = nil
    }
    private func pollSecureInput() {
        let enabled = IsSecureEventInputEnabled()
        if enabled != secureInput {
            secureInput = enabled
            // Avoid a stuck recording if key-up disappears into a secure field.
            if enabled { for action in gesture.escape() { onAction?(action, ProcessInfo.processInfo.systemUptime) } }
            onSecureInput?(enabled)
        }
    }
    private func receive(type: CGEventType, key: UInt16, flags: UInt64, repeated: Bool, at time: TimeInterval) {
        guard !secureInput else { return }
        let actions: [HotkeyGesture.Action]
        if type == .keyDown, key == 53, !repeated { actions = gesture.escape() }
        else if type == .flagsChanged, key == hotkey.rawValue {
            actions = HotkeyGesture.isDown(key: hotkey, flags: flags) ? gesture.down(at: time, isRepeat: repeated) : gesture.up(at: time)
        } else { return }
        for action in actions { onAction?(action, time) }
    }
}
