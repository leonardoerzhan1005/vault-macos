import SwiftData
import SwiftUI
import VaultModels
import VaultStore

/// Create or edit a server. The password goes straight to the Keychain; SwiftData never sees it.
struct ConnectionEditorView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \ConnectionFolder.name) private var folders: [ConnectionFolder]
    @Query(sort: \SSHKeyRecord.name) private var keys: [SSHKeyRecord]

    let connection: Connection?

    @State private var name = ""
    @State private var host = ""
    @State private var port = 22
    @State private var username = NSUserName()
    @State private var authType: AuthType = .password
    @State private var password = ""
    @State private var keyRef: UUID?
    @State private var folderID: UUID?
    @State private var tags = ""
    @State private var color: ColorTag = .none
    @State private var isProduction = false
    @State private var isFavorite = false
    @State private var notes = ""
    @State private var remoteStartPath = ""
    @State private var localStartPath = ""
    @State private var isSaving = false
    @State private var loaded = false

    private var isNew: Bool { connection == nil }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("My server"))
                    TextField("Host", text: $host, prompt: Text("example.com or 10.0.0.1"))
                    TextField("Port", value: $port, format: .number.grouping(.never))
                    TextField("User", text: $username)
                }

                Section("Authentication") {
                    Picker("Method", selection: $authType) {
                        ForEach(AuthType.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    switch authType {
                    case .password:
                        SecureField(
                            "Password", text: $password,
                            prompt: Text(isNew ? "Saved in the Keychain" : "Leave empty to keep the saved one"))
                    case .key:
                        Picker("Key", selection: $keyRef) {
                            Text("Choose…").tag(UUID?.none)
                            ForEach(keys) { key in
                                Label(key.name, systemImage: key.isSecureEnclave ? "cpu" : "key")
                                    .tag(Optional(key.id))
                            }
                        }
                        if keys.isEmpty {
                            Text("No keys yet. Import or generate one in Vault ▸ SSH Keys (⇧⌘K).")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    case .agent:
                        Text("Uses the identities offered by an SSH agent.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section("Organize") {
                    Picker("Folder", selection: $folderID) {
                        Text("None").tag(UUID?.none)
                        ForEach(folders) { Text($0.name).tag(Optional($0.id)) }
                    }
                    TextField("Tags", text: $tags, prompt: Text("Comma separated"))
                    Picker("Color", selection: $color) {
                        ForEach(ColorTag.allCases) { tag in
                            HStack { ColorDot(tag: tag); Text(tag.title) }.tag(tag)
                        }
                    }
                    Toggle("Production server", isOn: $isProduction)
                        .help("Shows a red bar in the session window and asks before destructive actions")
                    Toggle("Favorite", isOn: $isFavorite)
                }

                Section("Start Folders") {
                    TextField("Remote", text: $remoteStartPath, prompt: Text("Home folder"))
                    TextField("Local", text: $localStartPath, prompt: Text("~/"))
                }

                Section("Notes") {
                    TextEditor(text: $notes)
                        .frame(minHeight: 60)
                        .font(.body)
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                if !isNew, let connection {
                    Text("Created \(connection.createdAt.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid || isSaving)
            }
            .padding()
        }
        .frame(width: 520, height: 640)
        .onAppear(perform: load)
        .vaultErrorAlert(env)
        .onChange(of: isProduction) { _, production in
            if production && color == .none { color = .red }
        }
    }

    private var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !host.trimmingCharacters(in: .whitespaces).isEmpty
            && (1...65535).contains(port)
            && (authType != .key || keyRef != nil)
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let connection else { return }
        name = connection.name
        host = connection.host
        port = connection.port
        username = connection.username
        authType = connection.authType
        keyRef = connection.keyRef
        folderID = connection.folder?.id
        tags = connection.tags.joined(separator: ", ")
        color = connection.color
        isProduction = connection.isProduction
        isFavorite = connection.isFavorite
        notes = connection.notes
        remoteStartPath = connection.remoteStartPath
        localStartPath = connection.localStartPath
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        let target = connection ?? Connection(name: "", host: "", username: "")
        target.name = name.trimmingCharacters(in: .whitespaces)
        target.host = host.trimmingCharacters(in: .whitespaces)
        target.port = port
        target.username = username.trimmingCharacters(in: .whitespaces)
        target.authType = authType
        target.keyRef = authType == .key ? keyRef : nil
        target.folder = folders.first { $0.id == folderID }
        target.tags = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        target.color = color
        target.isProduction = isProduction
        target.isFavorite = isFavorite
        target.notes = notes
        target.remoteStartPath = remoteStartPath.trimmingCharacters(in: .whitespaces)
        target.localStartPath = localStartPath.trimmingCharacters(in: .whitespaces)
        if isNew { context.insert(target) }

        do {
            if authType == .password, !password.isEmpty {
                try await env.secrets.setPassword(password, for: target.id)
            } else if authType != .password {
                try await env.secrets.removePassword(for: target.id)
            }
            try context.save()
            password = ""
            dismiss()
        } catch {
            env.present(error, title: "Could not save the server")
        }
    }
}
