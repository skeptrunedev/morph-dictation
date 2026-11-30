import Foundation
import Testing

struct InstallTests {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private func fixture(_ path: URL, identifier: String = "com.morph.dictation", marker: String) throws {
        try FileManager.default.createDirectory(at: path.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier], format: .xml, options: 0)
            .write(to: path.appendingPathComponent("Contents/Info.plist"))
        try Data(marker.utf8).write(to: path.appendingPathComponent("fixture"))
    }
    private func place(_ paths: [URL]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [root.appendingPathComponent("scripts/place-bundle.sh").path] + paths.map(\.path)
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run(); process.waitUntilExit()
        return process.terminationStatus
    }
    @Test func installMovesBundleAndRemovesBothStaleOutputs() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("staging/Morph Dictation.app")
        let installed = directory.appendingPathComponent("Morph Dictation.app")
        let stale = [directory.appendingPathComponent("repository/dist/Morph Dictation.app"), directory.appendingPathComponent("dist/Morph Dictation.app")]
        try fixture(source, marker: "new"); try fixture(installed, marker: "old")
        for path in stale { try fixture(path, marker: "stale") }
        #expect(try place([source, installed] + stale) == 0)
        #expect(try String(contentsOf: installed.appendingPathComponent("fixture")) == "new")
        for path in [source] + stale { #expect(!FileManager.default.fileExists(atPath: path.path)) }
        #expect(!FileManager.default.fileExists(atPath: source.deletingLastPathComponent().appendingPathComponent("previous-install.bundle").path))
    }
    @Test func installRefusesUnrelatedStaleBundleBeforeChangingAnything() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("staging/Morph Dictation.app")
        let installed = directory.appendingPathComponent("Morph Dictation.app")
        let unrelated = directory.appendingPathComponent("dist/Morph Dictation.app")
        try fixture(source, marker: "new"); try fixture(installed, marker: "old")
        try fixture(unrelated, identifier: "example.other", marker: "unrelated")
        #expect(try place([source, installed, unrelated]) != 0)
        #expect(try String(contentsOf: installed.appendingPathComponent("fixture")) == "old")
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(try String(contentsOf: unrelated.appendingPathComponent("fixture")) == "unrelated")
    }
}
