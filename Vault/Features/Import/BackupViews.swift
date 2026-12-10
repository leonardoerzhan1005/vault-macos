import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import VaultImport
import VaultModels
import VaultSecurity
import VaultStore

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw VaultError.backupCorrupted }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Export: AES-GCM with a key derived from the backup password (PBKDF2, 600k iterations).
struct BackupExportView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @Query private var connections: [Connection]
    @Query private var folders: [ConnectionFolder]
    @Query private var keys: [SSHKeyRecord]

    @State private var password = ""
    @State private var confirmation = ""
    @State private var includeSecrets = true
    @State private var isWorking = false
    @State private var document: BackupDocument?
    @State private var isExporting = false

    var body: some View {
        Form {
            Section {
                SecureField("Backup password", text: $password)
                SecureField("Repeat password", text: $confirmation)
                if !password.isEmpty, password.count < 10 {
                    Text("Use at least 10 characters.").font(.caption).foregroundStyle(.orange)
                }
            } footer: {
                Text("Without this password the backup cannot be opened. Vault does not store it.")
            }
            Section {
                Toggle("Include passwords and imported private keys", isOn: $includeSecrets)
                Text("Secure Enclave keys are never exported: only their public part is saved.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text("\(connections.count) servers, \(keys.count) keys").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Export…") { Task { await prepare() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.count < 10 || password != confirmation || isWorking)
            }
            .padding()
        }
        .fileExporter(
            isPresented: $isExporting, document: document, contentType: .json,
            defaultFilename: "Vault Backup \(Date.now.formatted(.iso8601.year().month().day())).json"
        ) { result in
            if case .failure(let error) = result { env.present(error, title: "Export failed") } else { dismiss() }
        }
        .vaultErrorAlert(env)
    }

    private func prepare() async {
        isWorking = true
        defer { isWorking = false }
        do {
            var entries: [BackupArchive.ConnectionEntry] = []
            for c in connections {
                var secret: String?
                if includeSecrets, c.authType == .password {
                    secret = try await env.secrets.password(for: c.id, reason: "export your passwords")
                }
                entries.append(.init(
                    id: c.id, name: c.name, host: c.host, port: c.port, username: c.username,
                    authType: c.authType, keyRef: c.keyRef, folderID: c.folder?.id, tags: c.tags,
                    color: c.color, notes: c.notes, isProduction: c.isProduction, isFavorite: c.isFavorite,
                    remoteStartPath: c.remoteStartPath, localStartPath: c.localStartPath, password: secret))
            }
            var keyEntries: [BackupArchive.KeyEntry] = []
            for key in keys {
                var material: SSHPrivateKeyMaterial?
                if includeSecrets, !key.isSecureEnclave {
                    material = try await env.keys.material(for: key.id, reason: "export your keys")
                }
                keyEntries.append(.init(
                    id: key.id, name: key.name, publicKey: key.publicKey,
                    fingerprint: key.fingerprint, material: material))
            }
            let archive = BackupArchive(
                folders: folders.map { .init(id: $0.id, name: $0.name, sortIndex: $0.sortIndex) },
                connections: entries, keys: keyEntries)
            let pw = password
            let sealed = try await Task.detached(priority: .userInitiated) {
                try archive.sealed(password: pw)
            }.value
            document = BackupDocument(data: sealed)
            isExporting = true
        } catch {
            env.present(error, title: "Export failed")
        }
    }
}

struct BackupImportView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var connections: [Connection]
    @Query private var folders: [ConnectionFolder]
    @Query private var keys: [SSHKeyRecord]

    @State private var isPicking = true
    @State private var fileData: Data?
    @State private var password = ""
    @State private var isWorking = false
    @State private var result: String?

    var body: some View {
        Form {
            if fileData == nil {
                Button("Choose Backup File…") { isPicking = true }
            } else {
                SecureField("Backup password", text: $password)
                Text("Existing servers and keys with the same identity are kept as they are.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let result { Text(result).foregroundStyle(.secondary) }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                Button(result == nil ? "Cancel" : "Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import") { Task { await restore() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(fileData == nil || password.isEmpty || isWorking || result != nil)
            }
            .padding()
        }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.json, .data]) { picked in
            do {
                let url = try picked.get()
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                fileData = try Data(contentsOf: url)
            } catch {
                env.present(error, title: "Cannot read the file")
            }
        }
        .vaultErrorAlert(env)
    }

    private func restore() async {
        guard let fileData else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let pw = password
            let archive = try await Task.detached(priority: .userInitiated) {
                try BackupArchive.open(fileData, password: pw)
            }.value

            var folderByID = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
            for entry in archive.folders where folderByID[entry.id] == nil {
                let folder = ConnectionFolder(id: entry.id, name: entry.name, sortIndex: entry.sortIndex)
                context.insert(folder)
                folderByID[entry.id] = folder
            }

            let knownKeys = Set(keys.map(\.id))
            var addedKeys = 0
            for entry in archive.keys where !knownKeys.contains(entry.id) {
                guard let material = entry.material else { continue }  // Secure Enclave keys stay on their Mac
                try await env.keys.restore(material, id: entry.id)
                context.insert(SSHKeyRecord(
                    id: entry.id, name: entry.name, algorithm: material.keyType,
                    publicKey: entry.publicKey, fingerprint: entry.fingerprint, isSecureEnclave: false))
                addedKeys += 1
            }

            let knownConnections = Set(connections.map(\.id))
            var addedConnections = 0
            for entry in archive.connections where !knownConnections.contains(entry.id) {
                let connection = Connection(
                    id: entry.id, name: entry.name, host: entry.host, port: entry.port, username: entry.username,
                    authType: entry.authType, keyRef: entry.keyRef, folder: entry.folderID.flatMap { folderByID[$0] },
                    tags: entry.tags, color: entry.color, notes: entry.notes, isProduction: entry.isProduction,
                    isFavorite: entry.isFavorite, remoteStartPath: entry.remoteStartPath,
                    localStartPath: entry.localStartPath)
                context.insert(connection)
                if let secret = entry.password {
                    try await env.secrets.setPassword(secret, for: entry.id)
                }
                addedConnections += 1
            }
            try context.save()
            password = ""
            result = "Imported \(addedConnections) servers and \(addedKeys) keys."
        } catch {
            env.present(error, title: "Import failed")
        }
    }
}
