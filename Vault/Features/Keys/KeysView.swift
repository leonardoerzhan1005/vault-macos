import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import VaultModels
import VaultSecurity
import VaultStore

/// SSH key manager: import OpenSSH keys, generate Secure Enclave keys, copy public keys.
struct KeysView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \SSHKeyRecord.createdAt) private var keys: [SSHKeyRecord]
    @Query private var connections: [Connection]

    @State private var selection: UUID?
    @State private var isImporting = false
    @State private var pendingImport: PendingImport?
    @State private var isNamingNewKey = false
    @State private var newKeyName = "Vault Secure Enclave key"
    @State private var pendingDelete: SSHKeyRecord?

    struct PendingImport: Identifiable {
        let id = UUID()
        let contents: String
        let suggestedName: String
        let needsPassphrase: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                List(selection: $selection) {
                    ForEach(keys) { key in
                        Label {
                            VStack(alignment: .leading) {
                                Text(key.name)
                                Text(key.algorithm).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: key.isSecureEnclave ? "cpu" : "key")
                        }
                        .tag(key.id)
                        .contextMenu {
                            Button("Copy Public Key") { env.clipboard.copy(key.publicKey) }
                            Button("Delete…", role: .destructive) { pendingDelete = key }
                        }
                    }
                }
                .frame(minWidth: 220, idealWidth: 240)
                .overlay {
                    if keys.isEmpty {
                        ContentUnavailableView("No Keys", systemImage: "key",
                                               description: Text("Import an OpenSSH key or generate one in the Secure Enclave."))
                    }
                }

                Group {
                    if let key = keys.first(where: { $0.id == selection }) {
                        KeyDetailView(key: key, usedBy: connections.filter { $0.keyRef == key.id }.map(\.name))
                    } else {
                        Text("Select a key").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(minWidth: 380)
            }
            Divider()
            HStack {
                Button("Import…") { isImporting = true }
                Button("Generate in Secure Enclave…") { isNamingNewKey = true }
                    .help("Creates a P-256 key that never leaves this Mac. Every use asks for Touch ID.")
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 760, height: 460)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.data, .item]) { result in
            handlePicked(result)
        }
        .fileDialogMessage("Choose a private key, e.g. ~/.ssh/id_ed25519. Press ⇧⌘. to show hidden folders.")
        .sheet(item: $pendingImport) { pending in
            KeyImportSheet(pending: pending) { name, passphrase in
                await importKey(pending.contents, name: name, passphrase: passphrase)
            }
        }
        .alert("New Secure Enclave Key", isPresented: $isNamingNewKey) {
            TextField("Name", text: $newKeyName)
            Button("Generate") { Task { await generateKey() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The private key cannot be exported or backed up. Keep another way into your servers.")
        }
        .confirmationDialog(
            "Delete key “\(pendingDelete?.name ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { if let key = pendingDelete { Task { await delete(key) } } }
        } message: {
            Text(pendingDelete?.isSecureEnclave == true
                 ? "A Secure Enclave key is gone forever once deleted."
                 : "The private key is removed from the Keychain. The original file is not touched.")
        }
        .vaultErrorAlert(env)
    }

    private func handlePicked(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let contents = try String(contentsOf: url, encoding: .utf8)
            let encrypted = try OpenSSHKeyParser.isEncrypted(contents)
            pendingImport = PendingImport(
                contents: contents, suggestedName: url.lastPathComponent, needsPassphrase: encrypted)
        } catch {
            env.present(error, title: "Cannot import this file")
        }
    }

    /// Returns an error message to show in the sheet, or nil on success.
    private func importKey(_ contents: String, name: String, passphrase: String?) async -> String? {
        do {
            let info = try await env.keys.importOpenSSHKey(contents: contents, passphrase: passphrase, name: name)
            insert(info)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func generateKey() async {
        do {
            let info = try await env.keys.generateSecureEnclaveKey(name: newKeyName)
            insert(info)
        } catch {
            env.present(error, title: "Could not create the key")
        }
    }

    private func insert(_ info: SSHKeyInfo) {
        let record = SSHKeyRecord(
            id: info.id, name: info.name, algorithm: info.algorithm,
            publicKey: info.publicKey.openSSHLine, fingerprint: info.fingerprint,
            isSecureEnclave: info.isSecureEnclave)
        context.insert(record)
        try? context.save()
        selection = info.id
    }

    private func delete(_ key: SSHKeyRecord) async {
        let id = key.id
        do {
            try await env.keys.delete(id)
            for connection in connections where connection.keyRef == id { connection.keyRef = nil }
            context.delete(key)
            try context.save()
            if selection == id { selection = nil }
        } catch {
            env.present(error, title: "Could not delete the key")
        }
    }
}

struct KeyDetailView: View {
    @Environment(AppEnvironment.self) private var env
    let key: SSHKeyRecord
    let usedBy: [String]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Image(systemName: key.isSecureEnclave ? "cpu" : "key").font(.title)
                    VStack(alignment: .leading) {
                        Text(key.name).font(.title3.weight(.semibold))
                        Text(key.isSecureEnclave ? "Secure Enclave · not exportable" : "Stored in Keychain · Touch ID")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Type", value: key.algorithm)
                LabeledContent("Fingerprint") {
                    Text(key.fingerprint).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }
                if !usedBy.isEmpty {
                    LabeledContent("Used by", value: usedBy.joined(separator: ", "))
                }
                Text("Public key").font(.headline)
                Text(key.publicKey)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                HStack {
                    Button("Copy Public Key") { env.clipboard.copy(key.publicKey) }
                    Button("Install on Server…") {}
                        .disabled(true)
                        .help("ssh-copy-id style install arrives with SFTP sessions")
                }
            }
            .padding()
        }
    }
}

struct KeyImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let pending: KeysView.PendingImport
    let onImport: @MainActor (String, String?) async -> String?

    @State private var name = ""
    @State private var passphrase = ""
    @State private var error: String?
    @State private var isWorking = false

    var body: some View {
        Form {
            TextField("Name", text: $name)
            if pending.needsPassphrase {
                SecureField("Passphrase", text: $passphrase)
                Text("The decrypted key is stored in the Keychain behind Touch ID, so you will not need the passphrase again.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error {
                Text(error).foregroundStyle(.red).font(.callout)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import") {
                    Task {
                        isWorking = true
                        error = await onImport(name, pending.needsPassphrase ? passphrase : nil)
                        isWorking = false
                        if error == nil { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.isEmpty || isWorking || (pending.needsPassphrase && passphrase.isEmpty))
            }
            .padding()
        }
        .onAppear { name = pending.suggestedName }
    }
}
