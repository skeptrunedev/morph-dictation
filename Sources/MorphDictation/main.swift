import AppKit
import Foundation
import DictationCore
import DictationMac

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var menu: MenuBarController?
    private var overlay: RecordingPanel?
    private let applicationBundle: ApplicationBundle
    private var revealObserver: NSObjectProtocol?
    private var revealRequested = false
    init(applicationBundle: ApplicationBundle) {
        self.applicationBundle = applicationBundle
        super.init()
        // Register before acquiring the lease so simultaneous launches cannot
        // lose a reveal request while the winning process is initializing.
        revealObserver = DistributedNotificationCenter.default().addObserver(forName: SingleInstance.revealNotification, object: SingleInstance.user, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showPrimaryWindow() }
        }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let model = AppModel(); self.model = model
        menu = MenuBarController(model: model); overlay = RecordingPanel(model: model)
        model.start()
        Task {
            do {
                let buildIdentifier = try applicationBundle.codeDirectoryHash()
                if let failure = await model.permissions.recoverAccessibility(buildIdentifier: buildIdentifier) { model.notice(failure) }
            } catch { model.notice(error.localizedDescription) }
        }
        if !model.hasSuccessfulDictation || revealRequested { menu?.showSetup() }
    }
    private func showPrimaryWindow() {
        guard let menu else { revealRequested = true; return }
        menu.showSetup()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPrimaryWindow()
        return false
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
                              "codeDirectoryHash": try applicationBundle.codeDirectoryHash(),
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
            let input = FileHandle.standardInput.readDataToEndOfFile()
            guard let key = String(data: input, encoding: .utf8) else { exit(1) }
            runKeychainCommand {
                try await KeychainStore.save(key)
                return "API key stored in macOS Keychain."
            }
        }
        if CommandLine.arguments.contains("--check-key") {
            runKeychainCommand { try await KeychainStore.load() == nil ? "No saved key" : "Keychain key available" }
        }
        let delegate = AppDelegate(applicationBundle: applicationBundle)
        let lease: InstanceLock
        do {
            guard let acquired = try SingleInstance.acquire() else { SingleInstance.revealExisting(); return }
            lease = acquired
        } catch { fputs("Could not acquire the single-instance lock: \(error.localizedDescription)\n", stderr); exit(1) }
        let app = NSApplication.shared
        app.delegate = delegate
        withExtendedLifetime((delegate, lease)) { app.run() }
    }
    private static func runKeychainCommand(_ operation: @escaping @Sendable () async throws -> String) -> Never {
        Task.detached {
            do { print(try await operation()); fflush(stdout); exit(0) }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
        }
        // Keep the CLI process alive without putting Security on the main
        // thread. The normal GUI retains its synchronous AppKit run-loop entry.
        dispatchMain()
    }
}
