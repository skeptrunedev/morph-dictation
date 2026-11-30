import SwiftUI
import AppKit
import DictationCore
import DictationMac

@MainActor private final class SettingsFields: ObservableObject {
    @Published var draft = AppSettings()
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
                        APIKeyEntry(model: model)
                    }
                    Section("Startup") {
                        Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                    }
                    Section("Keyboard") {
                        Picker("Hotkey", selection: $form.draft.hotkey) {
                            Text("Right Option ⌥").tag(Hotkey.rightOption)
                            Text("Fn / Globe 🌐").tag(Hotkey.fn)
                        }
                        Text("Caps Lock is not supported as a dictation hotkey.").font(.caption).foregroundStyle(.secondary)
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
                        Toggle("Type as I talk", isOn: $form.draft.livePreview)
                        Text("Type live words in the focused input, then replace them with the final transcript. Adds $0.198 per audio hour (about $0.38 total). Turning it off stops live typing; turning it on applies to the next dictation. Inputs that cannot be safely tracked use final paste.").font(.caption).foregroundStyle(.secondary)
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
                        Text("Keeps the microphone open and AirPods in headset mode, reducing playback quality. The orange microphone indicator stays on. Leave off to release the input after every dictation.").font(.caption).foregroundStyle(.secondary)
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
