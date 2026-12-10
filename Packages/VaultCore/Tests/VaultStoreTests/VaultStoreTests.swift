import Foundation
import SwiftData
import Testing
import VaultModels
@testable import VaultStore

@MainActor
struct VaultStoreTests {
    @Test func insertAndFetchConnectionWithFolder() throws {
        let container = try VaultDatabase.makeContainer(inMemory: true)
        let context = container.mainContext
        let folder = ConnectionFolder(name: "Work")
        context.insert(folder)
        let connection = Connection(
            name: "prod-web", host: "web.example.com", username: "deploy",
            authType: .key, folder: folder, tags: ["web", "prod"], color: .red, isProduction: true)
        context.insert(connection)
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<Connection>())
        #expect(fetched.count == 1)
        let item = try #require(fetched.first)
        #expect(item.authType == .key)
        #expect(item.color == .red)
        #expect(item.folder?.name == "Work")
        #expect(folder.connections.count == 1)
        #expect(item.address == "deploy@web.example.com")
    }

    @Test func deletingFolderKeepsConnections() throws {
        let container = try VaultDatabase.makeContainer(inMemory: true)
        let context = container.mainContext
        let folder = ConnectionFolder(name: "Old")
        let connection = Connection(name: "a", host: "a.example", port: 2222, username: "root", folder: folder)
        context.insert(folder)
        context.insert(connection)
        try context.save()
        context.delete(folder)
        try context.save()
        let remaining = try context.fetch(FetchDescriptor<Connection>())
        #expect(remaining.count == 1)
        #expect(remaining.first?.folder == nil)
        #expect(remaining.first?.address == "root@a.example:2222")
    }
}
