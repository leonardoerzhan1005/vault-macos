import Foundation
import SwiftData
import VaultModels

public enum VaultDatabase {
    public static var schema: Schema {
        Schema([
            Connection.self,
            ConnectionFolder.self,
            SSHKeyRecord.self,
            FolderBookmark.self,
            RecentPath.self,
        ])
    }

    /// Store location: the App Group container when the build is signed (so the
    /// File Provider extension can read it later), otherwise Application Support.
    public static func storeURL(appGroup: String? = AppIdentifiers.appGroup) -> URL {
        let fm = FileManager.default
        let base: URL
        if let appGroup, let group = fm.containerURL(forSecurityApplicationGroupIdentifier: appGroup) {
            base = group.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        } else {
            base = URL.applicationSupportDirectory.appending(path: "Vault", directoryHint: .isDirectory)
        }
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appending(path: "Vault.store")
    }

    public static func makeContainer(inMemory: Bool = false) throws -> ModelContainer {
        let configuration: ModelConfiguration
        if inMemory {
            configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        } else {
            configuration = ModelConfiguration(schema: schema, url: storeURL())
        }
        return try ModelContainer(for: schema, configurations: [configuration])
    }
}
