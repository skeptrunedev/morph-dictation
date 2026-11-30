import AppKit
import SwiftUI

/// Draw the last two wrapped lines, rather than truncating the end of a growing
/// SwiftUI Text. This view never edits text, handles input, or becomes first responder.
struct LivePreviewText: NSViewRepresentable {
    let text: String
    var color: NSColor = .labelColor
    let didDraw: () -> Void
    func makeNSView(context: Context) -> PreviewLinesView { PreviewLinesView(frame: .zero) }
    func updateNSView(_ view: PreviewLinesView, context: Context) {
        view.update(text: text, color: color, didDraw: didDraw)
    }
}

final class PreviewLinesView: NSView {
    private let storage = NSTextStorage()
    private let textLayout = NSLayoutManager()
    private let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    private var textColor: NSColor = .labelColor
    private var didDraw: (() -> Void)?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override init(frame frameRect: NSRect) { super.init(frame: frameRect); configure() }
    required init?(coder: NSCoder) { super.init(coder: coder); configure() }
    private func configure() {
        storage.addLayoutManager(textLayout); textLayout.addTextContainer(container)
        container.lineFragmentPadding = 0; container.lineBreakMode = .byWordWrapping
        setAccessibilityElement(true); setAccessibilityRole(.staticText)
        setAccessibilityLabel("Live preview")
    }
    func update(text: String, color: NSColor, didDraw: @escaping () -> Void) {
        self.didDraw = didDraw
        // Bound display layout work even for an hour of speech. The coordinator
        // retains the complete append-only preview; only its visible tail is laid out.
        let tail = String(text.suffix(1000)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard tail != storage.string || !textColor.isEqual(color) else { return }
        textColor = color
        let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byWordWrapping
        storage.setAttributedString(NSAttributedString(string: tail, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: color, .paragraphStyle: paragraph
        ]))
        setAccessibilityValue(tail); needsDisplay = true
    }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, !storage.string.isEmpty else { return }
        container.containerSize = NSSize(width: bounds.width, height: CGFloat.greatestFiniteMagnitude)
        textLayout.ensureLayout(for: container)
        var lines: [(NSRange, NSRect)] = []
        textLayout.enumerateLineFragments(forGlyphRange: textLayout.glyphRange(for: container)) { rect, _, _, range, _ in
            lines.append((range, rect))
            if lines.count > 2 { lines.removeFirst() }
        }
        guard let first = lines.first, let last = lines.last else { return }
        textLayout.drawGlyphs(forGlyphRange: NSUnionRange(first.0, last.0), at: NSPoint(x: 0, y: -first.1.minY))
        if window?.isVisible == true, !isHiddenOrHasHiddenAncestor { didDraw?() }
    }
}
