import AppKit
import SwiftUI
import Combine
import DictationCore
import DictationMac

@MainActor final class MenuBarController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let applicationBundle: ApplicationBundle
    private var relaunchHelper: Process?
    private let item: NSStatusItem
    private let menu = NSMenu()
    private var observation: AnyCancellable?
    private var settingsWindow: NSWindow?
    private var setupWindow: NSWindow?
    init(model: AppModel, applicationBundle: ApplicationBundle) {
        self.model = model
        self.applicationBundle = applicationBundle
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        installApplicationMenu()
        item.menu = menu; menu.delegate = self
        observation = model.objectWillChange.sink { [weak self] _ in DispatchQueue.main.async { self?.updateIcon() } }
        updateIcon()
    }
    private func updateIcon() {
        let symbol: String
        switch model.state {
        case .recording: symbol = "mic.fill"
        case .transcribing, .inserting: symbol = "ellipsis.bubble"
        case .error: symbol = "exclamationmark.circle"
        case .idle:
            if model.paused || model.secureInput { symbol = "pause.circle" }
            else if case .blocked = model.connection { symbol = "exclamationmark.circle" }
            else { symbol = model.connection == .ready ? "waveform" : "wifi.slash" }
        }
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Morph Dictation: \(model.status)")
        item.button?.image?.isTemplate = true
        item.button?.toolTip = "Morph Dictation — \(model.status)"
    }
    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        let latency = model.lastLatency.map { String(format: " · Last: %.0f ms", $0) } ?? ""
        let status = NSMenuItem(title: model.status + latency, action: nil, keyEquivalent: ""); status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())
        add("Open Morph Dictation", #selector(showSetup))
        if model.lastTranscript != nil { add("Copy last transcript", #selector(copyLast)) }
        let recent = NSMenuItem(title: "Recent dictations", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for entry in model.history.prefix(10) {
            let title = String(entry.text.replacingOccurrences(of: "\n", with: " ").prefix(70))
            let row = NSMenuItem(title: title, action: #selector(copyRecent(_:)), keyEquivalent: "")
            row.representedObject = entry.text; row.target = self
            row.toolTip = entry.timestamp.formatted() + "\n" + entry.text
            submenu.addItem(row)
        }
        if submenu.items.isEmpty { submenu.addItem(withTitle: model.settings.historyEnabled ? "No dictations yet" : "History is off", action: nil, keyEquivalent: "") }
        recent.submenu = submenu; menu.addItem(recent)
        if !model.recovery.isEmpty { add("Recover a transcript…", #selector(showSettings)) }
        menu.addItem(.separator())
        add("Settings…", #selector(showSettings), ",")
        add(model.paused ? "Resume dictation" : "Pause dictation", #selector(togglePause))
        add("Reconnect", #selector(reconnect))
        menu.addItem(.separator())
        add("Quit Morph Dictation", #selector(quit), "q")
    }
    private func add(_ title: String, _ action: Selector, _ key: String = "") {
        let row = NSMenuItem(title: title, action: action, keyEquivalent: key); row.target = self; menu.addItem(row)
    }
    @objc private func copyLast() { if let entry = model.lastTranscript { model.copy(entry.text) } }
    @objc private func copyRecent(_ sender: NSMenuItem) { if let text = sender.representedObject as? String { model.copy(text) } }
    @objc func showSettings() {
        if settingsWindow == nil { settingsWindow = window(title: "Morph Dictation Settings", content: SettingsView(model: model)) }
        settingsWindow?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    @objc func showSetup() {
        if setupWindow == nil {
            setupWindow = window(title: "Morph Dictation", content: SetupView(model: model, permissions: model.permissions,
                settings: { [weak self] in self?.showSettings() }, relaunch: { [weak self] in self?.relaunch() }))
            setupWindow?.styleMask.insert(.resizable)
            setupWindow?.minSize = NSSize(width: 620, height: 500)
            let availableHeight = (NSScreen.main?.visibleFrame.height ?? 800) - 80
            setupWindow?.setContentSize(NSSize(width: 620, height: min(720, max(480, availableHeight))))
            setupWindow?.center()
        }
        setupWindow?.makeKeyAndOrderFront(nil); setupWindow?.makeMain(); NSApp.activate(ignoringOtherApps: true)
    }
    private func installApplicationMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(title: "Morph Dictation", action: nil, keyEquivalent: "")
        let appMenu = NSMenu(title: "Morph Dictation"); appItem.submenu = appMenu
        for (title, action, key) in [("Open Morph Dictation", #selector(showSetup), ""), ("Settings…", #selector(showSettings), ","), ("Quit Morph Dictation", #selector(quit), "q")] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key); item.target = self; appMenu.addItem(item)
        }
        main.addItem(appItem)
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let edit = NSMenu(title: "Edit"); editItem.submenu = edit
        // Nil targets send standard commands to the focused native text view.
        // In particular, the synthetic Cmd+V must use the same responder chain
        // as a physical Cmd+V; setup never assigns the transcript to the editor.
        for (title, action, key) in [("Undo", Selector(("undo:")), "z"), ("Cut", #selector(NSText.cut(_:)), "x"),
                                     ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"),
                                     ("Select All", #selector(NSText.selectAll(_:)), "a")] {
            edit.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        main.addItem(editItem); NSApp.mainMenu = main
    }
    private func window<V: View>(title: String, content: V) -> NSWindow {
        let controller = NSHostingController(rootView: content)
        let window = NSWindow(contentViewController: controller)
        window.title = title; window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false; window.center(); return window
    }
    @objc private func togglePause() { model.togglePause() }
    @objc private func reconnect() { Task { await model.client.reconnectNow() } }
    @objc private func quit() {
        guard confirmDiscardingPending(action: "Quit") else { return }
        NSApp.terminate(nil)
    }
    private func confirmDiscardingPending(action: String) -> Bool {
        if model.hasPendingDictations {
            let alert = NSAlert(); alert.messageText = "\(action) with unfinished or unsaved dictation?"
            alert.informativeText = "Unfinished audio and recovery transcripts with History off are held only in memory and will be discarded."
            alert.addButton(withTitle: "Keep dictating"); alert.addButton(withTitle: action)
            return alert.runModal() == .alertSecondButtonReturn
        }
        return true
    }
    private func relaunch() {
        guard relaunchHelper == nil, confirmDiscardingPending(action: "Relaunch") else { return }
        let helper = Process(), acknowledgement = Pipe()
        helper.executableURL = applicationBundle.relaunchHelperURL
        helper.arguments = [String(getpid()), applicationBundle.url.path]
        helper.standardOutput = acknowledgement
        helper.standardError = acknowledgement
        do { try helper.run() }
        catch { model.notice("Relaunch failed: \(error.localizedDescription)"); return }
        relaunchHelper = helper
        Task {
            do {
                // Reading is off the main thread. Quit only once the helper has
                // registered NOTE_EXIT for this PID; it cannot open an app yet.
                let message = try await Task.detached {
                    try acknowledgement.fileHandleForReading.read(upToCount: 6)
                }.value
                guard message == Data("READY\n".utf8) else {
                    throw DictationError.local("The relaunch helper could not monitor this process. The app has stayed open; quit and open it manually.", code: "relaunch_failed")
                }
                NSApp.terminate(nil)
            } catch {
                relaunchHelper = nil
                model.notice("Relaunch failed: \(error.localizedDescription)")
            }
        }
    }
}
