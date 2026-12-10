import Foundation

/// Identifiers that come from Info.plist (filled from build settings), so that
/// the app and the future File Provider extension agree on them.
public enum AppIdentifiers {
    /// App Group id, e.g. "ABCDE12345.dev.vault". Nil in unsigned/test builds.
    public static var appGroup: String? {
        value(for: "VaultAppGroup")
    }

    /// Keychain access group, e.g. "ABCDE12345.dev.vault.shared". Nil in unsigned/test builds.
    public static var keychainAccessGroup: String? {
        value(for: "VaultKeychainAccessGroup")
    }

    private static func value(for key: String) -> String? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String else { return nil }
        // Unsigned builds leave DEVELOPMENT_TEAM empty, which yields ".dev.vault".
        guard !raw.isEmpty, !raw.hasPrefix("."), !raw.contains("$(") else { return nil }
        return raw
    }
}
