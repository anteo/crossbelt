import SwiftUI
import AppKit

/// The list inside the Drop Stack: click selects, Shift/Command-click selects several,
/// and dragging a selection moves all selected files at once.
struct DropStackList: NSViewRepresentable {
    let urls: [URL]
    let selection: Set<URL>
    let scale: CGFloat
    let themedFolders: Bool
    let tint: FolderTint
    let focusRequest: Int
    let app: AppModel

    private static let visibleRowLimit = 8
    private var rowHeight: CGFloat { 48 * scale }
    var height: CGFloat { rowHeight * CGFloat(min(urls.count, Self.visibleRowLimit)) }

    final class StackTable: NSTableView {
        weak var ownerApp: AppModel?
        var onDelete: (() -> Void)?
        var commandSelection: (() -> [URL])?
        var focusFilePane: (() -> Bool)?
        var selectStack: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let panel = window as? DropStackWindow {
                panel.initialFirstResponder = self
                if panel.isKeyWindow { panel.makeFirstResponder(self) }
            }
        }

        override func selectAll(_ sender: Any?) {
            if let selectStack { selectStack() }
            else { super.selectAll(sender) }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if window?.firstResponder === self, handleFilePaneFocus(event) { return true }
            return super.performKeyEquivalent(with: event)
        }

        override func keyDown(with event: NSEvent) {
            if handleFilePaneFocus(event) { return }
            if CommandCatalog["removeFromDropStack"].activeShortcuts.contains(where: { $0.matches(event) }) {
                onDelete?()
                return
            }
            super.keyDown(with: event)
        }

        private func handleFilePaneFocus(_ event: NSEvent) -> Bool {
            CommandCatalog["focusActivePane"].activeShortcuts.contains { $0.matches(event) }
                && (event.isARepeat || focusFilePane?() == true)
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
        table.ownerApp = app
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.intercellSpacing = .zero
        table.rowHeight = rowHeight
        table.focusRingType = .none
        table.setAccessibilityLabel(L10n.text("Drop Stack"))
        table.selectionHighlightStyle = .regular
        table.dataSource = c
        table.delegate = c
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.commandSelection = { [weak c] in c?.selectedURLs ?? [] }
        table.onDelete = { [weak c] in c?.removeSelected() }
        table.focusFilePane = { [weak c] in
            guard let c else { return false }
            return CommandCatalog["focusActivePane"].perform(in: CommandContext(app: c.parent.app, dropStack: c.selectedURLs))
        }
        table.selectStack = { [weak c] in
            guard let c else { return }
            CommandCatalog["selectAll"].perform(in: CommandContext(app: c.parent.app, dropStack: c.selectedURLs))
        }

        let menu = NSMenu()
        menu.addItem(withTitle: CommandCatalog["removeFromDropStack"].title,
                     action: #selector(Coordinator.removeSelectedAction), keyEquivalent: "").target = c
        table.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        c.table = table
        c.startMonitoringTransferKeys()
        c.restoreSelection(in: table, reload: true)
        return scroll
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.stopMonitoringTransferKeys()
        coordinator.table?.delegate = nil
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        let urlsChanged = c.urls != urls
        let scaleChanged = c.parent.scale != scale
        let iconsChanged = c.parent.themedFolders != themedFolders || (themedFolders && c.parent.tint != tint)
        let shouldFocus = c.parent.focusRequest != focusRequest
        c.parent = self
        guard let table = c.table else { return }
        if scaleChanged { table.rowHeight = rowHeight }
        c.urls = urls
        c.restoreSelection(in: table, reload: urlsChanged || scaleChanged || iconsChanged)
        if shouldFocus {
            DispatchQueue.main.async { [weak table] in
                guard let table, let window = table.window else { return }
                if let panel = window as? DropStackWindow, panel.parent?.isKeyWindow == true {
                    panel.makeKeyAndOrderFront(nil)
                }
                guard window.isKeyWindow else { return }
                window.makeFirstResponder(table)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: DropStackList
        var urls: [URL]
        weak var table: NSTableView?
        private var transferKeyMonitor: Any?
        private var restoringSelection = false

        init(_ parent: DropStackList) {
            self.parent = parent
            self.urls = parent.urls
        }

        func startMonitoringTransferKeys() {
            // Handle repeat suppression in the stack before the menu receives the same bindings.
            transferKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let table = self.table, let window = table.window,
                      event.window === window, window.firstResponder === table,
                      let command = CommandCatalog.command(for: event, scope: .menu),
                      command.id == "copyToPane" || command.id == "moveToPane" else { return event }
                if !event.isARepeat {
                    command.perform(in: CommandContext(app: parent.app, dropStack: selectedURLs))
                }
                return nil
            }
        }

        func stopMonitoringTransferKeys() {
            if let transferKeyMonitor { NSEvent.removeMonitor(transferKeyMonitor) }
            transferKeyMonitor = nil
        }

        func numberOfRows(in tableView: NSTableView) -> Int { urls.count }

        func restoreSelection(in table: NSTableView, reload: Bool = false) {
            restoringSelection = true
            defer { restoringSelection = false }
            if reload { table.reloadData() }
            let rows = IndexSet(urls.indices.filter { parent.selection.contains(urls[$0]) })
            if table.selectedRowIndexes != rows {
                table.selectRowIndexes(rows, byExtendingSelection: false)
            }
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            if !restoringSelection { parent.app.dropStackSelection = Set(selectedURLs) }
        }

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

            let icon = NSImageView(image: ThemedFolderIcon.icon(forFile: url, side: 32 * s, tint: parent.tint))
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
            remove.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: L10n.text("Remove"))?
                .withSymbolConfiguration(.init(pointSize: 10 * s, weight: .semibold))
            remove.contentTintColor = NSColor.secondaryLabelColor
            remove.toolTip = CommandCatalog["removeFromDropStack"].title
            remove.target = self
            remove.action = #selector(removeOne(_:))
            remove.isHidden = true
            remove.translatesAutoresizingMaskIntoConstraints = false

            cell.toolTip = url.path
            cell.addSubview(icon)
            cell.addSubview(text)
            cell.addSubview(remove)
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
            guard let row = table?.row(for: sender), urls.indices.contains(row) else { return }
            CommandCatalog["removeFromDropStack"].perform(in: CommandContext(app: parent.app, dropStack: [urls[row]]))
        }

        var selectedURLs: [URL] {
            guard let table else { return [] }
            return table.selectedRowIndexes.compactMap { urls.indices.contains($0) ? urls[$0] : nil }
        }

        func removeSelected() {
            CommandCatalog["removeFromDropStack"].perform(in: CommandContext(app: parent.app, dropStack: selectedURLs))
        }

        @objc func removeSelectedAction() { removeSelected() }
    }
}
