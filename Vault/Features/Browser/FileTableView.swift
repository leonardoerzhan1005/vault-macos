import AppKit
import Quartz
import SwiftUI
import VaultModels

/// NSTableView-based file list: view recycling keeps 10 000+ rows smooth, which SwiftUI's
/// Table/List cannot guarantee on macOS 14.
struct FileTableView: NSViewRepresentable {
    var items: [RemoteItem]
    @Binding var selection: Set<RemotePath>
    @Binding var sort: FileSort
    /// Path whose name should switch into inline editing (set by the model, cleared after).
    var renamingPath: RemotePath?
    var menuContext: FileMenuContext
    var onOpen: (RemoteItem) -> Void
    var onGoUp: () -> Void
    var onAction: (FileAction, [RemoteItem]) -> Void
    var onRename: (RemoteItem, String) -> Void
    var onRenameEnded: () -> Void
    var onFocus: () -> Void
    /// Pasteboard content for a dragged row (file URL or file promise).
    var dragWriter: ((RemoteItem) -> NSPasteboardWriting?)?
    var dropHandler: FileDropHandler?
    /// Row/text/icon scale chosen with the status-bar slider (1 = 22 pt rows, 16 pt icons).
    var zoom: Double = 1

    static let zoomRange: ClosedRange<Double> = 0.8...2.0

    static func rowHeight(for zoom: Double) -> CGFloat { (22 * zoom).rounded() }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = KeyboardTableView()
        table.style = .plain
        table.gridStyleMask = []
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.allowsColumnResizing = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.rowHeight = Self.rowHeight(for: zoom)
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
        table.onKeyAction = { [weak coordinator = context.coordinator] action in coordinator?.perform(action) }
        table.onFocus = { [weak coordinator = context.coordinator] in coordinator?.parent.onFocus() }
        table.registerForDraggedTypes([.vaultItem, .fileURL])
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.draggingDestinationFeedbackStyle = .regular
        let menu = NSMenu()
        menu.delegate = context.coordinator
        table.menu = menu
        context.coordinator.tableView = table
        context.coordinator.appliedZoom = zoom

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
        if coordinator.appliedZoom != zoom {
            coordinator.appliedZoom = zoom
            table.rowHeight = Self.rowHeight(for: zoom)
            coordinator.isApplyingUpdate = true
            table.reloadData()
            coordinator.restoreSelection()
            coordinator.isApplyingUpdate = false
        } else if previous != items {
            coordinator.isApplyingUpdate = true
            table.reloadData()
            coordinator.restoreSelection()
            coordinator.isApplyingUpdate = false
        } else if coordinator.selectedPaths() != selection {
            coordinator.isApplyingUpdate = true
            coordinator.restoreSelection()
            coordinator.isApplyingUpdate = false
        }
        if let renamingPath, coordinator.editingPath != renamingPath {
            Task { @MainActor in coordinator.beginRename(renamingPath) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
        var parent: FileTableView
        weak var tableView: NSTableView?
        var isApplyingUpdate = false
        var appliedZoom: Double = 1
        private(set) var editingPath: RemotePath?
        private var menuItems: [RemoteItem] = []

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
            // Zoom is part of the reuse identifier so cells built for another size are never recycled.
            let zoom = parent.zoom
            let identifier = NSUserInterfaceItemIdentifier("cell-\(column.rawValue)-\(Int((zoom * 100).rounded()))")
            if let reused = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView {
                return reused
            }
            let cell = NSTableCellView()
            cell.identifier = identifier
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = .byTruncatingMiddle
            text.translatesAutoresizingMaskIntoConstraints = false
            if column == .size || column == .permissions {
                text.font = .monospacedDigitSystemFont(ofSize: (NSFont.smallSystemFontSize + 1) * zoom, weight: .regular)
            } else {
                text.font = .systemFont(ofSize: NSFont.systemFontSize * zoom)
            }
            if column == .size { text.alignment = .right }
            cell.addSubview(text)
            cell.textField = text
            if column == .name {
                let image = NSImageView()
                image.translatesAutoresizingMaskIntoConstraints = false
                image.imageScaling = .scaleProportionallyUpOrDown
                cell.addSubview(image)
                cell.imageView = image
                NSLayoutConstraint.activate([
                    image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    image.widthAnchor.constraint(equalToConstant: (16 * zoom).rounded()),
                    image.heightAnchor.constraint(equalToConstant: (16 * zoom).rounded()),
                    text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: (6 * zoom).rounded()),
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
            if let tableView, QuickLookController.shared.isControlled(by: tableView) {
                parent.onAction(.quickLookFollow, selectedItems())
            }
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

        // MARK: Drag and drop

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard editingPath == nil, row < parent.items.count else { return nil }
            return parent.dragWriter?(parent.items[row])
        }

        /// Folder a drop at this row goes into: the folder row itself, otherwise the current folder.
        private func dropFolder(row: Int, operation: NSTableView.DropOperation, handler: FileDropHandler) -> RemotePath? {
            if operation == .on, row >= 0, row < parent.items.count {
                let item = parent.items[row]
                return item.isDirectoryLike ? item.path : nil
            }
            return row == -1 ? handler.currentPath : nil
        }

        func tableView(
            _ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
            proposedDropOperation dropOperation: NSTableView.DropOperation
        ) -> NSDragOperation {
            guard let handler = parent.dropHandler,
                  let payload = DragSupport.payload(from: info.draggingPasteboard) else { return [] }
            var folder = dropFolder(row: row, operation: dropOperation, handler: handler)
            if folder == nil {
                // Between rows or on a file: drop into the folder being shown.
                tableView.setDropRow(-1, dropOperation: .on)
                folder = handler.currentPath
            }
            guard let folder else { return [] }
            return handler.operation(payload, folder)
        }

        func tableView(
            _ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
            dropOperation: NSTableView.DropOperation
        ) -> Bool {
            guard let handler = parent.dropHandler,
                  let payload = DragSupport.payload(from: info.draggingPasteboard) else { return false }
            let folder = dropFolder(row: row, operation: dropOperation, handler: handler) ?? handler.currentPath
            return handler.perform(payload, folder)
        }

        // MARK: Actions

        func selectedItems() -> [RemoteItem] {
            guard let tableView else { return [] }
            return tableView.selectedRowIndexes.compactMap { $0 < parent.items.count ? parent.items[$0] : nil }
        }

        func perform(_ action: FileAction) {
            parent.onAction(action, selectedItems())
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let tableView else { return }
            let clicked = tableView.clickedRow
            if clicked >= 0, clicked < parent.items.count, !tableView.selectedRowIndexes.contains(clicked) {
                tableView.selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
            }
            menuItems = clicked >= 0 ? selectedItems() : []
            let context = parent.menuContext
            func add(_ title: String, _ action: FileAction, key: String = "", modifiers: NSEvent.ModifierFlags = [], enabled: Bool = true) {
                let item = NSMenuItem(title: title, action: #selector(menuAction(_:)), keyEquivalent: key)
                item.keyEquivalentModifierMask = modifiers
                item.target = self
                item.representedObject = action
                item.isEnabled = enabled
                menu.addItem(item)
            }
            menu.autoenablesItems = false
            if !menuItems.isEmpty {
                let single = menuItems.count == 1
                add("Open", .open, enabled: single)
                let editable = single && !menuItems[0].isDirectoryLike
                add("Quick Look", .quickLook)
                add("Edit", .edit, key: "e", modifiers: .command, enabled: editable)
                add("Edit With…", .editWith, enabled: editable)
                add(context.transferTitle, .transferToOtherPane, enabled: context.canTransfer)
                menu.addItem(.separator())
                add("Rename", .rename, enabled: single)
                add("Duplicate", .duplicate)
                add("Permissions…", .permissions)
                menu.addItem(.separator())
                add("Copy Path", .copyPath)
                if context.isRemote { add("Copy URL", .copyURL) }
                menu.addItem(.separator())
                add(context.isRemote ? "Delete…" : "Move to Trash", .delete, key: "\u{8}", modifiers: .command)
                menu.addItem(.separator())
            }
            add("New Folder", .newFolder, key: "n", modifiers: [.command, .shift])
            add("New File", .newFile)
            add("Refresh", .refresh, key: "r", modifiers: .command)
            menu.addItem(.separator())
            add(context.isRemote ? "Open SSH Terminal Here" : "Open in Terminal", .openInTerminal)
        }

        @objc private func menuAction(_ sender: NSMenuItem) {
            guard let action = sender.representedObject as? FileAction else { return }
            parent.onAction(action, menuItems)
        }

        // MARK: Inline rename

        func beginRename(_ path: RemotePath) {
            guard editingPath != path else { return }
            guard let tableView, let row = parent.items.firstIndex(where: { $0.path == path }),
                  let column = tableView.tableColumns.firstIndex(where: { $0.identifier.rawValue == FileColumn.name.rawValue }) else {
                parent.onRenameEnded()
                return
            }
            tableView.scrollRowToVisible(row)
            guard let cell = tableView.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView,
                  let field = cell.textField else {
                parent.onRenameEnded()
                return
            }
            editingPath = path
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            field.isEditable = true
            field.isBordered = true
            field.drawsBackground = true
            field.delegate = self
            tableView.window?.makeFirstResponder(field)
            // Select the name without its extension, like Finder.
            let name = parent.items[row].name
            let stem = (name as NSString).deletingPathExtension
            let length = parent.items[row].isDirectoryLike || stem.isEmpty ? name.utf16.count : stem.utf16.count
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: length)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField, let path = editingPath else { return }
            field.isEditable = false
            field.isBordered = false
            field.drawsBackground = false
            field.delegate = nil
            editingPath = nil
            let movement = (notification.userInfo?["NSTextMovement"] as? Int).flatMap(NSTextMovement.init(rawValue:))
            let item = parent.items.first { $0.path == path }
            if movement == .cancel || item == nil {
                field.stringValue = item?.name ?? field.stringValue
            } else if let item, field.stringValue != item.name {
                parent.onRename(item, field.stringValue)
            }
            parent.onRenameEnded()
            tableView?.window?.makeFirstResponder(tableView)
        }

        func openSelection() {
            guard let tableView, tableView.selectedRowIndexes.count == 1,
                  let row = tableView.selectedRowIndexes.first, row < parent.items.count else { return }
            parent.onOpen(parent.items[row])
        }
    }
}

/// What the context menu needs to know about the pane it belongs to.
struct FileMenuContext: Equatable {
    var isRemote: Bool
    var canTransfer: Bool
    /// "Download to Downloads" / "Upload to /var/www".
    var transferTitle: String
}

/// Finder-style keys: ⌘↓ open, ⌘↑ enclosing folder, Return rename, ⌘⌫ delete.
final class KeyboardTableView: NSTableView {
    var onOpenSelection: (@MainActor () -> Void)?
    var onGoUp: (@MainActor () -> Void)?
    var onKeyAction: (@MainActor (FileAction) -> Void)?
    var onFocus: (@MainActor () -> Void)?

    // Quick Look panel control: this table feeds the panel while it is first responder.
    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { QuickLookController.shared.attach(self) }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { QuickLookController.shared.detach() }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch (event.keyCode, flags.contains(.command)) {
        case (125, true): onOpenSelection?(); return          // ⌘↓
        case (126, true): onGoUp?(); return                   // ⌘↑
        case (51, true): onKeyAction?(.delete); return        // ⌘⌫
        case (36, false), (76, false):                        // Return / Enter
            if selectedRowIndexes.count == 1 { onKeyAction?(.rename); return }
        case (49, false):                                     // Space
            if !selectedRowIndexes.isEmpty { onKeyAction?(.quickLook); return }
        case (14, true):                                      // ⌘E
            if selectedRowIndexes.count == 1 { onKeyAction?(.edit); return }
        default: break
        }
        super.keyDown(with: event)
    }
}
