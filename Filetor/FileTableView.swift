import SwiftUI
import AppKit
import Quartz
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// AppKit file list: flat full-width stripes that run to the bottom, right-aligned Size column and header.
struct FileTableView: NSViewRepresentable {
    let pane: PaneModel
    let app: AppModel
    let items: [FileItem]
    let selection: Set<URL>
    let sortOrder: [KeyPathComparator<FileItem>]
    let scale: CGFloat
    let striped: Bool
    let compact: Bool
    let iconSize: CGFloat
    let showExtensions: Bool
    let previews: Bool
    let themed: Bool
    let tint: Int
    let loading: Set<URL>
    var showFolder = false

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let c = context.coordinator
        let table = QLTableView()
        table.qlSource = c
        table.fileCommands.target = { [weak c] in c }
        table.configurePaneRows()
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.dataSource = c
        table.delegate = c
        table.target = c
        table.action = #selector(Coordinator.clicked)
        table.doubleAction = #selector(Coordinator.doubleClicked)
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)

        func add(_ id: String, _ title: String, _ width: CGFloat, min: CGFloat, right: Bool = false) {
            table.addPaneColumn(id, title: title, width: Coordinator.savedWidth(id) ?? width,
                                minWidth: min, alignment: right ? .right : .left)
        }
        add("name", "Name", 320, min: 140)
        add("folder", "Folder", 200, min: 80)
        add("tags", "Tags", 150, min: 60)
        add("modified", "Date Modified", 150, min: 100)
        add("created", "Date Created", 150, min: 100)
        add("lastOpened", "Date Last Opened", 160, min: 100)
        add("added", "Date Added", 150, min: 100)
        add("kind", "Kind", 130, min: 80)
        add("size", "Size", 90, min: 60, right: true)
        let visible = Coordinator.visibleColumns()
        for col in table.tableColumns { col.isHidden = col.identifier.rawValue != "name" && !visible.contains(col.identifier.rawValue) }
        // Saved column order; Name always stays first.
        let order = (UserDefaults.standard.array(forKey: "columnOrder") as? [String] ?? []).filter { $0 != "name" }
        for (i, id) in order.enumerated() {
            let from = table.column(withIdentifier: NSUserInterfaceItemIdentifier(id))
            if from >= 0, from != i + 1, i + 1 < table.numberOfColumns { table.moveColumn(from, toColumn: i + 1) }
        }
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
        DispatchQueue.main.async { c.fillWidth() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.parent = self
        guard let table = c.table else { return }

        let settings = [scale, striped ? 1 : 0, compact ? 1 : 0, iconSize, showExtensions ? 1 : 0, previews ? 1 : 0, themed ? 1 : 0, CGFloat(tint)]
        let settingsChanged = settings != c.lastSettings
        let itemsChanged = items != c.items
        c.lastSettings = settings
        let oldItems = c.items
        let oldLoading = c.loading
        c.loading = loading
        c.items = items

        table.usesAlternatingRowBackgroundColors = striped
        // A larger icon makes the row taller. At the default size the rows stay as they were.
        // The row grows with the icon and keeps some air above and below: 8 pt at the default size, 0.4 pt more per extra point.
        let rowPadding = 8 + max(0, iconSize - 17) * 0.4
        table.rowHeight = max((compact ? 20 : 25) * scale, iconSize > 17 ? (iconSize + rowPadding) * scale : 0)

        c.syncing = true
        let sort = sortOrder.first
        table.updatePaneSort(column: sort.map { Coordinator.key(for: $0) }, ascending: sort?.order == .forward)
        if let fc = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("folder")), fc.isHidden == showFolder {
            fc.isHidden = !showFolder
            c.fitName(force: true)
        }
        if itemsChanged || settingsChanged {
            // Reloading while a name is being edited would end the edit, so it waits until the edit is over.
            if c.renaming {
                c.needsReload = true
            } else if !settingsChanged, app.renameTarget == nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                      let change = Coordinator.blockChange(from: oldItems, to: items) {
                // A folder was opened or closed in place: its rows slide in or out instead of the list jumping.
                c.animate(change)
            } else {
                table.reloadData()
            }
        }
        // A folder started or finished reading: only its row changes (arrow or spinner).
        if loading != oldLoading, !itemsChanged, !settingsChanged, !c.renaming {
            let changed = items.indices.filter { oldLoading.contains(items[$0].url) != loading.contains(items[$0].url) }
            if !changed.isEmpty {
                table.reloadData(forRowIndexes: IndexSet(changed), columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
            }
        }
        // Rename happens in the row. Only the pane that holds the item starts it (the active one when both do).
        if let target = app.renameTarget, !c.renaming, items.contains(where: { $0.url == target }),
           pane === app.active || !app.active.items.contains(where: { $0.url == target }) {
            DispatchQueue.main.async { c.beginInlineRename(target) }
        }
        let rows = IndexSet(items.indices.filter { selection.contains(items[$0].url) })
        if table.selectedRowIndexes != rows { table.selectRowIndexes(rows, byExtendingSelection: false) }
        c.syncing = false
    }

    // MARK: Coordinator

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSTextFieldDelegate, FilePaneCommandTarget {
        var parent: FileTableView
        var loading = Set<URL>()
        weak var table: PaneTableView?
        var items: [FileItem] = []
        var lastSettings: [CGFloat] = []
        var syncing = false

        private var lastClipWidth: CGFloat = 0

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
        }

        private func announceLayout() {
            guard !applyingLayout else { return }
            NotificationCenter.default.post(name: Self.layoutChangedName, object: table)
        }

        private func applyLayout() {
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
            let order = (UserDefaults.standard.array(forKey: "columnOrder") as? [String] ?? []).filter { $0 != "name" }
            for (i, id) in order.enumerated() {
                let from = table.column(withIdentifier: NSUserInterfaceItemIdentifier(id))
                if from >= 0, from != i + 1, i + 1 < table.numberOfColumns { table.moveColumn(from, toColumn: i + 1) }
            }
            fitName(force: true)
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
            ("modified", "Date Modified"), ("created", "Date Created"), ("lastOpened", "Date Last Opened"),
            ("added", "Date Added"), ("size", "Size"), ("kind", "Kind"), ("tags", "Tags"),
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

        static func key(for c: KeyPathComparator<FileItem>) -> String {
            if c.keyPath == \FileItem.modified as PartialKeyPath<FileItem> { return "modified" }
            if c.keyPath == \FileItem.created as PartialKeyPath<FileItem> { return "created" }
            if c.keyPath == \FileItem.lastOpened as PartialKeyPath<FileItem> { return "lastOpened" }
            if c.keyPath == \FileItem.added as PartialKeyPath<FileItem> { return "added" }
            if c.keyPath == \FileItem.size as PartialKeyPath<FileItem> { return "size" }
            if c.keyPath == \FileItem.kind as PartialKeyPath<FileItem> { return "kind" }
            if c.keyPath == \FileItem.folder as PartialKeyPath<FileItem> { return "folder" }
            if c.keyPath == \FileItem.tagsText as PartialKeyPath<FileItem> { return "tags" }
            return "name"
        }

        func numberOfRows(in tableView: NSTableView) -> Int { items.count }

        var app: AppModel { parent.app }
        var pane: PaneModel { parent.pane }
        var visibleFiles: [FileItem] { items }
        var commandDirectory: URL { pane.currentURL }

        func setFileSelection(_ urls: Set<URL>) { pane.selection = urls }

        // MARK: Rename in the row, like Finder

        var renaming = false
        var needsReload = false
        private var renameOriginal = ""
        private var renameShown = ""
        /// Extension (with the dot) that is not shown while renaming and is added back when the name is confirmed.
        private var renameExtension = ""

        func beginInlineRename(_ url: URL) {
            guard !renaming, let table,
                  let row = items.firstIndex(where: { $0.url == url }),
                  let col = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "name" }) else { return }
            table.scrollRowToVisible(row)
            guard let cell = table.view(atColumn: col, row: row, makeIfNecessary: true) as? NSTableCellView,
                  let field = cell.textField else { return }
            renaming = true
            parent.pane.isRenaming = true
            renameOriginal = items[row].name
            renameShown = field.stringValue
            let hidesExtension = !parent.showExtensions && !(items[row].isDirectory && !items[row].isPackage)
            let editedName = hidesExtension ? items[row].displayName(showExtension: false) : renameOriginal
            renameExtension = hidesExtension ? String(renameOriginal.dropFirst(editedName.count)) : ""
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
            table.window?.makeFirstResponder(field)
            if hidesExtension {
                field.currentEditor()?.selectedRange = NSRange(location: 0, length: (editedName as NSString).length)
            } else if let editor = field.currentEditor() {
                let name = renameOriginal as NSString
                let ext = name.pathExtension
                let keepAll = items[row].isDirectory || ext.isEmpty || name.length == ext.count + 1
                editor.selectedRange = NSRange(location: 0, length: keepAll ? name.length : name.length - ext.count - 1)
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard renaming, let field = obj.object as? NSTextField else { return }
            renaming = false
            parent.pane.isRenaming = false
            let cancelled = (obj.userInfo?["NSTextMovement"] as? Int) == NSTextMovement.cancel.rawValue
            var newName = field.stringValue
            if !renameExtension.isEmpty, !newName.lowercased().hasSuffix(renameExtension.lowercased()) { newName += renameExtension }
            renameExtension = ""
            field.isEditable = false
            field.isSelectable = false
            field.isBezeled = false
            field.drawsBackground = false
            field.stringValue = renameShown
            table?.window?.makeFirstResponder(table)
            if cancelled {
                parent.app.renameTarget = nil
            } else {
                parent.app.renameText = newName
                parent.app.commitRename()
            }
            if needsReload {
                needsReload = false
                DispatchQueue.main.async { [weak self] in self?.table?.reloadData() }
            }
        }

        /// Lets files be dragged out of the list (Drop Stack, Finder, other apps).
        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard row < items.count else { return nil }
            return items[row].url as NSURL
        }

        /// Icons are remembered: asking the system for a file's icon reads the disk, and on a slow or sleeping
        /// external disk that froze the window while rows were drawn. Files share one icon per extension,
        /// folders and bundles keep their own icon (Desktop, Applications …) but are read once.
        private static var iconCache: [String: NSImage] = [:]

        static func rowIcon(for item: FileItem) -> NSImage {
            let key: String
            if item.isDirectory || item.isPackage || item.isLink {
                key = "path:" + item.url.path
            } else {
                key = "ext:" + item.url.pathExtension.lowercased()
            }
            if let cached = iconCache[key] { return cached }
            let image: NSImage
            if key.hasPrefix("ext:") {
                let ext = item.url.pathExtension
                let type = ext.isEmpty ? UTType.data : (UTType(filenameExtension: ext) ?? .data)
                image = NSWorkspace.shared.icon(for: type)
            } else {
                image = NSWorkspace.shared.icon(forFile: item.url.path)
            }
            iconCache[key] = image
            return image
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let col = tableColumn, row < items.count else { return nil }
            let item = items[row]
            let s = parent.scale
            let font = NSFont.systemFont(ofSize: (13 + max(0, parent.iconSize - 17) * 0.2) * s)
            let id = col.identifier

            let cell = NSTableCellView()
            let text = NSTextField(labelWithString: "")
            text.font = font
            text.lineBreakMode = .byTruncatingTail
            text.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(text)
            cell.textField = text

            switch id.rawValue {
            case "name":
                let icon = NSImageView()
                icon.imageScaling = .scaleProportionallyUpOrDown
                icon.image = Self.rowIcon(for: item)
                let iconSide = parent.iconSize * s
                if parent.themed, let style = ThemedFolderIcon.style(for: item) {
                    icon.image = ThemedFolderIcon.image(style.theme, side: iconSide, link: style.link)
                }
                if parent.previews, !item.isDirectory {
                    Self.loadPreview(of: item, side: iconSide, into: icon)
                }
                icon.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(icon)
                cell.imageView = icon
                text.stringValue = item.displayName(showExtension: parent.showExtensions)
                // In the plain list, folders open in place: a small arrow in front of the icon, one step in per level.
                var iconLeading: CGFloat = 8
                if parent.pane.treeActive {
                    let x0 = 4 + CGFloat(parent.pane.level(of: item.url)) * 18 * s
                    iconLeading = x0 + 16 * s + 2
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
                    } else if item.expandable {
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
                            arrow.widthAnchor.constraint(equalToConstant: 16 * s),
                            arrow.heightAnchor.constraint(equalToConstant: 16 * s),
                        ])
                    }
                }
                NSLayoutConstraint.activate([
                    icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: iconLeading),
                    icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    icon.widthAnchor.constraint(equalToConstant: iconSide),
                    icon.heightAnchor.constraint(equalToConstant: iconSide),
                    text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
                    text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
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
                var leading = text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4)
                if !colors.isEmpty {
                    let dots = TagDotsView(colors: colors, scale: s)
                    dots.translatesAutoresizingMaskIntoConstraints = false
                    cell.addSubview(dots)
                    NSLayoutConstraint.activate([
                        dots.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                        dots.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                        dots.widthAnchor.constraint(equalToConstant: dots.contentWidth),
                        dots.heightAnchor.constraint(equalToConstant: 14 * s),
                    ])
                    leading = text.leadingAnchor.constraint(equalTo: dots.trailingAnchor, constant: names.isEmpty ? 0 : 5)
                }
                NSLayoutConstraint.activate([
                    leading,
                    text.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -8),
                    text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
            case "size":
                if item.isDirectory && !item.sizeCalculated {
                    text.stringValue = UserDefaults.standard.bool(forKey: "calculateFolderSizes") ? "…" : "--"
                } else {
                    text.stringValue = ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
                }
                text.textColor = .secondaryLabelColor
                text.alignment = .right
                pin(text, in: cell)
            case "folder":
                text.stringValue = item.folder
                text.textColor = .secondaryLabelColor
                text.lineBreakMode = .byTruncatingHead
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
                text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }

        private static func dateString(_ d: Date) -> String {
            let cal = Calendar.current
            let time = d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute())
            if cal.isDateInToday(d) { return "Today, " + time }
            if cal.isDateInYesterday(d) { return "Yesterday, " + time }
            return d.formatted(.dateTime.day().month(.abbreviated).year())
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !syncing, let table else { return }
            let urls = Set(table.selectedRowIndexes.compactMap { $0 < items.count ? items[$0].url : nil })
            parent.pane.selection = urls
            (table as? QLTableView)?.fileCommands.reloadPreview()
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !syncing, let d = tableView.sortDescriptors.first, let key = d.key else { return }
            let order: SortOrder = d.ascending ? .forward : .reverse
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
            default: comparator = KeyPathComparator(\FileItem.name, comparator: .localizedStandard, order: order)
            }
            parent.pane.sortOrder = [comparator]
        }

        // MARK: Drop onto the list (copy; hold ⌘ to move). Dropping on a folder row targets that folder.

        func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                       proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
            if op != .on || !items.indices.contains(row) || !items[row].isDirectory {
                tableView.setDropRow(-1, dropOperation: .on)
            }
            return dropTarget(row: row, operation: op).operation(allowed: info.draggingSourceOperationMask)
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                       dropOperation op: NSTableView.DropOperation) -> Bool {
            let target = dropTarget(row: row, operation: op)
            let operation = target.operation(allowed: info.draggingSourceOperationMask)
            guard !operation.isEmpty else { return false }
            return target.receive(from: info.draggingPasteboard, move: operation == .move)
        }

        private func dropTarget(row: Int, operation: NSTableView.DropOperation) -> FilePaneDrop {
            let directory = operation == .on && items.indices.contains(row) && items[row].isDirectory
                ? items[row].url : commandDirectory
            return FilePaneDrop(app: app, directory: directory)
        }

        private static let previewCache = NSCache<NSString, NSImage>()

        /// Replaces the plain file icon with a preview of the file, read in the background.
        static func loadPreview(of item: FileItem, side: CGFloat, into icon: NSImageView) {
            // Previews are read in steps of 16 points, so dragging the size slider does not start a new read per step.
            let side = (side / 16).rounded(.up) * 16
            let key = "\(item.url.path)|\(Int(side))|\(item.modified.timeIntervalSince1970)" as NSString
            if let hit = previewCache.object(forKey: key) { icon.image = hit; return }
            let request = QLThumbnailGenerator.Request(
                fileAt: item.url,
                size: CGSize(width: side, height: side),
                scale: NSScreen.main?.backingScaleFactor ?? 2,
                representationTypes: .thumbnail
            )
            Task { @MainActor in
                if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                    let image = rep.nsImage
                    previewCache.setObject(image, forKey: key)
                    icon.image = image
                }
            }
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
            guard let table else { return }
            let row = table.row(for: sender)
            guard row >= 0, row < items.count else { return }
            parent.pane.toggleExpanded(items[row].url)
        }

        /// Right arrow: opens the selected folder in place.
        func expandSelected() -> Bool {
            guard parent.pane.treeActive, let table, table.selectedRowIndexes.count == 1,
                  table.selectedRow < items.count else { return false }
            let item = items[table.selectedRow]
            guard item.expandable, !parent.pane.expanded.contains(item.url) else { return false }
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
            guard parent.pane.level(of: item.url) > 0 else { return false }
            parent.pane.selection = [item.url.deletingLastPathComponent()]
            return true
        }

        @objc func doubleClicked() {
            lastClickRow = -1
            guard let table, table.clickedRow >= 0, table.clickedRow < items.count else { return }
            parent.pane.open([items[table.clickedRow].url])
        }

        // A slow second click on the name of an already selected item starts renaming, as in Finder.
        private var lastClickRow = -1
        private var lastClickTime: TimeInterval = 0

        @objc func clicked() {
            guard let table else { return }
            let row = table.clickedRow, col = table.clickedColumn
            let mods = NSEvent.modifierFlags.intersection([.command, .shift, .option, .control])
            guard row >= 0, row < items.count, col >= 0, mods.isEmpty,
                  table.tableColumns[col].identifier.rawValue == "name",
                  table.selectedRowIndexes.count == 1 else { lastClickRow = -1; return }
            let now = ProcessInfo.processInfo.systemUptime
            let gap = now - lastClickTime
            if row == lastClickRow, gap > NSEvent.doubleClickInterval, gap < 2.0 {
                lastClickRow = -1
                parent.app.beginRename([items[row].url])
            } else {
                lastClickRow = row
                lastClickTime = now
            }
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let table else { return }
            if menu === headerMenu {
                let visible = Self.visibleColumns()
                for col in Self.optionalColumns {
                    let mi = NSMenuItem(title: col.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
                    mi.target = self
                    mi.representedObject = col.id
                    mi.state = visible.contains(col.id) ? .on : .off
                    menu.addItem(mi)
                }
                return
            }
            // A right-click does not pass the tap gesture that makes a pane active, so make this pane the active one
            // here: the menu commands (New Folder, Rename, Compress …) act on the active pane.
            parent.app.activate(parent.pane)
            let row = table.clickedRow
            if row >= 0, row < items.count, !table.selectedRowIndexes.contains(row) {
                table.selectRowIndexes([row], byExtendingSelection: false)
            }
            let selected = row < 0 ? [] : table.selectedRowIndexes.compactMap { items.indices.contains($0) ? items[$0] : nil }
            FileContextMenu.populate(menu, app: parent.app, pane: parent.pane, items: selected)
        }

        @objc private func toggleColumn(_ sender: NSMenuItem) {
            guard let id = sender.representedObject as? String, let table else { return }
            var visible = Self.visibleColumns()
            if visible.contains(id) { visible.remove(id) } else { visible.insert(id) }
            UserDefaults.standard.set(Array(visible), forKey: "fileColumns")
            table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(id))?.isHidden = !visible.contains(id)
            fitName(force: true)
            announceLayout()
        }
    }
}


class PaneTableView: NSTableView {
    func configurePaneRows() {
        style = .plain
        intercellSpacing = .zero
        gridStyleMask = []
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
        scroll.documentView = self
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = allowsHorizontalScrolling
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        return scroll
    }

    func updatePaneSort(column: String?, ascending: Bool) {
        if let column, sortDescriptors.first?.key != column || sortDescriptors.first?.ascending != ascending {
            sortDescriptors = [NSSortDescriptor(key: column, ascending: ascending)]
        }
        let sortedColumn = sortDescriptors.first?.key
        let inactiveColor = NSColor.labelColor.withAlphaComponent(0.45)
        for column in tableColumns {
            column.headerCell.textColor = column.identifier.rawValue == sortedColumn ? .labelColor : inactiveColor
        }
        headerView?.needsDisplay = true
    }

    // Keep alternating stripes on AppKit's standard drawing path.
    override func drawBackground(inClipRect clipRect: NSRect) {
        super.drawBackground(inClipRect: clipRect)
    }
}

/// Table input keeps the native row navigation and delegates file commands to the shared handler.
final class QLTableView: PaneTableView, PaneFocusTarget {
    weak var qlSource: FileTableView.Coordinator?
    lazy var fileCommands: FilePaneCommands = {
        let commands = FilePaneCommands()
        commands.responder = self
        return commands
    }()

    var canTakeFocus: (() -> Bool)? {
        { [weak self] in
            guard let source = self?.qlSource else { return false }
            return source.app.canFocusContent(of: source.pane)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { requestFocus() }
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        if let source = qlSource { source.app.activate(source.pane) }
        return true
    }

    override func selectAll(_ sender: Any?) {
        if !fileCommands.perform(.selectAll) { super.selectAll(sender) }
    }

    @objc func copy(_ sender: Any?) { fileCommands.perform(.copy) }
    @objc func paste(_ sender: Any?) { fileCommands.perform(.paste) }

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        if fileCommands.canSendSelection(as: sendType, returnType: returnType) { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    @objc func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        fileCommands.writeSelection(to: pasteboard)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, fileCommands.handleKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if fileCommands.handleKey(event) { return }
        if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            if PaneNavigationKey(event) == .right, qlSource?.expandSelected() == true { return }
            if PaneNavigationKey(event) == .left, qlSource?.collapseSelected() == true { return }
        }
        super.keyDown(with: event)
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
