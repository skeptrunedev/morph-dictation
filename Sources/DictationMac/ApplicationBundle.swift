import Foundation
import DictationCore

/// Validate the installed application's identity and resource layout before
/// constructing services that rely on the current application domain.
public struct ApplicationBundle: Sendable {
    public let url: URL
    public let executableURL: URL
    public let iconURL: URL
    public let relaunchHelperURL: URL

    public static func validate(_ bundle: Bundle = .main) throws -> Self {
        guard bundle.bundleURL.pathExtension == "app",
              bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL" else {
            throw invalid("Run Morph Dictation from its .app bundle, not the SwiftPM executable")
        }
        guard bundle.bundleIdentifier == AppIdentity.bundleIdentifier else {
            throw invalid("Expected bundle identifier \(AppIdentity.bundleIdentifier), found \(bundle.bundleIdentifier ?? "none")")
        }
        guard let executable = bundle.executableURL,
              executable.lastPathComponent == "MorphDictation",
              FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw invalid("The MorphDictation executable is missing or incorrectly named")
        }
        let helper = bundle.bundleURL.appendingPathComponent("Contents/Helpers/MorphDictationRelaunch")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw invalid("The MorphDictationRelaunch helper is missing from Contents/Helpers")
        }
        guard bundle.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true else {
            throw invalid("LSUIElement must be enabled for the menu bar app")
        }
        guard let usage = bundle.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") as? String,
              !usage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw invalid("NSMicrophoneUsageDescription is missing")
        }
        guard let iconName = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
              !iconName.isEmpty,
              let icon = bundle.url(forResource: (iconName as NSString).deletingPathExtension, withExtension: "icns"),
              FileManager.default.isReadableFile(atPath: icon.path) else {
            throw invalid("The app icon declared in Info.plist is missing from Contents/Resources")
        }
        return Self(url: bundle.bundleURL, executableURL: executable, iconURL: icon, relaunchHelperURL: helper)
    }

    private static func invalid(_ reason: String) -> DictationError {
        .local("Invalid app bundle: \(reason). Reinstall using scripts/install.sh.", code: "invalid_app_bundle")
    }
}
