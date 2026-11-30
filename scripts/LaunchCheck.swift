import AppKit
import Foundation

struct CheckFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@main struct LaunchCheck {
    @MainActor static func main() async {
        do {
            let arguments = Array(CommandLine.arguments.dropFirst())
            guard arguments == ["--quit"] || arguments == ["--assert-stopped"] || (arguments.count == 2 && arguments[0] == "--check") else {
                throw CheckFailure(message: "Usage: app-control.sh --assert-stopped | --quit | --check /path/to/Morph Dictation.app")
            }
            let existing = NSRunningApplication.runningApplications(withBundleIdentifier: AppIdentity.bundleIdentifier)
                .filter { !$0.isTerminated }
            if arguments == ["--quit"] {
                for app in existing {
                    guard app.isTerminated || app.terminate() else {
                        throw CheckFailure(message: "Morph Dictation did not accept a normal quit request. Quit it manually before uninstalling.")
                    }
                }
                let deadline = ProcessInfo.processInfo.systemUptime + 10
                while existing.contains(where: { !$0.isTerminated }), ProcessInfo.processInfo.systemUptime < deadline {
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                guard NSRunningApplication.runningApplications(withBundleIdentifier: AppIdentity.bundleIdentifier).allSatisfy({ $0.isTerminated }) else {
                    throw CheckFailure(message: "Morph Dictation is still running. Nothing was removed; quit it manually and retry. It was not force-killed.")
                }
                return
            }
            guard existing.isEmpty else { throw CheckFailure(message: "Quit the existing Morph Dictation instance first. The check will not replace or quit an existing session.") }
            switch arguments[0] {
            case "--assert-stopped": return
            case "--check":
                let url = URL(fileURLWithPath: arguments[1]).standardizedFileURL.resolvingSymlinksInPath()
                guard let bundle = Bundle(url: url), bundle.bundleIdentifier == AppIdentity.bundleIdentifier else {
                    throw CheckFailure(message: "The target is not the com.morph.dictation app bundle.")
                }
                try await check(url)
            default: throw CheckFailure(message: "Unknown launch-check operation.")
            }
        } catch {
            fputs("App control failed: \(error.localizedDescription)\n", stderr)
            // Launch Services often presents a generic "corrupt" message for
            // launch-policy failures. Preserve the domains/codes and underlying
            // reason so a denied launch is distinguishable from broken packaging.
            fputs("Details: \(String(reflecting: error as NSError))\n", stderr)
            exit(1)
        }
    }

    @MainActor private static func check(_ url: URL) async throws {
        let reports = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
        let before = try crashReports(at: reports)
        let started = Date()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = false
        // Use the normal GUI startup path, without testing arguments or mocked services.
        let app: NSRunningApplication = try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
                if let error { continuation.resume(throwing: error) }
                else if let app { continuation.resume(returning: app) }
                else { continuation.resume(throwing: CheckFailure(message: "Launch Services returned neither an app nor an error.")) }
            }
        }
        guard app.bundleIdentifier == AppIdentity.bundleIdentifier,
              app.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() == url,
              let launched = app.launchDate, launched >= started.addingTimeInterval(-1) else {
            throw CheckFailure(message: "Launch Services did not return a fresh instance at the installed path.")
        }
        print("Opened installed app, PID \(app.processIdentifier). Observing for 10 seconds; no permission buttons are pressed.")
        fflush(stdout)
        do {
            let deadline = ProcessInfo.processInfo.systemUptime + 10
            while ProcessInfo.processInfo.systemUptime < deadline {
                guard !app.isTerminated,
                      NSRunningApplication(processIdentifier: app.processIdentifier)?.isTerminated == false else {
                    throw CheckFailure(message: "The installed app exited before the 10-second check completed.")
                }
                try assertNoCrashes(before: before, at: reports)
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            guard !app.isTerminated else { throw CheckFailure(message: "The installed app exited at the end of the observation period.") }
            try assertNoCrashes(before: before, at: reports)
            print("App survived 10 seconds with no new Morph Dictation crash report. Requesting normal quit.")
            guard app.terminate() else { throw CheckFailure(message: "The test app did not accept a normal quit request. Quit it manually.") }
            let quitDeadline = ProcessInfo.processInfo.systemUptime + 10
            while !app.isTerminated && ProcessInfo.processInfo.systemUptime < quitDeadline {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            guard app.isTerminated else { throw CheckFailure(message: "The test app did not finish quitting within 10 seconds. It was not force-killed.") }
            // Catch delayed crash reports from either startup or shutdown.
            try await Task.sleep(nanoseconds: 2_000_000_000)
            try assertNoCrashes(before: before, at: reports)
            print("PASS: installed app launched, survived, and quit; no new crash reports.")
        } catch {
            if !app.isTerminated { _ = app.terminate() }
            let newReports = try crashReports(at: reports).filter { before[$0.key] != $0.value }.keys.sorted()
            if !newReports.isEmpty { fputs("New crash report(s): \(newReports.joined(separator: ", "))\n", stderr) }
            throw error
        }
    }

    private struct ReportStamp: Equatable { let size: Int; let modified: Date? }
    private static func crashReports(at directory: URL) throws -> [String: ReportStamp] {
        do {
            let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])
            var reports: [String: ReportStamp] = [:]
            for entry in entries where (entry.lastPathComponent.hasPrefix("MorphDictation-") || entry.lastPathComponent.hasPrefix("Morph Dictation-")) && ["ips", "crash"].contains(entry.pathExtension) {
                let values = try entry.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                reports[entry.path] = ReportStamp(size: values.fileSize ?? 0, modified: values.contentModificationDate)
            }
            return reports
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return [:] // The OS may not have created DiagnosticReports yet.
        }
    }
    private static func assertNoCrashes(before: [String: ReportStamp], at directory: URL) throws {
        let added = try crashReports(at: directory).filter { before[$0.key] != $0.value }.keys.sorted()
        guard added.isEmpty else { throw CheckFailure(message: "New crash report: \(added.joined(separator: ", "))") }
    }
}
