import AppKit
import Carbon
import DictationCore

public enum PostedKeyboardEvent {
    // Shared by Unicode, Delete, and fallback Cmd+V, in both local/global monitors.
    public static let tag: Int64 = 0x4D4F525048445443
    public static func isOurs(_ event: NSEvent) -> Bool {
        event.cgEvent?.getIntegerValueField(.eventSourceUserData) == tag
    }
    public static func mark(_ event: CGEvent) { event.setIntegerValueField(.eventSourceUserData, value: tag) }
    static func text(_ text: String) throws -> [CGEvent] {
        try UnicodeTyping.chunks(text).flatMap { chunk in
            let events = try pair(key: 0)
            let units = Array(chunk.utf16)
            for event in events {
                units.withUnsafeBufferPointer { buffer in
                    if let base = buffer.baseAddress { event.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: base) }
                }
            }
            return events
        }
    }
    static func delete() throws -> [CGEvent] { try pair(key: CGKeyCode(kVK_Delete)) }
    private static func pair(key: CGKeyCode) throws -> [CGEvent] {
        // Private source state plus explicit empty flags isolates Unicode/Delete
        // from the physically held Option/Fn hotkey and other modifier state.
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else {
            throw DictationError.local("Could not create live typing events.", code: "live_event_creation_failed")
        }
        for event in [down, up] { event.flags = []; mark(event) }
        return [down, up]
    }
}
