import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import VaultImport
import VaultModels
import VaultStore

/// Import hosts from an ssh config file the user picks (sandbox: no silent access to ~/.ssh).
struct SSHConfigImportView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var existing: [Connection]

    @State private var isPicking = true
    @State private var drafts: [ConnectionDraft] = []
    @State private var selected: Set<String> = []
    @State private var notes: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if drafts.isEmpty {
                ContentUnavailableView {
                    Label("Import SSH Config", systemImage: "doc.text")
                } description: {
                    Text("Choose your ~/.ssh/config file. Press ⇧⌘. in the file dialog to show the hidden .ssh folder.")
                } actions: {
                    Button("Choose File…") { isPicking = true }
                }
            } else {
                Table(drafts) {
                    TableColumn("") { draft in
                        Toggle("", isOn: binding(for: draft.alias)).labelsHidden()
                            .disabled(isDuplicate(draft))
                    }
                    .width(24)
                    TableColumn("Alias") { draft in
                        Text(draft.alias).foregroundStyle(isDuplicate(draft) ? .secondary : .primary)
                    }
                    TableColumn("Address") { draft in Text("\(draft.username)@\(draft.host):\(draft.port)") }
                    TableColumn("Auth") { draft in Text(draft.authType.title) }
                    TableColumn("Note") { draft in
                        Text(note(for: draft)).foregroundStyle(.secondary)
                    }
                }
                if !notes.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(notes, id: \.self) { Text($0) }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding([.horizontal, .top])
                }
            }
            Divider().padding(.top, 8)
            HStack {
                if !drafts.isEmpty { Text("\(selected.count) of \(drafts.count) selected").foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import") { importSelected() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty)
            }
            .padding()
        }
        .frame(width: 720, height: 440)
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.data, .text, .item]) { load($0) }
        .fileDialogMessage("Choose ~/.ssh/config (press ⇧⌘. to show hidden folders)")
        .vaultErrorAlert(env)
    }

    private func binding(for alias: String) -> Binding<Bool> {
        Binding(
            get: { selected.contains(alias) },
            set: { if $0 { selected.insert(alias) } else { selected.remove(alias) } })
    }

    private func isDuplicate(_ draft: ConnectionDraft) -> Bool {
        existing.contains { $0.host == draft.host && $0.port == draft.port && $0.username == draft.username }
    }

    private func note(for draft: ConnectionDraft) -> String {
        if isDuplicate(draft) { return "Already in Vault" }
        var parts: [String] = []
        if !draft.identityFiles.isEmpty { parts.append("Import key \(draft.identityFiles[0]) in SSH Keys") }
        if let jump = draft.proxyJump { parts.append("ProxyJump \(jump) not supported yet") }
        return parts.joined(separator: " · ")
    }

    private func load(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let text = try String(contentsOf: url, encoding: .utf8)
            let config = SSHConfigParser.parse(text)
            drafts = SSHConfigImporter.drafts(from: config, defaultUser: NSUserName())
            selected = Set(drafts.filter { !isDuplicate($0) }.map(\.alias))
            notes = config.warnings
            if !config.includes.isEmpty {
                notes.append("Include files are not read: \(config.includes.joined(separator: ", ")). Import them separately.")
            }
            if drafts.isEmpty {
                env.presentedError = PresentedError(title: "No hosts found", message: "The file has no Host entries without wildcards.")
            }
        } catch {
            env.present(error, title: "Cannot read the file")
        }
    }

    private func importSelected() {
        for draft in drafts where selected.contains(draft.alias) && !isDuplicate(draft) {
            context.insert(Connection(
                name: draft.alias, host: draft.host, port: draft.port, username: draft.username,
                authType: draft.authType == .key ? .key : draft.authType,
                notes: draft.identityFiles.isEmpty ? "" : "IdentityFile: \(draft.identityFiles.joined(separator: ", "))"))
        }
        do {
            try context.save()
            dismiss()
        } catch {
            env.present(error, title: "Import failed")
        }
    }
}
