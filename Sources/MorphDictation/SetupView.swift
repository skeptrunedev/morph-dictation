import SwiftUI
import AppKit
import DictationMac

@MainActor private final class APIKeyDraft: ObservableObject {
    @Published var key = ""
}

struct APIKeyEntry: View {
    @ObservedObject var model: AppModel
    @StateObject private var draft = APIKeyDraft()
    @FocusState private var keyFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.keySuffix.isEmpty {
                Text("Saved in Keychain · ••••\(model.keySuffix)").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                SecureField(model.keySuffix.isEmpty ? "Morph API key" : "Replace API key", text: $draft.key)
                    .textFieldStyle(.roundedBorder).focused($keyFocused)
                Button("Paste") {
                    if let copied = NSPasteboard.general.string(forType: .string) { draft.key = copied; keyFocused = true }
                }
                Button("Save") {
                    let key = draft.key
                    Task {
                        if await model.saveKey(key) {
                            draft.key = ""; keyFocused = false
                            NSApp.keyWindow?.makeFirstResponder(nil)
                        }
                    }
                }
                .disabled(draft.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.disabled(model.keyCheck.isBusy)
            HStack(alignment: .top) {
                Button("Test connection") { keyFocused = false; model.testKey() }
                    .disabled(model.keySuffix.isEmpty || model.keyCheck.isBusy || model.hasInFlightDictation)
                if model.keyCheck == .waitingForKeychain { ProgressView().controlSize(.small) }
                Text(model.keyTestStatus).font(.callout).textSelection(.enabled)
                    .foregroundStyle(model.keyCheck == .passed ? Color.green : Color.primary)
            }
        }
    }
}

struct SetupView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var permissions: Permissions
    let settings: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("Morph API key") {
                    APIKeyEntry(model: model).padding(8).frame(maxWidth: .infinity, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 12) {
                    permissionRow("Microphone", state: microphoneState, granted: permissions.microphone == .authorized,
                                  button: "Allow microphone", action: permissions.requestMicrophone)
                    permissionRow("Accessibility", state: permissions.isRepairing ? "Refreshing access after rebuild…" : (permissions.accessibility ? "Allowed" : "Needed for the hotkey and pasting"),
                                  granted: permissions.accessibility, button: "Open Accessibility", action: permissions.requestAccessibility)
                        .disabled(permissions.isRepairing)
                    if case .failed(let message) = permissions.repairState { Text(message).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
                }
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.setupHeadline).font(.system(size: 25, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    if model.setupReady && model.settings.mode != .hold {
                        Text("Double tap for hands-free. Tap again to stop.").foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Try a dictation").font(.headline)
                    DictationTextBox().frame(height: 110)
                    Text(model.dictationFeedback.message).font(.callout.weight(.medium))
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    if !model.setupPreview.isEmpty {
                        LivePreviewText(text: model.setupPreview, didDraw: { [id = model.setupPreviewID] in
                            if let id { model.previewDidDisplay(id) }
                        }).frame(height: 36)
                    }
                }
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: model.connection == .ready ? "network" : "wifi.slash")
                    Text(model.connectionStatus).textSelection(.enabled)
                }.font(.callout)
                HStack {
                    Button("Try again") { permissions.refresh(); model.refreshPermissions() }
                    if model.paused { Button("Resume dictation") { model.togglePause() } }
                    Spacer()
                    Button("Settings…", action: settings)
                }
            }.padding(20)
        }.frame(minWidth: 620, minHeight: 480, idealHeight: 720)
    }

    private var microphoneState: String {
        switch permissions.microphone {
        case .authorized: return "Allowed"
        case .denied: return "Denied — enable in System Settings"
        case .restricted: return "Restricted by this Mac"
        default: return "Needed to record your voice"
        }
    }
    private func permissionRow(_ title: String, state: String, granted: Bool, button: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .center) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(granted ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(state).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(button, action: action).disabled(granted)
        }
    }
}

/// Deliberately has no transcript binding. Only ordinary editing/paste events
/// can change this text, exactly as in a focused editor in any other app.
private struct DictationTextBox: NSViewRepresentable {
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = DictationScrollView()
        scroll.contentView = VerticalClipView()
        scroll.borderType = .bezelBorder; scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false; scroll.horizontalScrollElasticity = .none
        scroll.automaticallyAdjustsContentInsets = false
        let editor = NSTextView(frame: .zero)
        editor.isEditable = true; editor.isSelectable = true; editor.isRichText = false
        editor.importsGraphics = false; editor.allowsUndo = true
        editor.isAutomaticTextReplacementEnabled = false; editor.isAutomaticSpellingCorrectionEnabled = false
        editor.font = .systemFont(ofSize: 15)
        editor.textContainerInset = NSSize(width: 10, height: 10)
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false
        // The scroll view owns width explicitly; a flexible-width mask would
        // preserve the initial document/viewport width difference during resize.
        editor.autoresizingMask = []
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.heightTracksTextView = false
        editor.textContainer?.lineFragmentPadding = 0 // textContainerInset owns both margins
        editor.textContainer?.lineBreakMode = .byWordWrapping
        editor.setAccessibilityLabel("Try dictation here")
        scroll.documentView = editor
        scroll.tile()
        return scroll
    }
    func updateNSView(_ nsView: NSScrollView, context: Context) {
        // Status/permission updates must not replace the text or steal focus.
    }
}

private final class DictationScrollView: NSScrollView {
    override func tile() {
        super.tile()
        guard let editor = documentView as? NSTextView else { return }
        // Use the actual clip width, after borders and any non-overlay scroller
        // are laid out. SwiftUI can assign the first nonzero size after creation.
        let viewport = contentView.bounds.size
        guard viewport.width > 0, viewport.height > 0 else { return }
        guard editor.frame.width != viewport.width || editor.minSize.height != viewport.height else { return }
        editor.minSize = NSSize(width: 0, height: viewport.height)
        editor.maxSize = NSSize(width: viewport.width, height: CGFloat.greatestFiniteMagnitude)
        editor.setFrameSize(NSSize(width: viewport.width, height: max(editor.frame.height, viewport.height)))
        // widthTracksTextView subtracts textContainerInset on both sides.
        // Reflow may change the document height; only that axis can grow.
        editor.sizeToFit()
    }
}

private final class VerticalClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposedBounds)
        // Hiding a horizontal scroller alone does not prevent caret/trackpad
        // autoscroll from shifting the document and clipping the left margin.
        bounds.origin.x = 0
        return bounds
    }
}
