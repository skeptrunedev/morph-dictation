import Foundation
import DictationMac

// Test-only subprocess: no app bundle, NSApplication, UI, or production paths.
guard CommandLine.arguments.count == 2 else { exit(2) }
do {
    guard let lease = try InstanceLock.acquire(at: URL(fileURLWithPath: CommandLine.arguments[1])) else {
        FileHandle.standardOutput.write(Data("BUSY\n".utf8))
        exit(0)
    }
    withExtendedLifetime(lease) {
        FileHandle.standardOutput.write(Data("LOCKED\n".utf8))
        _ = FileHandle.standardInput.readDataToEndOfFile()
    }
} catch { fputs("\(error)\n", stderr); exit(1) }
