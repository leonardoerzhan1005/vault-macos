import os

/// Central loggers. Rule: hosts, usernames and paths are logged with `privacy: .private`;
/// secrets (passwords, passphrases, key material) are never logged at all.
public enum Log {
    public static let subsystem = "dev.vault"
    public static let vault = Logger(subsystem: subsystem, category: "vault")
    public static let keychain = Logger(subsystem: subsystem, category: "keychain")
    public static let keys = Logger(subsystem: subsystem, category: "keys")
    public static let store = Logger(subsystem: subsystem, category: "store")
    public static let importer = Logger(subsystem: subsystem, category: "import")
    public static let network = Logger(subsystem: subsystem, category: "network")
    public static let transfers = Logger(subsystem: subsystem, category: "transfers")
}
