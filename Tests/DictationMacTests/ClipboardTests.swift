import Foundation
import Testing
@testable import DictationMac

@MainActor private final class FakeClipboard: ClipboardAccess {
    var changeCount = 0
    var items: [[String: Data]] = [["public.utf8-plain-text": Data("original".utf8), "public.rtf": Data([1, 2, 3])], ["public.png": Data([4, 5, 6])]]
    var writes: [String] = []
    func snapshot() throws -> ClipboardSnapshot { ClipboardSnapshot(items: items) }
    func write(_ text: String) throws { writes.append(text); items = [["public.utf8-plain-text": Data(text.utf8)]]; changeCount += 1 }
    func restore(_ snapshot: ClipboardSnapshot) throws { items = snapshot.items; changeCount += 1 }
}
@MainActor private final class FakePoster: PastePosting {
    var succeeds = true; var count = 0
    func postPaste() -> Bool { count += 1; return succeeds }
}
@Test @MainActor func clipboardRestoresEveryItemAndFormat() async {
    let board = FakeClipboard(), poster = FakePoster()
    let original = board.items
    let inserter = TextInserter(clipboard: board, poster: poster, wait: {})
    let result = await inserter.insert("  hello\n", trailingSpace: true)
    #expect(board.writes == ["hello "])
    #expect(board.items == original)
    #expect(poster.count == 1)
    if case .inserted(_, true) = result {} else { Issue.record("Expected clipboard restoration") }
}
@Test @MainActor func clipboardDoesNotClobberNewCopy() async {
    let board = FakeClipboard(), poster = FakePoster()
    let inserter = TextInserter(clipboard: board, poster: poster, wait: { try? board.write("new copy") })
    let result = await inserter.insert("hello", trailingSpace: false)
    #expect(board.items[0]["public.utf8-plain-text"] == Data("new copy".utf8))
    if case .inserted(_, false) = result {} else { Issue.record("Expected new clipboard content to survive") }
}
@Test @MainActor func failedPasteKeepsTranscriptAndEmptyDoesNothing() async {
    let board = FakeClipboard(), poster = FakePoster(); poster.succeeds = false
    let inserter = TextInserter(clipboard: board, poster: poster, wait: { Issue.record("Failed paste must not wait or restore") })
    let empty = await inserter.insert(" \n", trailingSpace: true)
    #expect(empty == .empty); #expect(board.writes.isEmpty)
    let result = await inserter.insert("hello", trailingSpace: false)
    #expect(result == .copied("Copied. Press Cmd+V to paste."))
    #expect(board.items[0]["public.utf8-plain-text"] == Data("hello".utf8))
}
@Test @MainActor func simultaneousInsertionsRestoreOriginal() async {
    let board = FakeClipboard(), poster = FakePoster(); let original = board.items
    let inserter = TextInserter(clipboard: board, poster: poster, wait: { await Task.yield() })
    async let first = inserter.insert("one", trailingSpace: false)
    await Task.yield()
    async let second = inserter.insert("two", trailingSpace: false)
    _ = await (first, second)
    #expect(board.writes.count == 2)
    #expect(board.items == original)
    #expect(poster.count == 2)
}
