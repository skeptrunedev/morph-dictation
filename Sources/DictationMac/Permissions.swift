import AppKit
import AVFoundation
import ApplicationServices

@MainActor public final class Permissions: ObservableObject {
    @Published public private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published public private(set) var accessibility = AXIsProcessTrusted()
    @Published public private(set) var inputMonitoring = CGPreflightListenEventAccess()
    @Published public var needsInputMonitoring = false
    public var changed: (() -> Void)?
    private var timer: Timer?
    public init() {}
    public var ready: Bool { microphone == .authorized && accessibility }
    public func startPolling() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }
    public func refresh() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio), ax = AXIsProcessTrusted(), input = CGPreflightListenEventAccess()
        let didChange = mic != microphone || ax != accessibility || input != inputMonitoring
        microphone = mic; accessibility = ax; inputMonitoring = input
        if didChange { changed?() }
    }
    public func requestMicrophone() {
        refresh()
        guard microphone != .authorized else { return }
        if microphone == .denied || microphone == .restricted { openPrivacy("Microphone"); return }
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in Task { @MainActor in self?.refresh() } }
    }
    public func requestAccessibility() {
        refresh()
        guard !accessibility else { return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openPrivacy("Accessibility")
    }
    public func requestInputMonitoring() {
        refresh()
        guard !inputMonitoring else { return }
        _ = CGRequestListenEventAccess()
        openPrivacy("ListenEvent")
    }
    public func openPrivacy(_ name: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(name)") { NSWorkspace.shared.open(url) }
    }
}
