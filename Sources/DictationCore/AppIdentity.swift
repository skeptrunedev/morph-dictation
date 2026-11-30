/// Shared by the app and CLI. The CLI must use the app's Keychain service,
/// not its own executable's Bundle.main identifier.
public enum AppIdentity {
    public static let bundleIdentifier = "com.morph.dictation"
}
