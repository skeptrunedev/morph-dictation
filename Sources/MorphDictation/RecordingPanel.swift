import AppKit
import SwiftUI
import Combine
import DictationCore

final class PassivePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
@MainActor final class RecordingPanel {
    private let panel: PassivePanel
    private var observation: AnyCancellable?
    init(model: AppModel) {
        panel = PassivePanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 84), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false; panel.backgroundColor = .clear
        panel.hasShadow = false; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: PillView(model: model))
        observation = model.objectWillChange.sink { [weak self, weak model] _ in
            DispatchQueue.main.async { guard let model else { return }; self?.update(model.overlayState) }
        }
    }
    private func update(_ state: DictationState) {
        if state == .idle { panel.orderOut(nil); return }
        let point = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
        if let screen {
            panel.setFrameOrigin(NSPoint(x: screen.frame.midX - panel.frame.width / 2, y: screen.visibleFrame.minY + 32))
        }
        panel.orderFrontRegardless()
    }
}
private struct PillView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 12) {
            switch model.overlayState {
            case .recording:
                Image(systemName: "mic.fill").foregroundStyle(Color.mint)
                HStack(alignment: .center, spacing: 3) {
                    ForEach(0..<18) { index in
                        Capsule().fill(Color.mint.opacity(0.5 + Double(index % 3) * 0.2))
                            .frame(width: 3, height: max(4, min(28, model.level * 180 * (0.6 + Double(index % 5) / 5))))
                    }
                }.frame(height: 28).animation(.easeOut(duration: 0.08), value: model.level)
                if model.overlayPreview.isEmpty {
                    Text(model.connection == .ready ? "Listening" : "Listening offline").font(.system(size: 12, weight: .medium))
                } else {
                    LivePreviewText(text: model.overlayPreview, color: .white, didDraw: { [id = model.overlayID] in
                        if let id { model.previewDidDisplay(id) }
                    }).frame(width: 300, height: 36)
                }
            case .transcribing, .inserting:
                ProgressView().controlSize(.small)
                if model.overlayPreview.isEmpty {
                    Text(model.connection == .ready ? "Transcribing…" : "Waiting for connection…").font(.system(size: 13, weight: .medium))
                } else {
                    LivePreviewText(text: model.overlayPreview, color: .white, didDraw: { [id = model.overlayID] in
                        if let id { model.previewDidDisplay(id) }
                    }).frame(width: 360, height: 36)
                }
            case .error(let message):
                Image(systemName: message == "No speech" ? "waveform" : "info.circle").foregroundStyle(Color.mint)
                Text(message).font(.system(size: 12, weight: .medium)).lineLimit(3)
            case .idle: EmptyView()
            }
        }
        .foregroundStyle(.white).padding(.horizontal, 20).padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 24).fill(Color(white: 0.09).opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.white.opacity(0.15), lineWidth: 1))
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
