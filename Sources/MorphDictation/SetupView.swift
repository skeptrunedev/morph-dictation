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
                    if model.saveKey(draft.key) {
                        draft.key = ""; keyFocused = false
                        NSApp.keyWindow?.makeFirstResponder(nil)
                    }
                }
                .disabled(draft.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            HStack(alignment: .top) {
                Button("Test connection") { keyFocused = false; model.testKey() }
                    .disabled(model.keySuffix.isEmpty || model.keyCheck == .checking || model.hasInFlightDictation)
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
    let relaunch: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("Morph API key") {
                    APIKeyEntry(model: model).padding(8).frame(maxWidth: .infinity, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 12) {
                    permissionRow("Microphone", state: microphoneState, granted: permissions.microphone == .authorized,
                                  button: "Allow microphone", action: permissions.requestMicrophone)
                    permissionRow("Accessibility", state: permissions.accessibility ? "Allowed" : "Needed for the hotkey and pasting",
                                  granted: permissions.accessibility, button: "Open Accessibility", action: permissions.requestAccessibility)
                    if permissions.needsInputMonitoring {
                        permissionRow("Input Monitoring", state: permissions.inputMonitoring ? "Allowed" : "Needed: the hotkey event tap could not start",
                                      granted: permissions.inputMonitoring, button: "Allow Input Monitoring", action: permissions.requestInputMonitoring)
                    }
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
                }
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: model.connection == .ready ? "network" : "wifi.slash")
                    Text(model.connectionStatus).textSelection(.enabled)
                }.font(.callout)
                HStack {
                    Button("Try again") { permissions.refresh(); model.refreshPermissions() }
                    Button("Relaunch if needed", action: relaunch)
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
        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder; scroll.hasVerticalScroller = true
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 560, height: 110))
        editor.isEditable = true; editor.isSelectable = true; editor.isRichText = false
        editor.importsGraphics = false; editor.allowsUndo = true
        editor.isAutomaticTextReplacementEnabled = false; editor.isAutomaticSpellingCorrectionEnabled = false
        editor.font = .systemFont(ofSize: 15)
        editor.textContainerInset = NSSize(width: 10, height: 10)
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.minSize = NSSize(width: 0, height: 110)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.containerSize = NSSize(width: 560, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.setAccessibilityLabel("Try dictation here")
        scroll.documentView = editor
        return scroll
    }
    func updateNSView(_ nsView: NSScrollView, context: Context) {
        // Status/permission updates must not replace the text or steal focus.
    }
}
