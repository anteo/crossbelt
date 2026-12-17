import AppKit
import SwiftUI

struct NetworkServerSort: Equatable {
    var column = "name"
    var ascending = true

    func order(_ servers: [NetworkServer]) -> [NetworkServer] {
        servers.sorted { lhs, rhs in
            if column == "protocol" {
                let order = lhs.protocolName.compare(rhs.protocolName)
                if order != .orderedSame { return ascending ? order == .orderedAscending : order == .orderedDescending }
            }
            let order = lhs.name.localizedStandardCompare(rhs.name)
            if order == .orderedSame { return lhs.id < rhs.id }
            return column == "protocol" || ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }
}

/// Native list with sortable server name and protocol columns.
struct NetworkServerTable: NSViewRepresentable {
    let servers: [NetworkServer]
    let nameLeadingInset: CGFloat
    let scale: CGFloat
    let striped: Bool
    let canConnect: Bool
    @Binding var selectedID: NetworkServer.ID?
    @Binding var sort: NetworkServerSort
    let focusRequest: Int
    let canTakeFocus: () -> Bool
    let activatePane: () -> Void
    let handleTab: (NSEvent) -> Bool
    let connect: (NetworkServer) -> Void

    private var rowFont: NSFont { .systemFont(ofSize: 13 * scale) }
    private var nameIconLeadingInset: CGFloat { nameLeadingInset + PaneTableView.nameIconInset }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let c = context.coordinator
        let table = ServerTable()
        table.configurePaneRows()
        table.focusRingType = .none
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.allowsColumnReordering = false
        table.allowsColumnResizing = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = c
        table.delegate = c
        table.target = c
        table.doubleAction = #selector(Coordinator.openClicked(_:))
        table.activatePane = { [weak c] in c?.parent.activatePane() }
        table.canTakeFocus = { [weak c] in c?.parent.canTakeFocus() == true }
        table.handleTab = { [weak c] in c?.parent.handleTab($0) == true }
        table.openSelection = { [weak c] in c?.openSelected() }

        let name = table.addPaneColumn("name", title: "Name", width: 180 * scale, minWidth: 75 * scale)
        name.resizingMask = [.autoresizingMask, .userResizingMask]

        let proto = table.addPaneColumn("protocol", title: "Protocol", width: 95 * scale, minWidth: 70 * scale)
        proto.resizingMask = .userResizingMask

        let menu = NSMenu()
        menu.autoenablesItems = false
        let connectItem = menu.addItem(withTitle: "Connect", action: #selector(Coordinator.openSelected), keyEquivalent: "")
        connectItem.target = c
        table.menu = menu
        c.connectItem = connectItem
        c.table = table

        return table.makePaneScrollView()
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        guard let table = c.table else { return }
        let rowsChanged = servers != c.parent.servers || scale != c.parent.scale || nameLeadingInset != c.parent.nameLeadingInset
        let focusRequested = focusRequest != c.parent.focusRequest
        c.parent = self
        c.syncing = true
        defer { c.syncing = false }

        if table.rowHeight != 25 * scale || table.usesAlternatingRowBackgroundColors != striped {
            table.rowHeight = 25 * scale
            table.usesAlternatingRowBackgroundColors = striped
            table.needsDisplay = true
        }
        c.connectItem?.isEnabled = canConnect
        table.updatePaneHeader(column: sort.column, ascending: sort.ascending,
                               rowFont: rowFont, nameIconLeadingInset: nameIconLeadingInset)
        if rowsChanged || table.numberOfRows != servers.count { table.reloadData() }
        let selectedRow = servers.firstIndex { $0.id == selectedID }
        if (selectedRow ?? -1) != table.selectedRow {
            table.selectRowIndexes(selectedRow.map { IndexSet(integer: $0) } ?? IndexSet(), byExtendingSelection: false)
            if let selectedRow { table.scrollRowToVisible(selectedRow) }
        }
        if focusRequested { table.requestFocus() }
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: NetworkServerTable
        var syncing = false
        weak var table: ServerTable?
        weak var connectItem: NSMenuItem?

        init(_ parent: NetworkServerTable) { self.parent = parent }

        func numberOfRows(in tableView: NSTableView) -> Int { parent.servers.count }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !syncing, let table else { return }
            let row = table.selectedRow
            parent.selectedID = parent.servers.indices.contains(row) ? parent.servers[row].id : nil
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !syncing, let descriptor = tableView.sortDescriptors.first, let column = descriptor.key else { return }
            parent.sort = NetworkServerSort(column: column, ascending: descriptor.ascending)
        }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let column, parent.servers.indices.contains(row) else { return nil }
            let server = parent.servers[row]
            let isName = column.identifier.rawValue == "name"
            let cell = NSTableCellView()
            let text = NSTextField(labelWithString: isName ? server.name : server.protocolName)
            text.font = parent.rowFont
            text.alignment = column.headerCell.alignment
            text.lineBreakMode = .byTruncatingTail
            text.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(text)
            cell.textField = text
            NSLayoutConstraint.activate([
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -PaneTableView.textTrailingInset),
            ])

            if isName, let image = NSImage(systemSymbolName: "desktopcomputer", accessibilityDescription: nil) {
                let icon = NSImageView(image: image)
                icon.contentTintColor = NSColor(Color.filetor)
                icon.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(icon)
                cell.imageView = icon
                let side = 16 * parent.scale
                NSLayoutConstraint.activate([
                    icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: parent.nameIconLeadingInset),
                    icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    icon.widthAnchor.constraint(equalToConstant: side),
                    icon.heightAnchor.constraint(equalToConstant: side),
                    text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7 * parent.scale),
                ])
            } else {
                let inset = isName ? parent.nameIconLeadingInset : PaneTableView.textLeadingInset
                text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: inset).isActive = true
            }
            return cell
        }

        @objc func openSelected() { open(row: table?.selectedRow ?? -1) }
        @objc func openClicked(_ sender: NSTableView) { open(row: sender.clickedRow) }

        private func open(row: Int) {
            guard parent.canConnect, parent.servers.indices.contains(row) else { return }
            parent.connect(parent.servers[row])
        }
    }

    final class ServerTable: PaneTableView, PaneFocusTarget {
        var activatePane: (() -> Void)?
        var canTakeFocus: (() -> Bool)?
        var handleTab: ((NSEvent) -> Bool)?
        var openSelection: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { requestFocus() }
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            activatePane?()
            return true
        }

        override func mouseDown(with event: NSEvent) {
            activatePane?()
            if row(at: convert(event.locationInWindow, from: nil)) < 0 {
                window?.makeFirstResponder(self)
                deselectAll(nil)
                return
            }
            super.mouseDown(with: event)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let index = row(at: convert(event.locationInWindow, from: nil))
            guard index >= 0 else { return nil }
            window?.makeFirstResponder(self)
            selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            return super.menu(for: event)
        }

        override func keyDown(with event: NSEvent) {
            if handleTab?(event) == true { return }
            if PaneNavigationKey(event) == .enter,
               event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                openSelection?()
                return
            }
            super.keyDown(with: event)
        }
    }
}
