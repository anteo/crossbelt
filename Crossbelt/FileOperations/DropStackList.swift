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
    let selectionColor: Color?
    let maximumHeight: CGFloat
    let focusRequest: Int
    let app: AppModel
    let onFocusChange: (Bool) -> Void

    private static let visibleRowLimit = 8
    private var rowHeight: CGFloat { 24 * scale }
    var height: CGFloat { min(maximumHeight, rowHeight * CGFloat(min(urls.count, Self.visibleRowLimit))) }

    final class StackTable: NSTableView {
        weak var ownerApp: AppModel?
        var onDelete: (() -> Void)?
        var commandSelection: (() -> [URL])?
        var focusFilePane: (() -> Bool)?
        var selectStack: (() -> Void)?
        var onFocusChange: ((Bool) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let panel = window as? DropStackWindow {
                panel.initialFirstResponder = self
                if panel.isKeyWindow { panel.makeFirstResponder(self) }
            }
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            reportFocusChange()
            return true
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            reportFocusChange()
            return true
        }

        private func reportFocusChange() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                onFocusChange?(window?.firstResponder === self)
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
        table.onFocusChange = { [weak c] focused in c?.parent.onFocusChange(focused) }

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
        let selectionColorChanged = selectionColor != c.parent.selectionColor
        let shouldFocus = c.parent.focusRequest != focusRequest
        c.parent = self
        guard let table = c.table else { return }
        if selectionColorChanged {
            FileSelectionRowView.updateColor(selectionColor, in: table)
        }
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

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            FileSelectionRowView.make(in: tableView, owner: self, selectionColor: parent.selectionColor)
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard urls.indices.contains(row) else { return nil }
            let url = urls[row]
            let s = parent.scale
            let identifier = NSUserInterfaceItemIdentifier("DropStackCell-\(s)")
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView
                ?? makeCell(identifier: identifier, scale: s)
            cell.imageView?.image = ThemedFolderIcon.icon(forFile: url, side: 20 * s, tint: parent.tint)
            cell.textField?.stringValue = url.lastPathComponent
            return cell
        }

        private func makeCell(identifier: NSUserInterfaceItemIdentifier, scale s: CGFloat) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = identifier

            let icon = NSImageView()
            icon.translatesAutoresizingMaskIntoConstraints = false

            let text = NSTextField(labelWithString: "")
            text.font = .systemFont(ofSize: 13 * s)
            text.lineBreakMode = .byTruncatingTail
            text.translatesAutoresizingMaskIntoConstraints = false

            let remove = NSButton()
            remove.isBordered = false
            remove.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: L10n.text("Remove"))?
                .withSymbolConfiguration(.init(pointSize: 9 * s, weight: .semibold))
            remove.contentTintColor = NSColor.secondaryLabelColor
            remove.toolTip = CommandCatalog["removeFromDropStack"].title
            remove.target = self
            remove.action = #selector(removeOne(_:))
            remove.translatesAutoresizingMaskIntoConstraints = false

            cell.addSubview(icon)
            cell.addSubview(text)
            cell.addSubview(remove)
            cell.imageView = icon
            cell.textField = text
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16 * s),
                icon.heightAnchor.constraint(equalToConstant: 16 * s),
                text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6 * s),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                text.trailingAnchor.constraint(lessThanOrEqualTo: remove.leadingAnchor, constant: -4),
                remove.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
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
