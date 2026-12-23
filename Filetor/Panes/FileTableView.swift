import SwiftUI
import AppKit
import Quartz
import UniformTypeIdentifiers

/// AppKit file list: flat full-width stripes that run to the bottom, right-aligned Size column and header.
struct FileTableView: NSViewRepresentable {
    let pane: PaneModel
    let app: AppModel
    let navigationGeneration: Int
    let fileMetadataRevision: Int
    let metadataSources: [MetadataSourceDefinition]
    let scriptHelpers: String
    let items: [FileItem]
    let selection: Set<URL>
    let renameRequest: PaneRenameRequest?
    let folderToReveal: URL?
    let selectionColor: Color?
    let sort: SearchSort
    let nameLeadingInset: CGFloat
    let scale: CGFloat
    let striped: Bool
    let compact: Bool
    let iconSize: CGFloat
    let showExtensions: Bool
    let previews: Bool
    let themed: Bool
    let tint: FolderTint
    let loading: Set<URL>
    var showFolder = false

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let c = context.coordinator
        let table = QLTableView()
        table.qlSource = c
        table.fileCommands.target = { [weak c] in
            guard let c, c.isCurrent else { return nil }
            return c
        }
        table.configurePaneRows()
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.dataSource = c
        table.delegate = c
        table.target = c
        table.action = #selector(Coordinator.clicked)
        table.doubleAction = #selector(Coordinator.doubleClicked)
        table.registerForDraggedTypes(PaneFilePasteboard.types)
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)

        func add(_ id: String, _ title: String, _ width: CGFloat, min: CGFloat, right: Bool = false) {
            table.addPaneColumn(id, title: title, width: Coordinator.savedWidth(id) ?? width,
                                minWidth: min, alignment: right ? .right : .left)
        }
        add("name", L10n.text("Name"), 320, min: 140)
        add("folder", L10n.text("Folder"), 200, min: 80)
        add("tags", L10n.text("Tags"), 150, min: 60)
        add("modified", L10n.text("Date Modified"), 150, min: 100)
        add("created", L10n.text("Date Created"), 150, min: 100)
        add("lastOpened", L10n.text("Date Last Opened"), 160, min: 100)
        add("added", L10n.text("Date Added"), 150, min: 100)
        add("kind", L10n.text("Kind"), 130, min: 80)
        add("size", L10n.text("Size"), 90, min: 60, right: true)
        add("permissions", L10n.text("Permissions"), 156, min: 90)
        add("owner", L10n.text("Owner"), 108, min: 55)
        add("group", L10n.text("Group"), 108, min: 55)
        c.updateMetadataColumns(in: table)
        c.updateMetadataSortAvailability(in: table)
        let visible = Coordinator.visibleColumns()
        for col in table.tableColumns { col.isHidden = col.identifier.rawValue != "name" && !visible.contains(col.identifier.rawValue) }
        // Saved column order; Name always stays first.
        c.applyColumnOrder(to: table)
        NotificationCenter.default.addObserver(c, selector: #selector(Coordinator.columnMoved(_:)), name: NSTableView.columnDidMoveNotification, object: table)
        NotificationCenter.default.addObserver(c, selector: #selector(Coordinator.layoutChanged(_:)), name: Coordinator.layoutChangedName, object: nil)
        table.allowsColumnResizing = true
        // User resizing only: an autoresizing Name column would absorb every widening and keep the table locked to the visible width.
        for col in table.tableColumns { col.resizingMask = .userResizingMask }

        NotificationCenter.default.addObserver(c, selector: #selector(Coordinator.columnResized(_:)), name: NSTableView.columnDidResizeNotification, object: table)

        let menu = NSMenu()
        menu.delegate = c
        table.menu = menu
        let headerMenu = NSMenu()
        headerMenu.delegate = c
        c.headerMenu = headerMenu

        let scroll = table.makePaneScrollView(headerMenu: headerMenu, allowsHorizontalScrolling: true)
        c.table = table
        // Columns can be widened freely (the list scrolls sideways); Name fills any leftover width.
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(c, selector: #selector(Coordinator.fillWidth), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(c, selector: #selector(Coordinator.visibleRowsChanged),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        DispatchQueue.main.async { c.fillWidth() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        let tintChanged = themed && tint != c.parent.tint
        let selectionColorChanged = selectionColor != c.parent.selectionColor
        let navigationChanged = navigationGeneration != c.parent.navigationGeneration
        if navigationChanged { c.resetClickTracking() }
        c.syncing = true
        defer { c.syncing = false }
        c.parent = self
        guard let table = c.table else { return }
        if c.renaming, c.inlineRequest != renameRequest {
            DispatchQueue.main.async { c.cancelStaleInlineRename() }
        }

        if selectionColorChanged {
            FileSelectionRowView.updateColor(selectionColor, in: table)
        }

        let settings = [scale, striped ? 1 : 0, compact ? 1 : 0, iconSize, showExtensions ? 1 : 0,
                        previews ? 1 : 0, themed ? 1 : 0, nameLeadingInset, pane.treeActive ? 1 : 0]
        let settingsChanged = settings != c.lastSettings || tintChanged
        let itemsChanged = items != c.items
        c.lastSettings = settings
        let oldItems = c.items
        let oldLoading = c.loading
        c.loading = loading
        c.items = items
        if c.updateMetadataColumns(in: table) { c.applyLayout() }
        c.updateMetadataSortAvailability(in: table)

        // A larger icon makes the row taller. At the default size the rows stay as they were.
        // The row grows with the icon and keeps some air above and below: 8 pt at the default size, 0.4 pt more per extra point.
        let rowPadding = 8 + max(0, iconSize - 17) * 0.4
        let rowHeight = max((compact ? 20 : 25) * scale, iconSize > 17 ? (iconSize + rowPadding) * scale : 0)
        table.updatePaneRows(height: rowHeight, striped: striped)

        if let fc = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("folder")), fc.isHidden == showFolder {
            fc.isHidden = !showFolder
            c.fitName(force: true)
        }
        table.updatePaneHeader(column: sort.column, ascending: sort.ascending,
                               rowFont: c.rowFont, nameIconLeadingInset: c.nameIconLeadingInset)
        let metadataColumns = table.tableColumns.indices.filter { index in
            let column = table.tableColumns[index]
            return !column.isHidden && c.isMetadataColumn(column.identifier.rawValue)
        }
        if itemsChanged || settingsChanged || loading != oldLoading || navigationChanged {
            // Reloading while a name is being edited would end the edit, so it waits until the edit is over.
            if c.renaming {
                c.needsReload = true
            } else if !settingsChanged, !navigationChanged,
                      let updates = Coordinator.columnUpdates(from: oldItems, to: items, oldLoading: oldLoading,
                                                              loading: loading, previews: previews,
                                                              metadataColumns: metadataColumns.map { table.tableColumns[$0].identifier.rawValue }) {
                for (id, rows) in updates {
                    let column = table.column(withIdentifier: NSUserInterfaceItemIdentifier(id))
                    if column >= 0 {
                        table.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: column))
                    }
                }
            } else if pane.treeActive, !settingsChanged, !navigationChanged, renameRequest == nil,
                      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                      let change = Coordinator.blockChange(from: oldItems, to: items) {
                // A folder was opened or closed in place: its rows slide in or out instead of the list jumping.
                c.animate(change)
            } else {
                table.reloadData()
            }
        }
        if let renameRequest, !c.renaming {
            DispatchQueue.main.async { c.beginInlineRename(renameRequest) }
        }
        let rows = IndexSet(items.indices.filter { selection.contains(items[$0].url) })
        if table.selectedRowIndexes != rows { table.selectRowIndexes(rows, byExtendingSelection: false) }
        if c.lastFolderToReveal != folderToReveal {
            c.lastFolderToReveal = folderToReveal
            if let folderToReveal, let row = items.firstIndex(where: { $0.url == folderToReveal }) {
                table.scrollRowToVisible(row)
            }
        }
        (table as? QLTableView)?.fileCommands.registerPreview(for: pane)
        table.paneFocus.update(app: app, pane: pane, view: table)
        c.updateVisibleMetadata()
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.cancelInlineRename()
        coordinator.cancelMetadata()
    }

    // MARK: Coordinator

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSTextFieldDelegate, FilePaneCommandTarget {
        var parent: FileTableView
        var loading = Set<URL>()
        weak var table: PaneTableView?
        var items: [FileItem] = []
        var lastSettings: [CGFloat] = []
        var lastFolderToReveal: URL?
        var syncing = false

        private var lastClipWidth: CGFloat = 0

        private struct MetadataColumn: Equatable {
            let sourceID: UUID
            let cacheID: FileMetadataExtractor.ID
            let field: MetadataSourceDefinition.Field

            var alignment: NSTextAlignment {
                guard !field.isList else { return .left }
                switch field.type {
                case .integer, .decimal, .duration, .byteSize: return .right
                default: return .left
                }
            }
        }

        private struct MetadataViewport: Equatable {
            let items: [FileItem]
            let sources: [MetadataSourceDefinition]
            let helpers: String
            let revision: Int
            let navigationGeneration: Int
        }

        private var metadataColumns: [String: MetadataColumn] = [:]
        private var metadataViewport: MetadataViewport?
        private var metadataValues: [FileMetadataExtractor.ID: [FileItem: FileMetadataExtractor.Fields]] = [:]
        private var metadataTask: Task<Void, Never>?

        func isMetadataColumn(_ id: String) -> Bool { metadataColumns[id] != nil }

        @discardableResult
        func updateMetadataColumns(in table: PaneTableView) -> Bool {
            let columns = parent.metadataSources.flatMap { source in
                let cacheID = MetadataSourceScript.cacheID(for: source, helpers: parent.scriptHelpers)
                return source.fields.map { (source.columnID(for: $0), MetadataColumn(sourceID: source.id, cacheID: cacheID, field: $0)) }
            }
            let updated = Dictionary(columns, uniquingKeysWith: { first, _ in first })
            guard updated != metadataColumns else { return false }
            applyingLayout = true
            defer { applyingLayout = false }
            for column in table.tableColumns {
                let id = column.identifier.rawValue
                if metadataColumns[id] != nil, updated[id] == nil { table.removeTableColumn(column) }
            }
            for (id, info) in columns {
                if let column = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(id)) {
                    column.title = info.field.name
                    column.headerCell.alignment = info.alignment
                } else {
                    let column = table.addPaneColumn(id, title: info.field.name, width: Self.savedWidth(id) ?? 150,
                                                     minWidth: 72, alignment: info.alignment)
                    column.resizingMask = .userResizingMask
                }
            }
            metadataColumns = updated
            return true
        }

        func updateMetadataSortAvailability(in table: NSTableView) {
            let supportsSorting = pane.supportsMetadataSort
            for column in table.tableColumns where isMetadataColumn(column.identifier.rawValue) {
                if supportsSorting, column.sortDescriptorPrototype == nil {
                    column.sortDescriptorPrototype = NSSortDescriptor(key: column.identifier.rawValue, ascending: true)
                } else if !supportsSorting, column.sortDescriptorPrototype != nil {
                    column.sortDescriptorPrototype = nil
                }
            }
        }

        @objc func visibleRowsChanged() {
            if !syncing { updateVisibleMetadata() }
        }

        func cancelMetadata() { metadataTask?.cancel() }

        private func visibleRows(in table: NSTableView) -> Range<Int> {
            let rows = table.rows(in: table.visibleRect)
            guard rows.length > 0, items.indices.contains(rows.location) else { return 0..<0 }
            return rows.location..<min(NSMaxRange(rows), items.count)
        }

        func updateVisibleMetadata() {
            guard let table else { return }
            let visible = table.tableColumns.compactMap { column in
                column.isHidden ? nil : metadataColumns[column.identifier.rawValue]?.sourceID
            }
            let activeSources = Set(visible)
            let rows = visibleRows(in: table)
            let sources = parent.metadataSources.filter { activeSources.contains($0.id) }
            let viewport = rows.isEmpty || sources.isEmpty ? nil : MetadataViewport(
                items: Array(items[rows]), sources: sources, helpers: parent.scriptHelpers,
                revision: parent.fileMetadataRevision, navigationGeneration: parent.navigationGeneration
            )
            let previous = metadataViewport
            guard viewport != previous else { return }
            metadataTask?.cancel()
            metadataViewport = viewport
            guard let viewport else {
                metadataValues.removeAll()
                return
            }

            let requests = viewport.sources.map { source in
                (source: source, cacheID: MetadataSourceScript.cacheID(for: source, helpers: viewport.helpers))
            }
            if previous?.revision == viewport.revision {
                let visibleItems = Set(viewport.items)
                let activeIDs = Set(requests.map(\.cacheID))
                metadataValues = metadataValues.filter { activeIDs.contains($0.key) }
                    .mapValues { $0.filter { visibleItems.contains($0.key) } }
            } else {
                metadataValues.removeAll()
            }
            updateMetadataCells()

            let pending = requests.map { source, cacheID in
                (source: source, cacheID: cacheID, items: viewport.items.filter { metadataValues[cacheID]?[$0] == nil })
            }.filter { !$0.items.isEmpty }
            guard !pending.isEmpty else { return }
            let systems = pane.fileSystems
            metadataTask = Task { [weak self] in
                let visibleItemsByURL = Dictionary(viewport.items.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
                await withTaskGroup(of: Void.self) { tasks in
                    for request in pending {
                        tasks.addTask { [weak self] in
                            let values = await systems.fileMetadataUpdates(for: request.items, using: request.source,
                                                                          helpers: viewport.helpers, priority: .visible,
                                                                          debounceMisses: true)
                            for await update in values {
                                guard !Task.isCancelled, let item = visibleItemsByURL[update.url] else { continue }
                                await self?.showMetadata(update.fields, for: item, cacheID: request.cacheID, viewport: viewport)
                            }
                        }
                    }
                }
            }
        }

        private func showMetadata(_ fields: FileMetadataExtractor.Fields, for item: FileItem, cacheID: FileMetadataExtractor.ID,
                                  viewport: MetadataViewport) {
            guard !Task.isCancelled, viewport.navigationGeneration == pane.navigationGeneration,
                  metadataViewport == viewport, let table,
                  metadataValues[cacheID]?[item] != fields,
                  let row = visibleRows(in: table).first(where: { items[$0] == item }) else { return }
            metadataValues[cacheID, default: [:]][item] = fields
            updateMetadataCells(cacheID: cacheID, rows: row..<(row + 1))
        }

        private func updateMetadataCells(cacheID: FileMetadataExtractor.ID? = nil, rows: Range<Int>? = nil) {
            guard let table else { return }
            let rows = rows ?? visibleRows(in: table)
            for (index, column) in table.tableColumns.enumerated() {
                guard !column.isHidden, let info = metadataColumns[column.identifier.rawValue],
                      cacheID == nil || cacheID == info.cacheID else { continue }
                for row in rows {
                    if let cell = table.view(atColumn: index, row: row, makeIfNecessary: false) as? NSTableCellView {
                        displayMetadata(for: items[row], column: info, in: cell)
                    }
                }
            }
        }

        private func displayMetadata(for item: FileItem, column: MetadataColumn, in cell: NSTableCellView) {
            let fields: FileMetadataExtractor.Fields?
            if let displayed = metadataValues[column.cacheID]?[item] {
                fields = displayed
            } else {
                fields = pane.fileSystems.readyFileMetadata(for: item, source: column.cacheID)
                if let fields { metadataValues[column.cacheID, default: [:]][item] = fields }
            }
            let value = fields?[column.field.key]
            let display: String?
            switch (column.field.migratedColumn, value?.value) {
            case (.captureDate?, .localDateTime(let date)?): display = date.replacingOccurrences(of: "T", with: " ")
            case (.dimensions?, .dimensions(let width, let height)?): display = "\(width)×\(height)"
            case (.duration?, .duration(let milliseconds)?):
                let seconds = milliseconds / 1_000
                display = "\(seconds / 60):" + String(format: "%02lld", seconds % 60)
            default: display = value?.display
            }
            cell.textField?.stringValue = display ?? "—"
            cell.toolTip = display
        }

        /// Widths of the columns the user dragged, kept between launches. Name is not saved, it fills the leftover width.
        static func savedWidth(_ id: String) -> CGFloat? {
            guard id != "name", let saved = UserDefaults.standard.dictionary(forKey: "columnWidths") as? [String: Double],
                  let w = saved[id] else { return nil }
            return CGFloat(w)
        }

        // MARK: Column layout shared by all lists (order, visibility, widths)

        static let layoutChangedName = Notification.Name("FiletorColumnLayoutChanged")
        private var applyingLayout = false

        /// Another list changed its columns: follow it, so both panes (and all tabs) look the same.
        @objc func layoutChanged(_ note: Notification) {
            guard let table, (note.object as AnyObject?) !== table else { return }
            applyLayout()
            updateVisibleMetadata()
        }

        private func announceLayout() {
            guard !applyingLayout else { return }
            NotificationCenter.default.post(name: Self.layoutChangedName, object: table)
        }

        func applyLayout() {
            guard let table else { return }
            applyingLayout = true
            defer { applyingLayout = false }
            let visible = Self.visibleColumns()
            for col in table.tableColumns {
                let id = col.identifier.rawValue
                guard id != "name" else { continue }
                // Folder is shown only while searching; the list decides that itself.
                if id != "folder" { col.isHidden = !visible.contains(id) }
                if let w = Self.savedWidth(id) { col.width = w }
            }
            applyColumnOrder(to: table)
            fitName(force: true)
        }

        func applyColumnOrder(to table: NSTableView) {
            let saved = UserDefaults.standard.stringArray(forKey: "columnOrder") ?? []
            let order = saved.filter { $0 != "name" && table.column(withIdentifier: NSUserInterfaceItemIdentifier($0)) >= 0 }
            for (i, id) in order.enumerated() {
                let from = table.column(withIdentifier: NSUserInterfaceItemIdentifier(id))
                if from >= 0, from != i + 1, i + 1 < table.numberOfColumns { table.moveColumn(from, toColumn: i + 1) }
            }
        }

        @objc func columnMoved(_ note: Notification) {
            guard let table, !applyingLayout else { return }
            UserDefaults.standard.set(table.tableColumns.map(\.identifier.rawValue), forKey: "columnOrder")
            announceLayout()
        }

        /// Name cannot be moved, and nothing can be dropped in front of it.
        func tableView(_ tableView: NSTableView, shouldReorderColumn columnIndex: Int, toColumn newColumnIndex: Int) -> Bool {
            // AppKit first asks with -1 when the drag starts; only a drop in front of Name (0) is refused.
            columnIndex > 0 && newColumnIndex != 0
        }

        @objc func columnResized(_ note: Notification) {
            guard !applyingLayout, let col = note.userInfo?["NSTableColumn"] as? NSTableColumn, col.identifier.rawValue != "name" else { return }
            var saved = UserDefaults.standard.dictionary(forKey: "columnWidths") as? [String: Double] ?? [:]
            saved[col.identifier.rawValue] = Double(col.width)
            UserDefaults.standard.set(saved, forKey: "columnWidths")
            announceLayout()
        }

        /// Notification entry point: only a change of the visible width re-fits Name. A scroller appearing changes the
        /// clip height only, and re-fitting then would snap a widened Name back.
        @objc func fillWidth() { fitName(force: false) }

        func fitName(force: Bool) {
            guard let table, let clip = table.enclosingScrollView?.contentView,
                  let name = table.tableColumns.first(where: { $0.identifier.rawValue == "name" }) else { return }
            if !force && abs(clip.bounds.width - lastClipWidth) < 0.5 { return }
            lastClipWidth = clip.bounds.width
            let others = table.tableColumns.filter { $0 !== name && !$0.isHidden }.reduce(CGFloat(0)) { $0 + $1.width }
            let spacing = table.intercellSpacing.width * CGFloat(table.numberOfColumns)
            name.width = max(name.minWidth, clip.bounds.width - others - spacing)
        }
        var headerMenu: NSMenu?

        static let optionalColumns: [(id: String, title: String)] = [
            ("modified", L10n.text("Date Modified")), ("created", L10n.text("Date Created")), ("lastOpened", L10n.text("Date Last Opened")),
            ("added", L10n.text("Date Added")), ("size", L10n.text("Size")), ("kind", L10n.text("Kind")), ("tags", L10n.text("Tags")),
            ("permissions", L10n.text("Permissions")), ("owner", L10n.text("Owner")), ("group", L10n.text("Group")),
        ]

        static func visibleColumns() -> Set<String> {
            if var saved = UserDefaults.standard.array(forKey: "fileColumns") as? [String] {
                // The Tags column is new: switch it on once for lists saved before it existed.
                if !UserDefaults.standard.bool(forKey: "tagsColumnAdded") {
                    UserDefaults.standard.set(true, forKey: "tagsColumnAdded")
                    saved.append("tags")
                    UserDefaults.standard.set(saved, forKey: "fileColumns")
                }
                return Set(saved)
            }
            return ["modified", "kind", "size", "tags"]
        }

        init(_ parent: FileTableView) { self.parent = parent }

        func numberOfRows(in tableView: NSTableView) -> Int { items.count }

        var app: AppModel { parent.app }
        var pane: PaneModel { parent.pane }
        var keyboardItems: [FileItem] { items }
        var isCurrent: Bool { pane.isCurrentFileView(parent.navigationGeneration, mode: 0) }

        func setFileSelection(_ urls: Set<URL>) { pane.selection = urls }

        // MARK: Rename in the row, like Finder

        private struct InlineRename {
            let request: PaneRenameRequest
            let pane: PaneModel
            let field: NSTextField
            let displayedName: String
            let labelColor: NSColor?
            let hiddenExtension: String
        }

        private var inlineRename: InlineRename?
        private var renameEventMonitor: Any?
        var renaming: Bool { inlineRename != nil }
        var inlineRequest: PaneRenameRequest? { inlineRename?.request }
        var needsReload = false

        func beginInlineRename(_ request: PaneRenameRequest) {
            guard isCurrent, !renaming, parent.app.renameRequest(in: pane) == request,
                  let table, let window = table.window,
                  let row = items.firstIndex(where: { $0.url == request.url }),
                  let col = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "name" }) else { return }
            table.scrollRowToVisible(row)
            guard let cell = table.view(atColumn: col, row: row, makeIfNecessary: true) as? NSTableCellView,
                  let field = cell.textField else { return }
            let item = items[row]
            let hidesExtension = !parent.showExtensions && !(item.isDirectory && !item.isPackage)
            let editedName = item.displayName(showExtension: !hidesExtension)
            let hiddenExtension = hidesExtension ? String(item.name.dropFirst(editedName.count)) : ""
            inlineRename = InlineRename(request: request, pane: parent.pane, field: field, displayedName: field.stringValue,
                                        labelColor: field.textColor, hiddenExtension: hiddenExtension)
            parent.pane.isRenaming = true
            lastClickRow = -1
            field.isEditable = true
            field.isSelectable = true
            field.isBezeled = true
            field.bezelStyle = .squareBezel
            field.drawsBackground = true
            field.backgroundColor = .textBackgroundColor
            field.textColor = .textColor
            (field.cell as? NSTextFieldCell)?.backgroundStyle = .normal
            field.delegate = self
            field.stringValue = editedName
            guard window.makeFirstResponder(field), let editor = field.currentEditor() else {
                cancelInlineRename()
                return
            }
            let name = editedName as NSString
            let extLength = (name.pathExtension as NSString).length
            let keepAll = hidesExtension || item.isDirectory || extLength == 0 || name.length == extLength + 1
            editor.selectedRange = NSRange(location: 0, length: keepAll ? name.length : name.length - extLength - 1)

            // Handle clicks even on controls that leave the field editor focused.
            let events: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
            renameEventMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
                guard let self else { return event }
                return self.handleRenameEvent(event)
            }
        }

        private func handleRenameEvent(_ event: NSEvent) -> NSEvent? {
            guard let edit = inlineRename else { return event }
            guard parent.app.renameRequest(in: edit.pane) == edit.request else {
                cancelInlineRename()
                return event
            }
            let field = edit.field
            let window = field.window
            if event.type == .keyDown {
                guard event.window === window else { return event }
                if event.keyCode == 53 {
                    cancelInlineRename()
                    window?.makeFirstResponder(table)
                    return nil
                }
                if event.isUnmodifiedTab, let editor = field.currentEditor(), window?.firstResponder === editor {
                    confirmInlineRename(edit, name: editor.string, endFieldEditing: true)
                    return nil
                }
                return event
            }
            if event.window !== window || !field.visibleRect.contains(field.convert(event.locationInWindow, from: nil)) {
                cancelInlineRename()
                if event.window === window { window?.makeFirstResponder(table) }
            }
            return event
        }

        func cancelInlineRename() {
            guard let edit = inlineRename else { return }
            finishInlineRename(edit, newName: nil, endFieldEditing: true)
        }

        func cancelStaleInlineRename() {
            guard let edit = inlineRename, parent.app.renameRequest(in: edit.pane) != edit.request else { return }
            cancelInlineRename()
            if let request = parent.renameRequest { beginInlineRename(request) }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard let edit = inlineRename, let field = obj.object as? NSTextField, field === edit.field else { return }
            let movement = (obj.userInfo?["NSTextMovement"] as? Int).flatMap(NSTextMovement.init(rawValue:))
            switch movement {
            case .return, .tab, .backtab:
                confirmInlineRename(edit, name: field.stringValue)
            default:
                finishInlineRename(edit, newName: nil)
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText(),
                  let edit = inlineRename, control === edit.field, edit.field.currentEditor() === textView else { return false }
            // Read the live field editor before detaching it. AppKit otherwise still owns it when
            // the end-editing notification arrives and the row's label is restored.
            confirmInlineRename(edit, name: textView.string, endFieldEditing: true)
            return true
        }

        private func confirmInlineRename(_ edit: InlineRename, name: String, endFieldEditing: Bool = false) {
            var newName = name
            if !edit.hiddenExtension.isEmpty, !newName.lowercased().hasSuffix(edit.hiddenExtension.lowercased()) {
                newName += edit.hiddenExtension
            }
            finishInlineRename(edit, newName: newName, endFieldEditing: endFieldEditing)
            table?.window?.makeFirstResponder(table)
        }

        private func finishInlineRename(_ edit: InlineRename, newName: String?, endFieldEditing: Bool = false) {
            inlineRename = nil
            if let renameEventMonitor {
                NSEvent.removeMonitor(renameEventMonitor)
                self.renameEventMonitor = nil
            }
            let field = edit.field
            field.delegate = nil
            if endFieldEditing { field.abortEditing() }
            field.isEditable = false
            field.isSelectable = false
            field.isBezeled = false
            field.drawsBackground = false
            field.stringValue = edit.displayedName
            field.textColor = edit.labelColor
            (field.cell as? NSTextFieldCell)?.backgroundStyle = (field.superview as? NSTableCellView)?.backgroundStyle ?? .normal
            edit.pane.isRenaming = false
            if let newName { parent.app.commitRename(edit.request, name: newName) }
            else { parent.app.cancelRename(edit.request) }
            if needsReload {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.needsReload, !self.renaming else { return }
                    self.needsReload = false
                    self.table?.reloadData()
                }
            }
        }

        /// Lets files be dragged out of the list (Drop Stack, Finder, other apps).
        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard isCurrent, items.indices.contains(row) else { return nil }
            let item = items[row]
            guard pane.fileSystems.allowsTransfer([item.url], to: nil, move: false, knownItems: [item]) else { return nil }
            return PaneFilePasteboard.writer(item.url)
        }

        /// Icons are remembered: asking the system for a file's icon reads the disk, and on a slow or sleeping
        /// external disk that froze the window while rows were drawn. Files share one icon per extension,
        /// folders and bundles keep their own icon (Desktop, Applications …) but are read once.
        private static var iconCache: [String: NSImage] = [:]

        static func rowIcon(for item: FileItem) -> NSImage {
            let ext = item.url.pathExtension.lowercased()
            let key = item.isDirectory ? "folder" : "ext:" + ext
            if let cached = iconCache[key] { return cached }
            let type = item.isDirectory ? UTType.folder : (UTType(filenameExtension: ext) ?? .data)
            let image = NSWorkspace.shared.icon(for: type)
            iconCache[key] = image
            return image
        }

        private func loadRowIcon(for item: FileItem, into icon: NSImageView) {
            guard item.url.isFileURL else {
                if parent.themed, item.isDirectory {
                    icon.image = ThemedFolderIcon.image(.plain, side: iconSide, glyph: false, tint: parent.tint)
                }
                return
            }
            let themed = parent.themed
            let tint = parent.tint
            let side = iconSide
            let wantsPreview = parent.previews && !item.isDirectory
            let linkDestination: Bool? = item.isLink && !item.isPackage && (themed || wantsPreview)
                ? ThemedFolderIcon.cachedLinkDestinationIsFolder(for: item) : false
            let needsLinkLookup = linkDestination == nil
            let preview = wantsPreview && linkDestination != true
            if themed, let linkDestination, let style = ThemedFolderIcon.style(for: item, linkDestinationIsFolder: linkDestination) {
                icon.image = ThemedFolderIcon.image(style.theme, side: side, link: style.link, tint: tint)
                return
            }
            if !needsLinkLookup, preview, let image = PaneFilePreview.cachedImage(for: item, side: side) {
                icon.image = image
                return
            }

            let needsPathIcon = item.isDirectory || item.isPackage || item.isLink
            let cachedPathIcon = needsPathIcon ? PanePathIcon.cachedImage(for: item.url, side: side, item: item) : nil
            if let cachedPathIcon { icon.image = cachedPathIcon }
            let needsPathRead = needsPathIcon && cachedPathIcon == nil
            guard needsLinkLookup || needsPathRead else {
                if preview { Self.loadPreview(of: item, side: side, into: icon) }
                return
            }

            Task { [weak icon] in
                let linksToFolder: Bool
                if let linkDestination { linksToFolder = linkDestination }
                else { linksToFolder = await ThemedFolderIcon.resolveLinkDestination(for: item) }
                if needsLinkLookup, themed, let style = ThemedFolderIcon.style(for: item, linkDestinationIsFolder: linksToFolder) {
                    icon?.image = ThemedFolderIcon.image(style.theme, side: side, link: style.link, tint: tint)
                    return
                }
                let image = needsPathRead ? await PanePathIcon.image(for: item.url, side: side, item: item) : nil
                guard let icon else { return }
                if let image { icon.image = image }
                if preview && !linksToFolder { Self.loadPreview(of: item, side: side, into: icon) }
            }
        }

        fileprivate var rowFont: NSFont {
            .systemFont(ofSize: (13 + max(0, parent.iconSize - 17) * 0.2) * parent.scale)
        }

        private var iconSide: CGFloat { parent.iconSize * parent.scale }
        private var disclosureLeadingInset: CGFloat { parent.nameLeadingInset + 4 }
        private var disclosureWidth: CGFloat { 16 * parent.scale }

        fileprivate var nameIconLeadingInset: CGFloat {
            parent.pane.treeActive ? disclosureLeadingInset + disclosureWidth + 2 : parent.nameLeadingInset + PaneTableView.nameIconInset
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            FileSelectionRowView.make(in: tableView, owner: self, selectionColor: parent.selectionColor)
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let col = tableColumn, row < items.count else { return nil }
            let item = items[row]
            let s = parent.scale
            let id = col.identifier

            let cell = NSTableCellView()
            let text = NSTextField(labelWithString: "")
            text.font = rowFont
            text.alignment = col.headerCell.alignment
            text.lineBreakMode = .byTruncatingTail
            text.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(text)
            cell.textField = text

            if let metadataColumn = metadataColumns[id.rawValue] {
                text.textColor = .secondaryLabelColor
                pin(text, in: cell)
                displayMetadata(for: item, column: metadataColumn, in: cell)
                return cell
            }

            switch id.rawValue {
            case "name":
                let icon = NSImageView()
                icon.imageScaling = .scaleProportionallyUpOrDown
                icon.image = Self.rowIcon(for: item)
                loadRowIcon(for: item, into: icon)
                icon.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(icon)
                cell.imageView = icon
                var nameTrailing = cell.trailingAnchor
                if let error = item.folderReadError {
                    let warning = NSImageView()
                    warning.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: error)
                    warning.contentTintColor = .systemRed
                    warning.imageScaling = .scaleProportionallyUpOrDown
                    warning.translatesAutoresizingMaskIntoConstraints = false
                    cell.addSubview(warning)
                    NSLayoutConstraint.activate([
                        warning.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -PaneTableView.textTrailingInset),
                        warning.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                        warning.widthAnchor.constraint(equalToConstant: 13 * s),
                        warning.heightAnchor.constraint(equalToConstant: 13 * s)
                    ])
                    nameTrailing = warning.leadingAnchor
                    cell.toolTip = error
                }
                text.stringValue = item.displayName(showExtension: parent.showExtensions)
                // In the plain list, folders open in place: a small arrow in front of the icon, one step in per level.
                let indentation = CGFloat(parent.pane.level(of: item.url)) * 18 * s
                if parent.pane.treeActive {
                    let x0 = disclosureLeadingInset + indentation
                    if item.expandable, parent.pane.loading.contains(item.url) {
                        let spinner = NSProgressIndicator()
                        spinner.style = .spinning
                        spinner.controlSize = .small
                        spinner.isIndeterminate = true
                        spinner.translatesAutoresizingMaskIntoConstraints = false
                        cell.addSubview(spinner)
                        NSLayoutConstraint.activate([
                            spinner.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: x0 + 1),
                            spinner.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                            spinner.widthAnchor.constraint(equalToConstant: 14 * s),
                            spinner.heightAnchor.constraint(equalToConstant: 14 * s),
                        ])
                        spinner.startAnimation(nil)
                    } else if item.expandable, parent.pane.fileSystems.allows(.list, at: item.url) {
                        let open = parent.pane.expanded.contains(item.url)
                        let arrow = NSButton()
                        arrow.isBordered = false
                        arrow.imagePosition = .imageOnly
                        arrow.image = NSImage(systemSymbolName: open ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
                            .withSymbolConfiguration(.init(pointSize: 9 * s, weight: .semibold))
                        arrow.contentTintColor = .secondaryLabelColor
                        arrow.focusRingType = .none
                        arrow.target = self
                        arrow.action = #selector(arrowClicked(_:))
                        arrow.translatesAutoresizingMaskIntoConstraints = false
                        cell.addSubview(arrow)
                        NSLayoutConstraint.activate([
                            arrow.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: x0),
                            arrow.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                            arrow.widthAnchor.constraint(equalToConstant: disclosureWidth),
                            arrow.heightAnchor.constraint(equalToConstant: 16 * s),
                        ])
                    }
                }
                NSLayoutConstraint.activate([
                    icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: nameIconLeadingInset + indentation),
                    icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    icon.widthAnchor.constraint(equalToConstant: iconSide),
                    icon.heightAnchor.constraint(equalToConstant: iconSide),
                    text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
                    text.trailingAnchor.constraint(equalTo: nameTrailing, constant: -4),
                    text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
            case "tags":
                var colors: [NSColor] = []
                var names: [String] = []
                for t in item.tags {
                    if let c = TagStore.shared.color(for: t) { colors.append(c) } else { names.append(t) }
                }
                text.stringValue = names.joined(separator: " ")
                text.textColor = .secondaryLabelColor
                cell.toolTip = item.tags.isEmpty ? nil : item.tags.joined(separator: ", ")
                var trailing = text.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -PaneTableView.textTrailingInset)
                if !colors.isEmpty {
                    let dots = TagDotsView(colors: colors, scale: s)
                    dots.translatesAutoresizingMaskIntoConstraints = false
                    cell.addSubview(dots)
                    let dotsLeading = names.isEmpty
                        ? dots.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: PaneTableView.textLeadingInset)
                        : dots.leadingAnchor.constraint(equalTo: text.trailingAnchor, constant: 5)
                    NSLayoutConstraint.activate([
                        dotsLeading,
                        dots.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                        dots.widthAnchor.constraint(equalToConstant: dots.contentWidth),
                        dots.heightAnchor.constraint(equalToConstant: 14 * s),
                    ])
                    if !names.isEmpty {
                        trailing = dots.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -PaneTableView.textTrailingInset)
                        trailing.priority = .defaultHigh
                        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                    }
                }
                NSLayoutConstraint.activate([
                    text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: PaneTableView.textLeadingInset),
                    trailing,
                    text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
            case "size":
                if item.isDirectory && !item.sizeCalculated {
                    text.stringValue = item.sizePending ? "…" : "--"
                } else {
                    text.stringValue = ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
                }
                text.textColor = .secondaryLabelColor
                pin(text, in: cell)
            case "folder":
                text.stringValue = item.folder
                text.textColor = .secondaryLabelColor
                text.lineBreakMode = .byTruncatingHead
                pin(text, in: cell)
            case "permissions", "owner", "group":
                let value: String?
                if id.rawValue == "permissions" {
                    value = item.access?.permissionsText
                    text.font = NSFont.monospacedSystemFont(ofSize: rowFont.pointSize - s, weight: .regular)
                } else {
                    value = id.rawValue == "owner" ? item.access?.owner : item.access?.group
                }
                text.stringValue = value ?? "—"
                text.textColor = .secondaryLabelColor
                cell.toolTip = value
                pin(text, in: cell)
            case "modified", "created", "lastOpened", "added":
                let d = id.rawValue == "modified" ? item.modified : id.rawValue == "created" ? item.created
                    : id.rawValue == "added" ? item.added : item.lastOpened
                text.stringValue = d == .distantPast ? "--" : Self.dateString(d)
                text.textColor = .secondaryLabelColor
                pin(text, in: cell)
            default:
                text.stringValue = item.kind
                text.textColor = .secondaryLabelColor
                pin(text, in: cell)
            }
            return cell
        }

        private func pin(_ text: NSTextField, in cell: NSView) {
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: PaneTableView.textLeadingInset),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -PaneTableView.textTrailingInset),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }

        private static func dateString(_ d: Date) -> String {
            let cal = Calendar.current
            let time = d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute())
            if cal.isDateInToday(d) { return L10n.text("Today, ") + time }
            if cal.isDateInYesterday(d) { return L10n.text("Yesterday, ") + time }
            return d.formatted(.dateTime.day().month(.abbreviated).year())
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard isCurrent, !syncing, let table else { return }
            let urls = Set(table.selectedRowIndexes.compactMap { $0 < items.count ? items[$0].url : nil })
            parent.pane.selection = urls
            (table as? QLTableView)?.fileCommands.reloadPreview()
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard isCurrent, !syncing, let d = tableView.sortDescriptors.first, let key = d.key else { return }
            CommandCatalog["sortBy"].perform(in: CommandContext(app: app, sourcePane: pane, text: key, flag: d.ascending))
        }

        static func comparator(for key: String, ascending: Bool) -> KeyPathComparator<FileItem> {
            let order: SortOrder = ascending ? .forward : .reverse
            let comparator: KeyPathComparator<FileItem>
            switch key {
            case "modified": comparator = KeyPathComparator(\FileItem.modified, order: order)
            case "created": comparator = KeyPathComparator(\FileItem.created, order: order)
            case "lastOpened": comparator = KeyPathComparator(\FileItem.lastOpened, order: order)
            case "added": comparator = KeyPathComparator(\FileItem.added, order: order)
            case "size": comparator = KeyPathComparator(\FileItem.size, order: order)
            case "kind": comparator = KeyPathComparator(\FileItem.kind, comparator: .localizedStandard, order: order)
            case "folder": comparator = KeyPathComparator(\FileItem.folder, comparator: .localizedStandard, order: order)
            case "tags": comparator = KeyPathComparator(\FileItem.tagsText, comparator: .localizedStandard, order: order)
            case "permissions": comparator = KeyPathComparator(\FileItem.permissionBits, order: order)
            case "owner": comparator = KeyPathComparator(\FileItem.ownerName, comparator: .localizedStandard, order: order)
            case "group": comparator = KeyPathComparator(\FileItem.groupName, comparator: .localizedStandard, order: order)
            default: comparator = KeyPathComparator(\FileItem.name, comparator: .localizedStandard, order: order)
            }
            return comparator
        }

        // MARK: Drop onto the list. Dropping on a folder row targets that folder.

        func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                       proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
            guard isCurrent else { return [] }
            if op != .on || !items.indices.contains(row) || !items[row].isDirectory {
                tableView.setDropRow(-1, dropOperation: .on)
            }
            return dropTarget(row: row, operation: op)?.operation(for: info, trackingCursorIn: tableView) ?? []
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                       dropOperation op: NSTableView.DropOperation) -> Bool {
            guard isCurrent, let target = dropTarget(row: row, operation: op) else { return false }
            let operation = target.operation(for: info)
            guard !operation.isEmpty else { return false }
            return target.receive(from: info.draggingPasteboard, move: operation == .move)
        }

        private func dropTarget(row: Int, operation: NSTableView.DropOperation) -> FilePaneDrop? {
            let item = operation == .on && items.indices.contains(row) ? items[row] : nil
            return FilePaneDrop(app: app, pane: pane, item: item)
        }

        /// Replaces the plain file icon with a preview of the file, read in the background.
        static func loadPreview(of item: FileItem, side: CGFloat, into icon: NSImageView) {
            Task { @MainActor [weak icon] in
                if let image = await PaneFilePreview.image(for: item, side: side) {
                    icon?.image = image
                }
            }
        }

        /// A metadata update can keep the existing row views when their files are still in the same order.
        static func columnUpdates(from old: [FileItem], to new: [FileItem], oldLoading: Set<URL>,
                                  loading: Set<URL>, previews: Bool, metadataColumns: [String] = []) -> [String: IndexSet]? {
            guard old.count == new.count else { return nil }
            var updates: [String: IndexSet] = [:]
            for (row, pair) in zip(old, new).enumerated() {
                let (previous, item) = pair
                let url = item.url
                guard previous.url == url else { return nil }
                if previous.name != item.name || previous.isDirectory != item.isDirectory
                    || previous.isPackage != item.isPackage || previous.isLink != item.isLink
                    || previous.folderReadError != item.folderReadError
                    || oldLoading.contains(url) != loading.contains(url)
                    || (item.isLink && (previous.created != item.created || previous.modified != item.modified))
                    || (previews && !item.isDirectory
                        && (previous.created != item.created || previous.modified != item.modified || previous.size != item.size)) {
                    updates["name", default: IndexSet()].insert(row)
                }
                if previous.size != item.size || previous.isDirectory != item.isDirectory
                    || previous.sizePending != item.sizePending || previous.sizeCalculated != item.sizeCalculated {
                    updates["size", default: IndexSet()].insert(row)
                }
                if previous.modified != item.modified { updates["modified", default: IndexSet()].insert(row) }
                if previous.created != item.created { updates["created", default: IndexSet()].insert(row) }
                if previous.modified != item.modified || previous.created != item.created || previous.size != item.size
                    || previous.providerVersion != item.providerVersion || previous.isLink != item.isLink
                    || previous.isDirectory != item.isDirectory {
                    for column in metadataColumns { updates[column, default: IndexSet()].insert(row) }
                }
                if previous.lastOpened != item.lastOpened { updates["lastOpened", default: IndexSet()].insert(row) }
                if previous.added != item.added { updates["added", default: IndexSet()].insert(row) }
                if previous.folder != item.folder { updates["folder", default: IndexSet()].insert(row) }
                if previous.kind != item.kind { updates["kind", default: IndexSet()].insert(row) }
                if previous.tags != item.tags { updates["tags", default: IndexSet()].insert(row) }
                if previous.access?.mode != item.access?.mode { updates["permissions", default: IndexSet()].insert(row) }
                if previous.access?.owner != item.access?.owner { updates["owner", default: IndexSet()].insert(row) }
                if previous.access?.group != item.access?.group { updates["group", default: IndexSet()].insert(row) }
            }
            return updates
        }

        enum BlockChange {
            case inserted(Range<Int>)
            case removed(Range<Int>)
        }

        /// Finds out whether the new list is the old one with one block of rows added or taken away.
        /// The block always sits right below its folder, so it never starts at the first row.
        static func blockChange(from old: [FileItem], to new: [FileItem]) -> BlockChange? {
            guard old.count != new.count else { return nil }
            let grew = old.count < new.count
            let small = grew ? old : new
            let big = grew ? new : old
            let n = big.count - small.count
            var i = 0
            while i < small.count, small[i] == big[i] { i += 1 }
            guard i > 0, small[i...] == big[(i + n)...] else { return nil }
            return grew ? .inserted(i..<(i + n)) : .removed(i..<(i + n))
        }

        func animate(_ change: BlockChange) {
            guard let table else { return }
            let folderRow: Int
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.32
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                table.beginUpdates()
                switch change {
                case .inserted(let r):
                    table.insertRows(at: IndexSet(integersIn: r), withAnimation: [.effectFade, .slideDown])
                case .removed(let r):
                    table.removeRows(at: IndexSet(integersIn: r), withAnimation: [.slideUp])
                }
                table.endUpdates()
            }
            switch change {
            case .inserted(let r), .removed(let r): folderRow = r.lowerBound - 1
            }
            // The arrow of the folder itself turns to the other direction.
            table.reloadData(forRowIndexes: IndexSet(integer: folderRow), columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
        }

        @objc func arrowClicked(_ sender: NSButton) {
            guard isCurrent, let table else { return }
            let row = table.row(for: sender)
            guard row >= 0, row < items.count else { return }
            parent.pane.toggleExpanded(items[row].url)
        }

        /// Right arrow: opens the selected folder in place.
        func expandSelected() -> Bool {
            guard parent.pane.treeActive, let table, table.selectedRowIndexes.count == 1,
                  table.selectedRow < items.count else { return false }
            let item = items[table.selectedRow]
            guard item.expandable, !parent.pane.expanded.contains(item.url),
                  parent.pane.fileSystems.allows(.list, at: item.url) else { return false }
            parent.pane.expand(item.url)
            return true
        }

        /// Left arrow: closes the selected folder, or selects the folder that holds the selected item.
        func collapseSelected() -> Bool {
            guard parent.pane.treeActive, let table, table.selectedRowIndexes.count == 1,
                  table.selectedRow < items.count else { return false }
            let item = items[table.selectedRow]
            if item.expandable, parent.pane.expanded.contains(item.url) {
                parent.pane.collapse(item.url)
                return true
            }
            guard let folder = parent.pane.treeParent(of: item.url) else { return false }
            parent.pane.selection = [folder]
            return true
        }

        @objc func doubleClicked() {
            lastClickRow = -1
            guard isCurrent, let table, items.indices.contains(table.clickedRow) else { return }
            CommandCatalog["open"].perform(in: CommandContext(app: app, sourcePane: pane, selection: [items[table.clickedRow]]))
        }

        // A slow second click on the name of an already selected item starts renaming, as in Finder.
        private var lastClickRow = -1
        private var lastClickTime: TimeInterval = 0

        func resetClickTracking() { lastClickRow = -1 }

        @objc func clicked() {
            guard isCurrent, let table else { return }
            let row = table.clickedRow, col = table.clickedColumn
            let mods = NSEvent.modifierFlags.intersection([.command, .shift, .option, .control])
            guard row >= 0, row < items.count, col >= 0, mods.isEmpty,
                  table.tableColumns[col].identifier.rawValue == "name",
                  table.selectedRowIndexes.count == 1 else { lastClickRow = -1; return }
            let now = ProcessInfo.processInfo.systemUptime
            let gap = now - lastClickTime
            if row == lastClickRow, gap > NSEvent.doubleClickInterval, gap < 2.0 {
                lastClickRow = -1
                let item = items[row]
                if PaneCommandRequirement.selection(.rename).allows(app, in: pane, items: [item]) {
                    CommandCatalog["rename"].perform(in: CommandContext(app: app, sourcePane: pane, selection: [item]))
                }
            } else {
                lastClickRow = row
                lastClickTime = now
            }
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard isCurrent, let table else { return }
            if menu === headerMenu {
                let visible = Self.visibleColumns()
                func columnItem(_ id: String, title: String) -> NSMenuItem {
                    let item = NSMenuItem(title: title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = id
                    item.state = visible.contains(id) ? .on : .off
                    return item
                }
                for col in Self.optionalColumns { menu.addItem(columnItem(col.id, title: col.title)) }
                let metadata = NSMenuItem(title: L10n.text("Metadata"), action: nil, keyEquivalent: "")
                let submenu = NSMenu()
                for source in parent.metadataSources {
                    let entry = NSMenuItem(title: source.name, action: nil, keyEquivalent: "")
                    let fields = NSMenu()
                    for field in source.fields { fields.addItem(columnItem(source.columnID(for: field), title: field.name)) }
                    entry.submenu = fields
                    submenu.addItem(entry)
                }
                metadata.submenu = submenu
                menu.addItem(.separator())
                menu.addItem(metadata)
                return
            }
            parent.app.focusContent(of: parent.pane)
            let row = table.clickedRow
            if row >= 0, row < items.count, !table.selectedRowIndexes.contains(row) {
                table.selectRowIndexes([row], byExtendingSelection: false)
            }
            let selected = row < 0 ? [] : table.selectedRowIndexes.compactMap { items.indices.contains($0) ? items[$0] : nil }
            FileContextMenu.populate(menu, app: parent.app, pane: parent.pane, items: selected)
        }

        @objc private func toggleColumn(_ sender: NSMenuItem) {
            guard let id = sender.representedObject as? String, let table else { return }
            guard CommandCatalog["fileColumn"].perform(in: CommandContext(app: app, sourcePane: pane, text: id)) else { return }
            table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(id))?.isHidden = !Self.visibleColumns().contains(id)
            fitName(force: true)
            announceLayout()
            updateVisibleMetadata()
        }
    }
}

final class FileSelectionRowView: NSTableRowView {
    private static let reuseIdentifier = NSUserInterfaceItemIdentifier("FileSelectionRow")

    private var selectionColor: NSColor? {
        didSet {
            if isSelected, oldValue != selectionColor { needsDisplay = true }
        }
    }

    static func make(in table: NSTableView, owner: AnyObject, selectionColor: Color?) -> FileSelectionRowView {
        let view = table.makeView(withIdentifier: reuseIdentifier, owner: owner) as? FileSelectionRowView
            ?? FileSelectionRowView(frame: .zero)
        view.identifier = reuseIdentifier
        view.selectionColor = selectionColor.map { NSColor($0) }
        return view
    }

    static func updateColor(_ selectionColor: Color?, in table: NSTableView) {
        let color = selectionColor.map { NSColor($0) }
        table.enumerateAvailableRowViews { row, _ in
            (row as? FileSelectionRowView)?.selectionColor = color
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard isEmphasized, selectionHighlightStyle != .none, let selectionColor else {
            super.drawSelection(in: dirtyRect)
            return
        }
        selectionColor.setFill()
        NSBezierPath(rect: dirtyRect.intersection(bounds)).fill()
    }
}

class PaneTableView: NSTableView, PaneContentResponder {
    let paneFocus = PaneFocus()
    private(set) var stripedRows = false
    static let nameIconInset: CGFloat = 8
    static let textLeadingInset: CGFloat = 6
    static let textTrailingInset: CGFloat = 8
    private static let headerTextInset: CGFloat = 2

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { paneFocus.request(in: self) }
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        paneFocus.activate()
        return true
    }

    func configurePaneRows() {
        style = .plain
        intercellSpacing = .zero
        gridStyleMask = []
    }

    func updatePaneRows(height: CGFloat, striped: Bool) {
        guard rowHeight != height || stripedRows != striped else { return }
        if rowHeight != height { rowHeight = height }
        stripedRows = striped
        enclosingScrollView?.contentView.needsDisplay = true
    }

    @discardableResult
    func addPaneColumn(_ id: String, title: String, width: CGFloat, minWidth: CGFloat,
                       alignment: NSTextAlignment = .left) -> NSTableColumn {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        column.title = title
        column.width = width
        column.minWidth = minWidth
        column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true)
        column.headerCell.alignment = alignment
        addTableColumn(column)
        return column
    }

    func makePaneScrollView(headerMenu: NSMenu? = nil, allowsHorizontalScrolling: Bool = false) -> NSScrollView {
        let nativeFrame = headerView?.frame ?? NSRect(x: 0, y: 0, width: 0, height: 28)
        headerView = SortHeaderView(frame: nativeFrame)
        headerView?.menu = headerMenu

        let scroll = NSScrollView()
        scroll.contentView = PaneTableClipView()
        scroll.drawsBackground = false
        backgroundColor = .clear
        usesAlternatingRowBackgroundColors = false
        scroll.documentView = self
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = allowsHorizontalScrolling
        scroll.autohidesScrollers = true
        return scroll
    }

    func updatePaneHeader(column: String?, ascending: Bool, rowFont: NSFont, nameIconLeadingInset: CGFloat) {
        if let column, sortDescriptors.first?.key != column || sortDescriptors.first?.ascending != ascending {
            sortDescriptors = [NSSortDescriptor(key: column, ascending: ascending)]
        }
        let sortedColumn = sortDescriptors.first?.key
        let rowLabel = NSTextField(labelWithString: "")
        rowLabel.font = rowFont
        let headerHeight = headerView?.bounds.height ?? rowHeight
        for column in tableColumns {
            let id = column.identifier.rawValue
            let cell = column.headerCell
            let color: NSColor = id == sortedColumn ? .labelColor : .secondaryLabelColor
            if cell.textColor != color { cell.textColor = color }

            // Align Name with the row icon and the other headings with their row text.
            let rowBounds = NSRect(x: 0, y: 0, width: column.width, height: rowHeight)
            let headerBounds = NSRect(x: 0, y: 0, width: column.width, height: headerHeight)
            let rowText = rowLabel.cell?.titleRect(forBounds: rowBounds) ?? rowBounds
            let headerText = cell.titleRect(forBounds: headerBounds)
            let leadingEdge = id == "name" ? nameIconLeadingInset : Self.textLeadingInset + rowText.minX

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = cell.alignment
            paragraph.lineBreakMode = cell.lineBreakMode
            paragraph.firstLineHeadIndent = max(0, leadingEdge - headerText.minX - Self.headerTextInset)
            paragraph.tailIndent = min(0, rowText.maxX - Self.textTrailingInset - headerText.maxX + Self.headerTextInset)

            let currentTitle = cell.attributedStringValue
            let title = NSMutableAttributedString(attributedString: currentTitle)
            title.addAttributes([.paragraphStyle: paragraph, .foregroundColor: color],
                                range: NSRange(location: 0, length: title.length))
            if !title.isEqual(to: currentTitle) { cell.attributedStringValue = title }
        }
        headerView?.needsDisplay = true
    }
}

/// One background spans the entire viewport, including the space outside the table's frame.
private final class PaneTableClipView: NSClipView {
    override var isOpaque: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let table = documentView as? PaneTableView, table.stripedRows, table.rowHeight > 0 else {
            NSColor.controlBackgroundColor.setFill()
            NSBezierPath(rect: dirtyRect).fill()
            return
        }

        let colors = NSColor.alternatingContentBackgroundColors
        let background = colors.first ?? .controlBackgroundColor
        background.setFill()
        NSBezierPath(rect: dirtyRect).fill()

        // Anchor the pattern to the table so the bands scroll with the rows.
        let area = table.convert(dirtyRect, from: self)
        let height = table.rowHeight + table.intercellSpacing.height
        let origin = table.bounds.minY
        let first = Int(((area.minY - origin) / height).rounded(.down))
        let firstStripe = first.isMultiple(of: 2) ? first + 1 : first
        (colors.dropFirst().first ?? background).setFill()
        for y in stride(from: origin + CGFloat(firstStripe) * height, to: area.maxY, by: 2 * height) {
            let band = NSRect(x: area.minX, y: y, width: area.width, height: height)
            NSBezierPath(rect: convert(band, from: table).intersection(dirtyRect)).fill()
        }
    }
}

/// Table input reveals keyboard destinations and delegates file commands to the shared handler.
final class QLTableView: PaneTableView {
    weak var qlSource: FileTableView.Coordinator?
    lazy var fileCommands: FilePaneCommands = {
        let commands = FilePaneCommands()
        commands.responder = self
        return commands
    }()

    override func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
        // Let FilePaneDrop handle Command and Option with both operations available.
        true
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        FilePaneDragCursor.shared.stop(in: self)
        if PaneTableView.instancesRespond(to: #selector(NSView.draggingExited(_:))) {
            super.draggingExited(sender)
        }
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        FilePaneDragCursor.shared.stop(in: self)
    }

    override func mouseDown(with event: NSEvent) {
        fileCommands.clearQuickFind()
        super.mouseDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        fileCommands.clearQuickFind()
        return true
    }

    override func selectAll(_ sender: Any?) {
        if !fileCommands.perform("selectAll") { super.selectAll(sender) }
    }

    @objc func copy(_ sender: Any?) { fileCommands.perform("copyToClipboard") }
    @objc func paste(_ sender: Any?) { fileCommands.perform("paste") }

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        if fileCommands.canSendSelection(as: sendType, returnType: returnType) { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    @objc func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        fileCommands.writeSelection(to: pasteboard)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self,
           paneFocus.handleShortcut(event, isEditing: qlSource?.renaming == true) || fileCommands.handleKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if paneFocus.handleShortcut(event, isEditing: qlSource?.renaming == true) { return }
        guard qlSource?.isCurrent == true else { return }
        if fileCommands.handleKey(event) { return }
        if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            if moveSelectionForNavigationKey(event) { return }
            if event.keyCode == 124, qlSource?.expandSelected() == true { return }
            if event.keyCode == 123, qlSource?.collapseSelected() == true { return }
        }
        super.keyDown(with: event)
    }

    private func moveSelectionForNavigationKey(_ event: NSEvent) -> Bool {
        guard numberOfRows > 0, let key = PaneNavigationKey(event) else { return false }
        let viewport = keyboardViewport
        let destination: Int
        switch key {
        case .up, .down:
            guard selectedRow >= 0, selectedRowIndexes.count == 1 else { return false }
            destination = selectedRow + (key == .up ? -1 : 1)
        case .home:
            destination = 0
        case .end:
            destination = numberOfRows - 1
        case .pageUp, .pageDown:
            let upwards = key == .pageUp
            if selectedRow < 0 {
                let visibleRows = rows(in: viewport)
                guard visibleRows.length > 0 else { return false }
                destination = upwards ? visibleRows.location : NSMaxRange(visibleRows) - 1
            } else {
                let page = max(1, Int(viewport.height / (rowHeight + intercellSpacing.height)))
                destination = selectedRow + (upwards ? -page : page)
            }
        default:
            return false
        }

        let row = min(max(0, destination), numberOfRows - 1)
        revealKeyboardRow(row, in: viewport)
        let selection = IndexSet(integer: row)
        if selectedRowIndexes != selection { selectRowIndexes(selection, byExtendingSelection: false) }
        return true
    }

    private var keyboardViewport: NSRect {
        var viewport = visibleRect
        // The pinned header can cover rows inside the table's reported visible rectangle.
        if let header = headerView, header.superview != nil, !header.isHidden {
            let covered = viewport.intersection(convert(header.bounds, from: header))
            if !covered.isEmpty {
                viewport.size.height = viewport.maxY - covered.maxY
                viewport.origin.y = covered.maxY
            }
        }
        return viewport
    }

    private func revealKeyboardRow(_ row: Int, in viewport: NSRect) {
        guard !viewport.isEmpty, let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        let frame = convert(rect(ofRow: row), to: clip)
        let visible = convert(viewport, to: clip)
        var bounds = clip.bounds
        if frame.minY < visible.minY {
            bounds.origin.y += frame.minY - visible.minY
        } else if frame.maxY > visible.maxY {
            bounds.origin.y += frame.maxY - visible.maxY
        } else {
            return
        }
        // Move the viewport immediately so key repeats calculate from the updated bounds.
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { fileCommands.canPreview }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { fileCommands.beginPreview(in: panel) }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { fileCommands.endPreview(in: panel) }
}

/// Column header where a quick second click sorts again. AppKit counts it as a double-click and skips the sort.
final class SortHeaderView: NSTableHeaderView {
    override func mouseDown(with event: NSEvent) {
        guard event.clickCount > 1, let table = tableView else { super.mouseDown(with: event); return }
        let point = convert(event.locationInWindow, from: nil)
        let index = column(at: point)
        guard index >= 0, index < table.tableColumns.count,
              let proto = table.tableColumns[index].sortDescriptorPrototype else { super.mouseDown(with: event); return }
        // Near a column edge a double-click auto-sizes the column; leave that to AppKit.
        let rect = headerRect(ofColumn: index)
        if point.x < rect.minX + 5 || point.x > rect.maxX - 5 { super.mouseDown(with: event); return }
        let current = table.sortDescriptors.first
        let ascending = current?.key == proto.key ? !(current?.ascending ?? true) : proto.ascending
        table.sortDescriptors = [NSSortDescriptor(key: proto.key, ascending: ascending)]
    }
}
