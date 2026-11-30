import AppKit
import Foundation
import OSLog
import DictationCore
import DictationMac

@main struct RelaunchMain {
    @MainActor static func main() async {
        do {
            let arguments = Array(CommandLine.arguments.dropFirst())
            guard arguments.count == 2, let pid = pid_t(arguments[0]), pid == getppid(),
                  let bundle = Bundle(url: URL(fileURLWithPath: arguments[1])) else { throw POSIXError(.EINVAL) }
            let application = try ApplicationBundle.validate(bundle)
            let monitor = try ProcessExitMonitor(pid: pid)
            // Parent waits for this acknowledgement before requesting quit.
            FileHandle.standardOutput.write(Data("READY\n".utf8))
            try monitor.wait()
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = false
            let _: NSRunningApplication = try await withCheckedThrowingContinuation { continuation in
                NSWorkspace.shared.openApplication(at: application.url, configuration: configuration) { app, error in
                    if let error { continuation.resume(throwing: error) }
                    else if let app { continuation.resume(returning: app) }
                    else { continuation.resume(throwing: POSIXError(.EIO)) }
                }
            }
        } catch {
            Logger(subsystem: AppIdentity.bundleIdentifier, category: "relaunch").error("Relaunch failed: \(error.localizedDescription, privacy: .public)")
            fputs("Relaunch failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
