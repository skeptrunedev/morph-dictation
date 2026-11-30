import Foundation
import Testing
import DictationCore
import DictationMac

/// Runs the production executable inside a real .app, so Bundle.main and the
/// standard preferences domain match the installed app rather than the test host.
struct AppBundleTests {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func check(modify: (URL) throws -> Void = { _ in }) throws -> (Int32, String, String) {
        let executable = root.appendingPathComponent(".build/debug/MorphDictation")
        #expect(FileManager.default.isExecutableFile(atPath: executable.path), "SwiftPM must build the app product before the bundle regression test")
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("morph-bundle-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let bundle = temporary.appendingPathComponent("Morph Dictation.app")
        let macOS = bundle.appendingPathComponent("Contents/MacOS")
        let resources = bundle.appendingPathComponent("Contents/Resources")
        let helpers = bundle.appendingPathComponent("Contents/Helpers")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: root.appendingPathComponent(".build/debug/MorphDictationRelaunch"), to: helpers.appendingPathComponent("MorphDictationRelaunch"))
        try FileManager.default.copyItem(at: executable, to: macOS.appendingPathComponent("MorphDictation"))
        try FileManager.default.copyItem(at: root.appendingPathComponent("Resources/Info.plist"), to: bundle.appendingPathComponent("Contents/Info.plist"))
        try FileManager.default.copyItem(at: root.appendingPathComponent("Resources/AppIcon.icns"), to: resources.appendingPathComponent("AppIcon.icns"))
        try modify(bundle)
        return try run(macOS.appendingPathComponent("MorphDictation"), arguments: ["--check-bundle"])
    }

    private func run(_ executable: URL, arguments: [String]) throws -> (Int32, String, String) {
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = executable; process.arguments = arguments
        process.standardOutput = output; process.standardError = errors
        try process.run()
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline { Thread.sleep(forTimeInterval: 0.02) }
        guard !process.isRunning else {
            process.terminate()
            throw NSError(domain: "AppBundleTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Headless bundle validation hung; it must not enter the GUI event loop."])
        }
        process.waitUntilExit()
        return (process.terminationStatus,
                String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    private func editInfo(_ bundle: URL, _ edit: (inout [String: Any]) -> Void) throws {
        let url = bundle.appendingPathComponent("Contents/Info.plist")
        var info = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        edit(&info)
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: url)
    }

    @Test func productionDefaultsInitializeInsideOwnBundle() throws {
        let (status, output, error) = try check()
        #expect(status == 0, "\(error)")
        let report = try #require(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: String])
        #expect(report["bundleIdentifier"] == AppIdentity.bundleIdentifier)
        #expect(report["keychainService"] == AppIdentity.bundleIdentifier)
        #expect(report["settings"] == "UserDefaults.standard")
        #expect(report["iconPath"]?.contains(".app/Contents/Resources/AppIcon.icns") == true)
    }

    @Test func wrongIdentifierIsRejectedInsteadOfSelectingAnotherDefaultsDomain() throws {
        let (status, _, error) = try check { bundle in
            try editInfo(bundle) { $0["CFBundleIdentifier"] = "com.morph.dictation.wrong" }
        }
        #expect(status == 78)
        #expect(error.contains("Expected bundle identifier com.morph.dictation"))
    }

    @Test func missingPackagedResourceIsReported() throws {
        let (status, _, error) = try check { bundle in
            try FileManager.default.removeItem(at: bundle.appendingPathComponent("Contents/Resources/AppIcon.icns"))
        }
        #expect(status == 78)
        #expect(error.contains("Contents/Resources"))
    }

    @Test func missingRelaunchHelperIsReported() throws {
        let (status, _, error) = try check { bundle in
            try FileManager.default.removeItem(at: bundle.appendingPathComponent("Contents/Helpers/MorphDictationRelaunch"))
        }
        #expect(status == 78)
        #expect(error.contains("Contents/Helpers"))
    }

    @Test func missingMicrophoneUsageDescriptionIsRejectedBeforeAnyPermissionRequest() throws {
        let (status, _, error) = try check { bundle in
            try editInfo(bundle) { $0.removeValue(forKey: "NSMicrophoneUsageDescription") }
        }
        #expect(status == 78)
        #expect(error.contains("NSMicrophoneUsageDescription"))
    }

    @Test func unbundledGUIExecutableIsRejected() throws {
        let (status, _, error) = try run(root.appendingPathComponent(".build/debug/MorphDictation"), arguments: ["--check-bundle"])
        #expect(status == 78)
        #expect(error.contains("from its .app bundle"))
    }
}
