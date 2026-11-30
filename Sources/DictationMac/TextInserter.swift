import AppKit
import ApplicationServices
import Carbon
import DictationCore

public struct ClipboardSnapshot: Equatable, Sendable {
    public let items: [[String: Data]]
    public init(items: [[String: Data]]) { self.items = items }
}
@MainActor public protocol ClipboardAccess: AnyObject {
    var changeCount: Int { get }
    func snapshot() throws -> ClipboardSnapshot
    func write(_ text: String) throws
    func restore(_ snapshot: ClipboardSnapshot) throws
}
@MainActor public protocol PastePosting: AnyObject { func postPaste() -> Bool }

@MainActor public final class SystemClipboard: ClipboardAccess {
    private let board: NSPasteboard
    public init(board: NSPasteboard = .general) { self.board = board }
    public var changeCount: Int { board.changeCount }
    public func snapshot() throws -> ClipboardSnapshot {
        let version = board.changeCount
        var items: [[String: Data]] = []
        for item in board.pasteboardItems ?? [] {
            var types: [String: Data] = [:]
            for type in item.types {
                guard let data = item.data(forType: type) else { throw DictationError.local("The current clipboard has an unavailable format. The transcript was copied for manual pasting.", code: "clipboard_snapshot_failed") }
                types[type.rawValue] = data
            }
            items.append(types)
        }
        guard board.changeCount == version else { throw DictationError.local("The clipboard changed while it was being saved. The transcript was copied for manual pasting.", code: "clipboard_changed_during_snapshot") }
        return ClipboardSnapshot(items: items)
    }
    public func write(_ text: String) throws {
        let item = NSPasteboardItem(); item.setString(text, forType: .string)
        board.clearContents()
        guard board.writeObjects([item]) else { throw DictationError.local("The clipboard is unavailable. Your transcript is retained for recovery.", code: "clipboard_write_failed") }
    }
    public func restore(_ snapshot: ClipboardSnapshot) throws {
        let items = snapshot.items.map { types -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: NSPasteboard.PasteboardType(type)) }
            return item
        }
        board.clearContents()
        if !items.isEmpty, !board.writeObjects(items) { throw DictationError.local("The original clipboard could not be restored. Your transcript is retained for recovery.", code: "clipboard_restore_failed") }
    }
}
@MainActor public final class SystemPastePoster: PastePosting {
    public init() {}
    public func postPaste() -> Bool {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication != nil,
              let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else { return false }
        down.flags = .maskCommand; up.flags = .maskCommand
        down.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap)
        return true
    }
}
public enum InsertionOutcome: Equatable, Sendable {
    case empty
    case inserted(at: TimeInterval, clipboardRestored: Bool)
    case copied(String)
    case clipboardUnavailable(String)
}
@MainActor public final class TextInserter {
    private let clipboard: ClipboardAccess
    private let poster: PastePosting
    private let wait: @MainActor () async -> Void
    private struct Pending {
        let text: String
        let trailingSpace: Bool
        let posted: @MainActor (TimeInterval) -> Void
        let continuation: CheckedContinuation<InsertionOutcome, Never>
    }
    private var pending: [Pending] = []
    private var worker: Task<Void, Never>?
    public init(clipboard: ClipboardAccess, poster: PastePosting, wait: @escaping @MainActor () async -> Void = { try? await Task.sleep(nanoseconds: 250_000_000) }) {
        self.clipboard = clipboard; self.poster = poster; self.wait = wait
    }
    public func insert(_ text: String, trailingSpace: Bool, posted: @escaping @MainActor (TimeInterval) -> Void = { _ in }) async -> InsertionOutcome {
        await withCheckedContinuation { continuation in
            pending.append(Pending(text: text, trailingSpace: trailingSpace, posted: posted, continuation: continuation))
            if worker == nil {
                worker = Task {
                    while !pending.isEmpty {
                        let request = pending.removeFirst()
                        let outcome = await perform(request)
                        request.continuation.resume(returning: outcome)
                    }
                    worker = nil
                }
            }
        }
    }
    private func perform(_ request: Pending) async -> InsertionOutcome {
        let trimmed = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        let text = trimmed + (request.trailingSpace ? " " : "")
        let snapshot: ClipboardSnapshot
        do { snapshot = try clipboard.snapshot() }
        catch {
            do { try clipboard.write(text); return .copied("Copied. Press Cmd+V to paste. \(error.localizedDescription)") }
            catch { return .clipboardUnavailable(error.localizedDescription) }
        }
        do { try clipboard.write(text) } catch { return .clipboardUnavailable(error.localizedDescription) }
        let version = clipboard.changeCount
        guard poster.postPaste() else { return .copied("Copied. Press Cmd+V to paste.") }
        let postedAt = ProcessInfo.processInfo.systemUptime
        request.posted(postedAt)
        await wait()
        guard clipboard.changeCount == version else { return .inserted(at: postedAt, clipboardRestored: false) }
        do { try clipboard.restore(snapshot); return .inserted(at: postedAt, clipboardRestored: true) }
        catch {
            // Restoration may have cleared the board. Keep the transcript available.
            do { try clipboard.write(text); return .copied("Text pasted, but clipboard restoration failed. The transcript is on the clipboard.") }
            catch { return .clipboardUnavailable(error.localizedDescription) }
        }
    }
}
