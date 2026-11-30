import AppKit
import Foundation
import DictationMac

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var menu: MenuBarController?
    private var overlay: RecordingPanel?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let model = AppModel(); self.model = model
        menu = MenuBarController(model: model); overlay = RecordingPanel(model: model)
        model.start()
        if !model.permissions.ready { menu?.showPermissions() }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        Task { await model.prepareToQuit(); sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main struct MorphDictationMain {
    @MainActor static func main() {
        // Headless credential bootstrap runs before NSApplication is created.
        if CommandLine.arguments.contains("--store-key-stdin") {
            do {
                let input = FileHandle.standardInput.readDataToEndOfFile()
                guard let key = String(data: input, encoding: .utf8) else { exit(1) }
                try KeychainStore.save(key)
                print("API key stored in macOS Keychain.")
            } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            return
        }
        if CommandLine.arguments.contains("--check-key") {
            do { print(try KeychainStore.load() == nil ? "No saved key" : "Keychain key available") }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
