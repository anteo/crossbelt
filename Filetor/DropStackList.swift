import SwiftUI
import AppKit

/// The list inside the Drop Stack: click selects, Shift/Command-click selects several,
/// and dragging a selection moves all selected files at once.
struct DropStackList: NSViewRepresentable {
    let urls: [URL]
    let scale: CGFloat
    let onRemove: (Set<URL>) -> Void

    static func rowHeight(_ s: CGFloat) -> CGFloat { 48 * s }

    final class StackTable: NSTableView {
        var onDelete: (() -> Void)?
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 51 || event.keyCode == 117 { onDelete?() } else { super.keyDown(with: event) }
        }
    }

    /// A rounded grey row; the remove button shows while the row is under the pointer or selected.
    final class StackRow: NSTableRowView {
        weak var removeButton: NSButton? { didSet { update() } }
        private var hovering = false { didSet { update() } }

        override var isSelected: Bool { didSet { update() } }
        override var isEmphasized: Bool {
            get { false }
            set {}
        }

        private func update() {
            removeButton?.isHidden = !(hovering || isSelected)
            needsDisplay = true
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }

        override func mouseEntered(with event: NSEvent) { hovering = true }
        override func mouseExited(with event: NSEvent) { hovering = false }

        override func drawBackground(in dirtyRect: NSRect) {
            guard hovering || isSelected else { return }
            NSColor.labelColor.withAlphaComponent(isSelected ? 0.09 : 0.05).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }

        override func drawSelection(in dirtyRect: NSRect) {}
    }

    func makeNSView(context: Context) -> NSScrollView {
        let c = context.coordinator
        let table = StackTable()
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .regular
        table.dataSource = c
        table.delegate = c
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.onDelete = { [weak c] in c?.removeSelected() }

        let menu = NSMenu()
        menu.addItem(withTitle: "Remove from Drop Stack", action: #selector(Coordinator.removeSelectedAction), keyEquivalent: "").target = c
        table.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        c.table = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.parent = self
        guard let table = c.table else { return }
        table.rowHeight = Self.rowHeight(scale)
        if c.urls != urls {
            // Keep the selection of files that are still in the list.
            let keep = Set(table.selectedRowIndexes.compactMap { c.urls.indices.contains($0) ? c.urls[$0] : nil })
            c.urls = urls
            table.reloadData()
            table.selectRowIndexes(IndexSet(urls.indices.filter { keep.contains(urls[$0]) }), byExtendingSelection: false)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: DropStackList
        var urls: [URL]
        weak var table: NSTableView?

        init(_ parent: DropStackList) {
            self.parent = parent
            self.urls = parent.urls
        }

        func numberOfRows(in tableView: NSTableView) -> Int { urls.count }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            urls.indices.contains(row) ? urls[row] as NSURL : nil
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { StackRow() }

        func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
            guard let rowView = rowView as? StackRow, let cell = rowView.view(atColumn: 0) as? NSView else { return }
            rowView.removeButton = cell.subviews.compactMap { $0 as? NSButton }.first
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard urls.indices.contains(row) else { return nil }
            let s = parent.scale
            let url = urls[row]
            let cell = NSTableCellView()

            let icon = NSImageView(image: ThemedFolderIcon.icon(forFile: url, side: 32 * s))
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.translatesAutoresizingMaskIntoConstraints = false

            let name = NSTextField(labelWithString: url.lastPathComponent)
            name.font = .systemFont(ofSize: 14 * s)
            name.lineBreakMode = .byTruncatingMiddle

            let folder = NSTextField(labelWithString: url.deletingLastPathComponent().lastPathComponent)
            folder.font = .systemFont(ofSize: 12 * s)
            folder.textColor = .secondaryLabelColor
            folder.lineBreakMode = .byTruncatingMiddle

            let text = NSStackView(views: [name, folder])
            text.orientation = .vertical
            text.alignment = .leading
            text.spacing = 2
            text.translatesAutoresizingMaskIntoConstraints = false
            for label in [name, folder] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }

            let remove = NSButton()
            remove.isBordered = false
            remove.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Remove")?
                .withSymbolConfiguration(.init(pointSize: 10 * s, weight: .semibold))
            remove.contentTintColor = NSColor.secondaryLabelColor
            remove.toolTip = "Remove from Drop Stack"
            remove.target = self
            remove.action = #selector(removeOne(_:))
            remove.isHidden = true
            remove.translatesAutoresizingMaskIntoConstraints = false

            cell.toolTip = url.path
            cell.addSubview(icon); cell.addSubview(text); cell.addSubview(remove)
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 32 * s),
                icon.heightAnchor.constraint(equalToConstant: 32 * s),
                text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                text.trailingAnchor.constraint(equalTo: remove.leadingAnchor, constant: -8),
                remove.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                remove.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                remove.widthAnchor.constraint(equalToConstant: 16 * s),
            ])
            return cell
        }

        @objc func removeOne(_ sender: NSButton) {
            let row = table?.row(for: sender) ?? -1
            guard urls.indices.contains(row) else { return }
            parent.onRemove([urls[row]])
        }

        func removeSelected() {
            guard let table else { return }
            let picked = Set(table.selectedRowIndexes.compactMap { urls.indices.contains($0) ? urls[$0] : nil })
            if !picked.isEmpty { parent.onRemove(picked) }
        }

        @objc func removeSelectedAction() { removeSelected() }
    }
}
