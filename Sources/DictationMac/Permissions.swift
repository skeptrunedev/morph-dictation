import AppKit
import AVFoundation
import ApplicationServices
import DictationCore

public enum AccessibilityRepairState: Equatable { case idle, resetting, failed(String) }

@MainActor public final class Permissions: ObservableObject {
    @Published public private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published public private(set) var accessibility = AXIsProcessTrusted()
    @Published public private(set) var repairState = AccessibilityRepairState.idle {
        didSet { if repairState != oldValue { changed?() } }
    }
    public var changed: (() -> Void)?
    private var timer: Timer?
    public init() {}
    public var ready: Bool { microphone == .authorized && accessibility }
    public var isRepairing: Bool { repairState == .resetting }
    public func startPolling() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        self.timer = timer; RunLoop.main.add(timer, forMode: .common)
    }
    public func refresh() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio), ax = AXIsProcessTrusted()
        let didChange = mic != microphone || ax != accessibility
        microphone = mic; accessibility = ax
        if ax { repairState = .idle }
        if didChange { changed?() }
    }
    /// GUI launches only. Headless bundle/key checks never reset or prompt.
    public func recoverAccessibility(buildIdentifier: String, defaults: UserDefaults = .standard) async -> String? {
        let previous = defaults.string(forKey: "accessibility.lastLaunchBuildIdentifier")
        defaults.set(buildIdentifier, forKey: "accessibility.lastLaunchBuildIdentifier")
        guard let previous, previous != buildIdentifier, !AXIsProcessTrusted() else { return nil }
        repairState = .resetting
        var failure: String?
        do {
            try await Task.detached(priority: .utility) {
                let process = Process(), output = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
                process.arguments = ["reset", "Accessibility", AppIdentity.bundleIdentifier]
                process.standardOutput = output; process.standardError = output
                try process.run()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else {
                    let detail = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    throw DictationError.local("Accessibility reset failed (\(process.terminationStatus)): \(detail)", code: "accessibility_reset_failed")
                }
            }.value
            repairState = .idle
        } catch {
            failure = error.localizedDescription; repairState = .failed(error.localizedDescription)
        }
        requestAccessibility()
        return failure
    }
    public func requestMicrophone() {
        refresh()
        guard microphone != .authorized else { return }
        let previouslyDenied = microphone == .denied || microphone == .restricted
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            Task { @MainActor in
                self?.refresh()
                if !granted, previouslyDenied { self?.openPrivacy("Microphone") }
            }
        }
    }
    public func requestAccessibility() {
        refresh()
        guard !accessibility, !isRepairing else { return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openPrivacy("Accessibility")
    }
    public func openPrivacy(_ name: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(name)") { NSWorkspace.shared.open(url) }
    }
}
