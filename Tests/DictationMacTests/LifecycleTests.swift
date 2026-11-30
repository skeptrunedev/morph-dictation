import Foundation
import Testing
@testable import DictationMac

private let repositoryRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func probe(_ path: URL) throws -> (Process, Pipe, Pipe) {
    let process = Process(), input = Pipe(), output = Pipe()
    process.executableURL = repositoryRoot.appendingPathComponent(".build/debug/InstanceLockProbe")
    process.arguments = [path.path]
    process.standardInput = input; process.standardOutput = output
    try process.run()
    return (process, input, output)
}

private func response(_ output: Pipe) throws -> String {
    let ready = DispatchSemaphore(value: 0)
    output.fileHandleForReading.readabilityHandler = { _ in ready.signal() }
    defer { output.fileHandleForReading.readabilityHandler = nil }
    guard ready.wait(timeout: .now() + 5) == .success else { throw POSIXError(.ETIMEDOUT) }
    return String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
}

@Test func duplicateProcessesCannotAcquireLeaseAndCrashReleasesIt() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("instance.lock")
    let (owner, input, output) = try probe(path)
    defer { if owner.isRunning { owner.terminate() }; try? input.fileHandleForWriting.close() }
    #expect(try response(output) == "LOCKED\n")
    #expect(try InstanceLock.acquire(at: path) == nil)
    let (duplicate, duplicateInput, duplicateOutput) = try probe(path)
    defer { if duplicate.isRunning { duplicate.terminate() }; try? duplicateInput.fileHandleForWriting.close() }
    #expect(try response(duplicateOutput) == "BUSY\n")
    // SIGTERM does not execute the owner's normal Swift deinitializers.
    owner.terminate(); owner.waitUntilExit()
    let replacement = try #require(try InstanceLock.acquire(at: path))
    withExtendedLifetime(replacement) {
        #expect(FileManager.default.fileExists(atPath: path.path))
    }
}

@Test func leaseIsReleasedNormallyAndNeverUnlinked() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("instance.lock")
    var first = try InstanceLock.acquire(at: path)
    try #require(first != nil)
    let competing = try withExtendedLifetime(first) { try InstanceLock.acquire(at: path) }
    #expect(competing == nil)
    first = nil
    #expect(first == nil)
    #expect(FileManager.default.fileExists(atPath: path.path))
    #expect(try InstanceLock.acquire(at: path) != nil)
}

@Test func simultaneousLaunchesHaveExactlyOneOwner() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("instance.lock")
    let first = try probe(path), second = try probe(path)
    defer {
        for (process, input, _) in [first, second] {
            if process.isRunning { process.terminate(); process.waitUntilExit() }
            try? input.fileHandleForWriting.close()
        }
    }
    let responses = try [response(first.2), response(second.2)].sorted()
    #expect(responses == ["BUSY\n", "LOCKED\n"])
}

@Test func relaunchWaitsForActualProcessExit() throws {
    let old = Process(), input = Pipe()
    old.executableURL = URL(fileURLWithPath: "/bin/cat")
    old.standardInput = input; old.standardOutput = FileHandle.nullDevice
    try old.run()
    defer { if old.isRunning { old.terminate() }; try? input.fileHandleForWriting.close() }
    let monitor = try ProcessExitMonitor(pid: old.processIdentifier)
    let readyToOpen = DispatchSemaphore(value: 0)
    let failed = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        do { try monitor.wait(); readyToOpen.signal() }
        catch { failed.signal() }
    }
    #expect(readyToOpen.wait(timeout: .now() + 0.1) == .timedOut)
    #expect(old.isRunning)
    // Close stdin to let this isolated fixture exit normally.
    try input.fileHandleForWriting.close()
    #expect(readyToOpen.wait(timeout: .now() + 5) == .success)
    #expect(failed.wait(timeout: .now()) == .timedOut)
    old.waitUntilExit()
    // Exiting before monitor registration must also be handled without a delay.
    let exited = try ProcessExitMonitor(pid: old.processIdentifier)
    try exited.wait()
}
