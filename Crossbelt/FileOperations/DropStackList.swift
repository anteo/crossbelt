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
    let focusRequest: Int
    let revealRequest: UUID?
    let app: AppModel

    private static let visibleRowLimit = 8
    private var rowHeight: CGFloat { 48 * scale }
    var height: CGFloat { rowHeight * CGFloat(min(urls.count, Self.visibleRowLimit)) }

    final class StackScrollView: NSScrollView {
        var initialOffset: CGFloat?
        var verticalOffset: CGFloat { initialOffset ?? contentView.bounds.minY }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            (window as? DropStackWindow)?.fileScrollView = self
        }

        override func layout() {
            super.layout()
            let clip = contentView
            guard window != nil, let initialOffset, clip.bounds.height > 0 else { return }
            self.initialOffset = nil
            var target = clip.bounds
            target.origin.y = initialOffset
            clip.scroll(to: clip.constrainBoundsRect(target).origin)
            reflectScrolledClipView(clip)
        }

        override func reflectScrolledClipView(_ clipView: NSClipView) {
            super.reflectScrolledClipView(clipView)
            (documentView as? StackTable)?.refreshHover()
        }
    }

    final class StackTable: NSTableView {
        var onDelete: (() -> Void)?
        var commandSelection: (() -> [URL])?
        var selectStack: (() -> Void)?
        private var hoverTrackingArea: NSTrackingArea?
        private weak var hoveredRow: StackRow?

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

        override func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
            // Let the receiving pane choose copy or move while both operations are available.
            true
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
            addTrackingArea(area)
            hoverTrackingArea = area
            refreshHover()
        }

        override func mouseEntered(with event: NSEvent) { updateHover(at: event.locationInWindow) }
        override func mouseMoved(with event: NSEvent) { updateHover(at: event.locationInWindow) }
        override func mouseExited(with event: NSEvent) { setHoveredRow(nil) }

        func refreshHover() {
            if let window { updateHover(at: window.mouseLocationOutsideOfEventStream) }
        }

        private func updateHover(at locationInWindow: NSPoint) {
            let point = convert(locationInWindow, from: nil)
            let index = visibleRect.contains(point) ? row(at: point) : -1
            let row = index >= 0 ? rowView(atRow: index, makeIfNecessary: false) as? StackRow : nil
            setHoveredRow(row)
        }

        private func setHoveredRow(_ row: StackRow?) {
            guard hoveredRow !== row else { return }
            hoveredRow?.hovering = false
            hoveredRow = row
            row?.hovering = true
        }

        override func keyDown(with event: NSEvent) {
            if CommandCatalog["removeFromDropStack"].activeShortcuts.contains(where: { $0.matches(event) }) {
                onDelete?()
                return
            }
            super.keyDown(with: event)
        }
    }

    final class StackCell: NSTableCellView {
        let name = NSTextField(labelWithString: "")
        let folder = NSTextField(labelWithString: "")
        let remove = NSButton()
    }

    /// Keep the hover affordance and use the same selection as the file table.
    final class StackRow: FileSelectionRowView {
        weak var contents: StackCell? { didSet { update() } }
        var hovering = false { didSet { update() } }

        override var isSelected: Bool { didSet { update() } }
        override var isEmphasized: Bool { didSet { update() } }

        private func update() {
            let emphasized = isSelected && isEmphasized
            contents?.name.textColor = emphasized ? .white : .labelColor
            contents?.folder.textColor = emphasized ? NSColor.white.withAlphaComponent(0.85) : .secondaryLabelColor
            contents?.remove.contentTintColor = emphasized ? .white : .secondaryLabelColor
            contents?.remove.isHidden = !hovering
            needsDisplay = true
        }

        override func drawBackground(in dirtyRect: NSRect) {
            guard hovering, !isSelected else { return }
            NSColor.labelColor.withAlphaComponent(0.05).setFill()
            NSBezierPath(rect: dirtyRect.intersection(bounds)).fill()
        }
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
        table.selectStack = { [weak c] in
            guard let c else { return }
            CommandCatalog["selectAll"].perform(in: CommandContext(app: c.parent.app, dropStack: c.selectedURLs))
        }

        let menu = NSMenu()
        menu.addItem(withTitle: CommandCatalog["removeFromDropStack"].title,
                     action: #selector(Coordinator.removeSelectedAction), keyEquivalent: "").target = c
        table.menu = menu

        let scroll = StackScrollView()
        scroll.initialOffset = app.dropStackScrollOffset
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        c.table = table
        c.startMonitoringTransferKeys()
        c.restoreSelection(in: table, reload: true)
        c.requestFocus(in: scroll, focus: false)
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
        let selectionColorChanged = c.parent.selectionColor != selectionColor
        let shouldFocus = c.parent.focusRequest != focusRequest
        c.parent = self
        guard let table = c.table else { return }
        if selectionColorChanged { FileSelectionRowView.updateColor(selectionColor, in: table) }
        if scaleChanged { table.rowHeight = rowHeight }
        c.urls = urls
        c.restoreSelection(in: table, reload: urlsChanged || scaleChanged || iconsChanged)
        c.requestFocus(in: scroll, focus: shouldFocus)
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

        func requestFocus(in scroll: NSScrollView, focus: Bool) {
            let app = parent.app
            let request = parent.revealRequest
            guard focus || request != nil else { return }
            DispatchQueue.main.async { [weak table, weak scroll] in
                guard let table, let panel = table.window as? DropStackWindow,
                      app.dropStackOpen, !panel.ignoresMouseEvents else { return }
                let reveal = request.map(app.consumeDropStackReveal) ?? false
                guard focus || reveal else { return }
                if reveal, let first = table.selectedRowIndexes.first, let last = table.selectedRowIndexes.last {
                    scroll?.layoutSubtreeIfNeeded()
                    // If the whole batch cannot fit, keep its first item in view.
                    table.scrollRowToVisible(last)
                    table.scrollRowToVisible(first)
                }
                if reveal, !NSApp.isActive { NSApp.activate() }
                if !panel.isKeyWindow, reveal || panel.parent?.isKeyWindow == true {
                    panel.makeKeyAndOrderFront(nil)
                }
                if panel.isKeyWindow { panel.makeFirstResponder(table) }
            }
        }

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
            let view = StackRow()
            view.selectionColor = parent.selectionColor.map { NSColor($0) }
            return view
        }

        func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
            (rowView as? StackRow)?.contents = rowView.view(atColumn: 0) as? StackCell
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard urls.indices.contains(row) else { return nil }
            let s = parent.scale
            let url = urls[row]
            let cell = StackCell()

            let icon = NSImageView(image: ThemedFolderIcon.icon(forFile: url, side: 32 * s, tint: parent.tint))
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.translatesAutoresizingMaskIntoConstraints = false

            let name = cell.name
            name.stringValue = url.lastPathComponent
            name.font = .systemFont(ofSize: 14 * s)
            name.lineBreakMode = .byTruncatingMiddle

            let folder = cell.folder
            folder.stringValue = url.deletingLastPathComponent().lastPathComponent
            folder.font = .systemFont(ofSize: 12 * s)
            folder.textColor = .secondaryLabelColor
            folder.lineBreakMode = .byTruncatingMiddle

            let text = NSStackView(views: [name, folder])
            text.orientation = .vertical
            text.alignment = .leading
            text.spacing = 2
            text.translatesAutoresizingMaskIntoConstraints = false
            for label in [name, folder] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }

            let remove = cell.remove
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
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 20),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 32 * s),
                icon.heightAnchor.constraint(equalToConstant: 32 * s),
                text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                text.trailingAnchor.constraint(equalTo: remove.leadingAnchor, constant: -8),
                remove.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -20),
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
