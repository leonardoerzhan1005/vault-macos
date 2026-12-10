import SwiftUI
import VaultModels

/// chmod dialog: checkboxes and the octal value stay in sync.
struct PermissionsSheet: View {
    let items: [RemoteItem]
    let onApply: (FilePermissions) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var mode: FilePermissions
    @State private var octal: String

    init(items: [RemoteItem], onApply: @escaping (FilePermissions) -> Void) {
        self.items = items
        self.onApply = onApply
        let initial = FilePermissions(rawValue: (items.first?.permissions?.rawValue ?? 0o644) & 0o777)
        _mode = State(initialValue: initial)
        _octal = State(initialValue: initial.octal)
    }

    private let rows: [(String, UInt32)] = [("Owner", 6), ("Group", 3), ("Others", 0)]
    private let columns: [(String, UInt32)] = [("Read", 4), ("Write", 2), ("Execute", 1)]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(items.count == 1 ? "Permissions for “\(items[0].name)”" : "Permissions for \(items.count) items")
                .font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow {
                    Text("")
                    ForEach(columns, id: \.0) { Text($0.0).font(.caption).foregroundStyle(.secondary) }
                }
                ForEach(rows, id: \.0) { row in
                    GridRow {
                        Text(row.0)
                        ForEach(columns, id: \.0) { column in
                            Toggle("", isOn: bit(column.1 << row.1))
                                .labelsHidden()
                                .accessibilityLabel("\(row.0) \(column.0)")
                        }
                    }
                }
            }
            HStack {
                Text("Numeric")
                TextField("644", text: $octal)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 70)
                    .onChange(of: octal) { _, value in
                        if let parsed = FilePermissions(octal: value), parsed.rawValue <= 0o777 { mode = parsed }
                    }
                Text(mode.description).font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    onApply(mode)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(FilePermissions(octal: octal) == nil)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func bit(_ value: UInt32) -> Binding<Bool> {
        Binding(
            get: { mode.has(value) },
            set: {
                mode.set(value, $0)
                octal = mode.octal
            })
    }
}
