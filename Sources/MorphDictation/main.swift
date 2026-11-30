import AppKit
import Foundation
import DictationCore
import DictationMac

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var menu: MenuBarController?
    private var overlay: RecordingPanel?
    private let applicationBundle: ApplicationBundle
    init(applicationBundle: ApplicationBundle) {
        self.applicationBundle = applicationBundle
        super.init()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let model = AppModel(); self.model = model
        menu = MenuBarController(model: model, applicationURL: applicationBundle.url); overlay = RecordingPanel(model: model)
        model.start()
        if !model.permissions.ready || model.permissions.needsInputMonitoring { menu?.showPermissions() }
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
        let applicationBundle: ApplicationBundle
        do { applicationBundle = try ApplicationBundle.validate() }
        catch { fputs("\(error.localizedDescription)\n", stderr); exit(78) }

        if CommandLine.arguments.contains("--check-bundle") {
            // This executes the production default initializer in the .app's
            // actual preferences domain without opening UI, devices, or sockets.
            do {
                _ = try SettingsStore().load()
                let report = ["bundleIdentifier": AppIdentity.bundleIdentifier,
                              "keychainService": KeychainStore.service,
                              "bundlePath": applicationBundle.url.path,
                              "iconPath": applicationBundle.iconURL.path,
                              "settings": "UserDefaults.standard"]
                let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
                FileHandle.standardOutput.write(data + Data([0x0a]))
            } catch { fputs("\(error.localizedDescription)\n", stderr); exit(78) }
            return
        }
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
        let delegate = AppDelegate(applicationBundle: applicationBundle)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
