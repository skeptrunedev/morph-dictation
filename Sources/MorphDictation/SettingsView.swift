import SwiftUI
import AppKit
import DictationCore
import DictationMac

@MainActor private final class SettingsFields: ObservableObject {
    @Published var draft = AppSettings()
    @Published var key = ""
    @Published var terms = ""
}
struct SettingsView: View {
    @ObservedObject var model: AppModel
    @StateObject private var form = SettingsFields()
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "waveform.circle.fill").font(.system(size: 36)).foregroundStyle(.mint)
                VStack(alignment: .leading) {
                    Text("Morph Dictation").font(.title2.bold())
                    Text("Your voice, wherever you write.").foregroundStyle(.secondary)
                }
                Spacer()
            }
            TabView {
                Form {
                    Section("Morph API key") {
                        if !model.keySuffix.isEmpty { Text("Saved in Keychain · ••••\(model.keySuffix)").foregroundStyle(.secondary) }
                        SecureField("Enter a new API key", text: $form.key)
                        HStack {
                            Button("Save key") { if model.saveKey(form.key) { form.key = "" } }.disabled(form.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Button("Test connection") { model.testKey() }.disabled(model.keySuffix.isEmpty)
                            Text(model.keyTestStatus).font(.caption).textSelection(.enabled)
                        }
                    }
                    Section("Startup") {
                        Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                    }
                    Section("Keyboard") {
                        Picker("Hotkey", selection: $form.draft.hotkey) {
                            Text("Right Option ⌥").tag(Hotkey.rightOption)
                            Text("Fn / Globe 🌐").tag(Hotkey.fn)
                        }
                        Picker("Mode", selection: $form.draft.mode) {
                            Text("Hold to talk").tag(HotkeyMode.hold)
                            Text("Double tap for hands-free").tag(HotkeyMode.handsFree)
                            Text("Both").tag(HotkeyMode.both)
                        }
                        if form.draft.hotkey == .fn {
                            Text("In System Settings → Keyboard, set “Press globe key to” to “Do nothing” to prevent the emoji picker.").font(.caption).foregroundStyle(.secondary)
                        }
                        Text("Esc cancels. A tap shorter than 200 ms is discarded. In hands-free mode, tap again to stop.").font(.caption).foregroundStyle(.secondary)
                    }
                }.formStyle(.grouped).tabItem { Label("General", systemImage: "gearshape") }
                Form {
                    Section("Transcription") {
                        Picker("Language", selection: Binding(get: { form.draft.transcription.language ?? "" }, set: { form.draft.transcription.language = $0.isEmpty ? nil : $0 })) {
                            Text("Auto-detect").tag("")
                            ForEach(TranscriptionSettings.languages, id: \.self) { code in
                                Text("\(Locale.current.localizedString(forLanguageCode: code) ?? code) (\(code))").tag(code)
                            }
                        }
                        Picker("Style", selection: $form.draft.transcription.style) {
                            Text("Clean — remove fillers").tag(TranscriptionStyle.clean)
                            Text("Verbatim — keep everything").tag(TranscriptionStyle.verbatim)
                        }
                        Text("Changes apply to dictations started after Morph acknowledges the new settings.").font(.caption).foregroundStyle(.secondary)
                    }
                    Section("Vocabulary") {
                        Text("One name or term per line. Up to 100 terms and fewer than 2,000 characters.").font(.caption).foregroundStyle(.secondary)
                        TextEditor(text: $form.terms).font(.system(.body, design: .monospaced)).frame(minHeight: 135)
                    }
                }.formStyle(.grouped).tabItem { Label("Speech", systemImage: "text.bubble") }
                Form {
                    Section("Microphone") {
                        Picker("Input", selection: Binding(get: { form.draft.microphoneUID ?? "" }, set: { form.draft.microphoneUID = $0.isEmpty ? nil : $0 })) {
                            Text("System Default").tag("")
                            ForEach(model.devices) { device in Text(device.name).tag(device.id) }
                            if let uid = form.draft.microphoneUID, !model.devices.contains(where: { $0.id == uid }) { Text("Disconnected device — using default").tag(uid) }
                        }
                        Toggle("Keep microphone ready", isOn: $form.draft.keepMicrophoneReady)
                        Text("Reduces Bluetooth startup delays. Keeps the orange microphone indicator on while dictation is enabled.").font(.caption).foregroundStyle(.secondary)
                        Toggle("Play subtle start and stop sounds", isOn: $form.draft.sounds)
                    }
                    Section("Text and privacy") {
                        Toggle("Add a trailing space", isOn: $form.draft.trailingSpace)
                        Toggle("Keep the last 50 dictations in History", isOn: $form.draft.historyEnabled)
                        HStack {
                            Button("Clear history") { model.clearHistory() }
                            Text("\(model.history.count) saved").foregroundStyle(.secondary)
                        }
                        Toggle("Include transcript text in debug logs", isOn: $form.draft.debugTranscripts)
                        Text("Audio stays in memory and is never saved. Disabling History clears saved transcripts. Debug transcript logging is separate and off by default.").font(.caption).foregroundStyle(.secondary)
                    }
                }.formStyle(.grouped).tabItem { Label("Audio & privacy", systemImage: "mic") }
                if !model.recovery.isEmpty {
                    List(model.recovery) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(item.timestamp, style: .time).font(.caption).foregroundStyle(.secondary)
                            Text(item.text).textSelection(.enabled)
                            Button("Copy transcript") { model.copy(item.text) }
                        }.padding(.vertical, 5)
                    }.tabItem { Label("Recovery", systemImage: "doc.on.clipboard") }
                }
            }
            HStack {
                Text(model.status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button("Save settings") {
                    form.draft.transcription.keyterms = form.terms.components(separatedBy: .newlines)
                    model.apply(form.draft)
                }.keyboardShortcut("s", modifiers: .command).buttonStyle(.borderedProminent).tint(.mint)
            }
        }
        .padding(24).frame(width: 610, height: 590)
        .onAppear { form.draft = model.settings; form.terms = form.draft.transcription.keyterms.joined(separator: "\n") }
    }
}

struct PermissionView: View {
    @ObservedObject var permissions: Permissions
    let retry: () -> Void
    let relaunch: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label("Let Morph Dictation work across apps", systemImage: "mic.circle.fill").font(.title2.bold())
            Text("Microphone access records your voice while you dictate. Accessibility lets the global hotkey work and pastes finished text into your focused app. Audio is sent only to Morph and is never saved.")
            HStack {
                Label(permissions.microphone == .authorized ? "Microphone allowed" : "Microphone access", systemImage: permissions.microphone == .authorized ? "checkmark.circle.fill" : "mic")
                Spacer()
                Button("Allow microphone") { permissions.requestMicrophone() }.disabled(permissions.microphone == .authorized)
            }
            HStack {
                Label(permissions.accessibility ? "Accessibility allowed" : "Accessibility access", systemImage: permissions.accessibility ? "checkmark.circle.fill" : "keyboard")
                Spacer()
                Button("Open Accessibility") { permissions.requestAccessibility() }.disabled(permissions.accessibility)
            }
            if permissions.needsInputMonitoring {
                Text("The event tap could not start with Accessibility alone. Allow Input Monitoring, then choose Try again.").font(.callout)
                Button("Allow Input Monitoring") { permissions.requestInputMonitoring() }.disabled(permissions.inputMonitoring)
            }
            Text("Enable Morph Dictation in System Settings. The app notices grants automatically; normally no relaunch is needed.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Try again") { permissions.refresh(); retry() }
                Button("Relaunch if needed", action: relaunch)
                Spacer()
                if permissions.ready { Label("Ready to dictate", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            }
        }.padding(28).frame(width: 530)
    }
}
