import SwiftUI
import VaultModels
import VaultTransfers

/// "“index.html” already exists": replace, skip, keep both, replace if newer; optionally for all.
struct ConflictSheet: View {
    let conflict: TransferConflict
    let onAnswer: (ConflictResolution) -> Void
    @State private var applyToAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "doc.on.doc.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("“\(conflict.source.name)” already exists").font(.headline)
                    Text("An item with this name is already in “\(conflict.existing.path.parent.string)” on \(conflict.destinationLabel).")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    Text("New").foregroundStyle(.secondary)
                    Text(describe(conflict.source))
                }
                GridRow {
                    Text("Existing").foregroundStyle(.secondary)
                    Text(describe(conflict.existing))
                }
            }
            .font(.callout)
            Toggle("Apply to all conflicts in this transfer", isOn: $applyToAll)
            HStack {
                Button("Skip") { answer(.skip) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Keep Both") { answer(.keepBoth) }
                Button("Replace If Newer") { answer(.replaceIfNewer) }
                Button("Replace") { answer(.replace) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500)
        .interactiveDismissDisabled()
    }

    private func answer(_ action: ConflictAction) {
        onAnswer(ConflictResolution(action: action, applyToAll: applyToAll))
    }

    private func describe(_ item: RemoteItem) -> String {
        let kind = item.isDirectoryLike ? "Folder" : TransferFormat.bytes(item.size)
        guard let date = item.modified else { return kind }
        return "\(kind), modified \(date.formatted(date: .abbreviated, time: .shortened))"
    }
}
