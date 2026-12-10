import AppKit
import SwiftUI
import VaultModels

/// NSTableView-based file list: view recycling keeps 10 000+ rows smooth, which SwiftUI's
/// Table/List cannot guarantee on macOS 14.
struct FileTableView: NSViewRepresentable {
    var items: [RemoteItem]
    @Binding var selection: Set<RemotePath>
    @Binding var sort: FileSort
    var onOpen: (RemoteItem) -> Void
    var onGoUp: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = KeyboardTableView()
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.allowsColumnResizing = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.rowHeight = 22
        table.intercellSpacing = NSSize(width: 6, height: 2)
        table.autosaveName = "VaultFileTable"
        table.autosaveTableColumns = true
        table.setAccessibilityLabel("Files")

        for column in FileColumn.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            tableColumn.title = column.title
            tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: true)
            switch column {
            case .name: tableColumn.width = 320; tableColumn.minWidth = 120
            case .size: tableColumn.width = 80; tableColumn.minWidth = 50
            case .modified: tableColumn.width = 150; tableColumn.minWidth = 80
            case .permissions: tableColumn.width = 90; tableColumn.minWidth = 70
            case .owner: tableColumn.width = 80; tableColumn.minWidth = 50
            }
            table.addTableColumn(tableColumn)
        }
        table.sortDescriptors = [NSSortDescriptor(key: sort.column.rawValue, ascending: sort.ascending)]

        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.doubleClicked(_:))
        table.onOpenSelection = { [weak coordinator = context.coordinator] in coordinator?.openSelection() }
        table.onGoUp = { [weak coordinator = context.coordinator] in coordinator?.parent.onGoUp() }
        context.coordinator.tableView = table

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        let previous = coordinator.parent.items
        coordinator.parent = self
        guard let table = coordinator.tableView else { return }
        if previous != items {
            coordinator.isApplyingUpdate = true
            table.reloadData()
            coordinator.restoreSelection()
            coordinator.isApplyingUpdate = false
        } else if coordinator.selectedPaths() != selection {
            coordinator.isApplyingUpdate = true
            coordinator.restoreSelection()
            coordinator.isApplyingUpdate = false
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: FileTableView
        weak var tableView: NSTableView?
        var isApplyingUpdate = false

        private static let sizeFormatter: ByteCountFormatter = {
            let f = ByteCountFormatter()
            f.countStyle = .file
            return f
        }()
        private static let dateFormatter: DateFormatter = {
            let f = DateFormatter()
            f.dateStyle = .medium
            f.timeStyle = .short
            f.doesRelativeDateFormatting = true
            return f
        }()

        init(_ parent: FileTableView) { self.parent = parent }

        func numberOfRows(in tableView: NSTableView) -> Int { parent.items.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, row < parent.items.count,
                  let column = FileColumn(rawValue: tableColumn.identifier.rawValue) else { return nil }
            let item = parent.items[row]
            let cell = cellView(in: tableView, column: column)
            switch column {
            case .name:
                cell.textField?.stringValue = item.name
                cell.imageView?.image = IconCache.shared.icon(for: item)
                cell.textField?.textColor = item.isHidden ? .secondaryLabelColor : .labelColor
            case .size:
                cell.textField?.stringValue = item.isDirectoryLike ? "--" : Self.sizeFormatter.string(fromByteCount: item.size)
            case .modified:
                cell.textField?.stringValue = item.modified.map(Self.dateFormatter.string(from:)) ?? ""
            case .permissions:
                cell.textField?.stringValue = item.permissions.map { "\($0)" } ?? ""
            case .owner:
                cell.textField?.stringValue = item.owner ?? ""
            }
            return cell
        }

        private func cellView(in tableView: NSTableView, column: FileColumn) -> NSTableCellView {
            let identifier = NSUserInterfaceItemIdentifier("cell-\(column.rawValue)")
            if let reused = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView {
                return reused
            }
            let cell = NSTableCellView()
            cell.identifier = identifier
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = .byTruncatingMiddle
            text.translatesAutoresizingMaskIntoConstraints = false
            if column == .size || column == .permissions {
                text.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize + 1, weight: .regular)
            }
            if column == .size { text.alignment = .right }
            cell.addSubview(text)
            cell.textField = text
            if column == .name {
                let image = NSImageView()
                image.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(image)
                cell.imageView = image
                NSLayoutConstraint.activate([
                    image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    image.widthAnchor.constraint(equalToConstant: 16),
                    image.heightAnchor.constraint(equalToConstant: 16),
                    text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
                ])
            } else {
                text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
            }
            NSLayoutConstraint.activate([
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key,
                  let column = FileColumn(rawValue: key) else { return }
            parent.sort = FileSort(column: column, ascending: descriptor.ascending)
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isApplyingUpdate else { return }
            parent.selection = selectedPaths()
        }

        func selectedPaths() -> Set<RemotePath> {
            guard let tableView else { return [] }
            return Set(tableView.selectedRowIndexes.compactMap { $0 < parent.items.count ? parent.items[$0].path : nil })
        }

        func restoreSelection() {
            guard let tableView else { return }
            var indexes = IndexSet()
            for (index, item) in parent.items.enumerated() where parent.selection.contains(item.path) {
                indexes.insert(index)
            }
            tableView.selectRowIndexes(indexes, byExtendingSelection: false)
        }

        @objc func doubleClicked(_ sender: NSTableView) {
            let row = sender.clickedRow
            guard row >= 0, row < parent.items.count else { return }
            parent.onOpen(parent.items[row])
        }

        func openSelection() {
            guard let tableView, tableView.selectedRowIndexes.count == 1,
                  let row = tableView.selectedRowIndexes.first, row < parent.items.count else { return }
            parent.onOpen(parent.items[row])
        }
    }
}

/// Finder-style keys: ⌘↓ opens, ⌘↑ goes to the enclosing folder.
final class KeyboardTableView: NSTableView {
    var onOpenSelection: (@MainActor () -> Void)?
    var onGoUp: (@MainActor () -> Void)?

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) {
            switch event.keyCode {
            case 125: onOpenSelection?(); return   // ↓
            case 126: onGoUp?(); return            // ↑
            default: break
            }
        }
        super.keyDown(with: event)
    }
}
