import AppKit
import HighlightSwift
import SwiftUI
import UniformTypeIdentifiers

struct ExternalToolsSettings: View {
    let toolbar: ToolbarModel
    let scale: CGFloat
    var store = ExternalToolStore.shared
    @Environment(\.closePanel) private var closePanel
    @State private var editing: ExternalTool?
    @State private var showScriptHelpers = false

    var body: some View {
        if showScriptHelpers {
            ScriptHelpersEditor(draft: store.scriptHelpers, scale: scale) { draft in
                if let draft { store.scriptHelpers = draft }
                showScriptHelpers = false
            }
        } else if let editing {
            ExternalToolEditor(tool: editing, scale: scale) { tool in
                if let tool { store.save(tool) }
                self.editing = nil
            }
            .id(editing.id)
        } else {
            toolList
        }
    }

    private var toolList: some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            if store.items.isEmpty {
                Text(L10n.text("No external tools yet."))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ExternalToolsTable(tools: store.items, scale: scale,
                                   selectionColor: AccentStore.shared.customColor, move: store.move,
                                   edit: { editing = $0 }, remove: remove)
                    .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(Color(nsColor: .separatorColor))
                            .frame(height: 1)
                            .allowsHitTesting(false)
                    }
            }
            HStack {
                Button(L10n.text("Add Tool…")) { editing = ExternalTool() }
                    .buttonStyle(PathsButtonStyle(scale: scale, prominent: true))
                Spacer()
                Button(L10n.text("Script Helpers…")) { showScriptHelpers = true }
                    .buttonStyle(PathsButtonStyle(scale: scale))
            }
        }
        .background {
            Button("") { closePanel() }.keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0)
        }
    }

    private func remove(_ tool: ExternalTool) {
        if toolbar.contains(tool.commandID) { toolbar.toggle(tool.commandID) }
        store.remove(tool)
    }
}

private struct ScriptHelpersEditor: View {
    @State var draft: String
    let scale: CGFloat
    let finish: (String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            Text(L10n.text("Script Helpers")).fontWeight(.semibold)
            Text(L10n.text("Shared functions available to every external script."))
                .font(.system(size: 11 * scale)).foregroundStyle(.secondary)
            ExternalScriptField(text: $draft, scale: scale, title: L10n.text("Script Helpers"), scrolls: true, cancel: cancel)
            HStack(spacing: 10 * scale) {
                Spacer()
                Button(L10n.text("Cancel"), action: cancel)
                    .buttonStyle(PathsButtonStyle(scale: scale))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("Save")) { finish(draft) }
                    .buttonStyle(PathsButtonStyle(scale: scale, prominent: true))
            }
        }
    }

    private func cancel() { finish(nil) }
}

private struct ExternalToolsTable: NSViewRepresentable {
    let tools: [ExternalTool]
    let scale: CGFloat
    let selectionColor: Color?
    let move: (UUID, Int) -> Bool
    let edit: (ExternalTool) -> Void
    let remove: (ExternalTool) -> Void

    private static let dragType = NSPasteboard.PasteboardType("com.anteo.filetor.external-tool")
    private static let headerTextInset: CGFloat = 2
    private var cellInset: CGFloat { 4 * scale }
    private var iconSize: CGFloat { 20 * scale }
    private var iconSpacing: CGFloat { 8 * scale }
    private var rowHeight: CGFloat { 42 * scale }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = ToolTableView()
        table.style = .plain
        table.backgroundColor = .controlBackgroundColor
        table.intercellSpacing = .zero
        table.gridStyleMask = .solidHorizontalGridLineMask
        table.allowsColumnReordering = false
        table.allowsColumnResizing = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.setAccessibilityLabel(L10n.text("External Tools"))
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.registerForDraggedTypes([Self.dragType])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)

        for (id, title) in [("grip", ""), ("name", L10n.text("Name")),
                            ("fileTypes", L10n.text("Extensions / MIME")), ("actions", "")] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.resizingMask = id == "name" ? .autoresizingMask : []
            table.addTableColumn(column)
        }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        configure(table)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? ToolTableView else { return }
        let coordinator = context.coordinator
        let previous = coordinator.parent
        coordinator.parent = self
        if previous.selectionColor != selectionColor {
            FileSelectionRowView.updateColor(selectionColor, in: table)
        }
        guard previous.tools != tools || previous.scale != scale else { return }
        let selection = table.selectedRow
        let selectedID = previous.tools.indices.contains(selection) ? previous.tools[selection].id : nil
        configure(table)
        table.reloadData()
        if let selectedID, let row = tools.firstIndex(where: { $0.id == selectedID }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
    }

    private func configure(_ table: ToolTableView) {
        table.rowHeight = rowHeight
        table.tableColumns[0].isHidden = tools.count < 2
        table.tableColumns[0].width = 28 * scale
        table.tableColumns[2].width = 144 * scale
        table.tableColumns[3].width = 66 * scale + SettingsSheet.scrollIndicatorSpace

        alignHeader(table.tableColumns[1], leadingEdge: cellInset + iconSize + iconSpacing, in: table)
        alignHeader(table.tableColumns[2], leadingEdge: cellInset, in: table)
        table.headerView?.needsDisplay = true
    }

    private func alignHeader(_ column: NSTableColumn, leadingEdge: CGFloat, in table: NSTableView) {
        let cell = column.headerCell
        let bounds = NSRect(x: 0, y: 0, width: column.width, height: table.headerView?.bounds.height ?? 25)
        let textOrigin = cell.titleRect(forBounds: bounds).minX + Self.headerTextInset
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = cell.alignment
        paragraph.lineBreakMode = cell.lineBreakMode
        paragraph.firstLineHeadIndent = max(0, leadingEdge - textOrigin)
        let title = NSMutableAttributedString(attributedString: cell.attributedStringValue)
        title.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: title.length))
        cell.attributedStringValue = title
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: ExternalToolsTable

        init(_ parent: ExternalToolsTable) { self.parent = parent }

        func numberOfRows(in tableView: NSTableView) -> Int { parent.tools.count }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            FileSelectionRowView.make(in: tableView, owner: self, selectionColor: parent.selectionColor)
        }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let column, parent.tools.indices.contains(row) else { return nil }
            let tool = parent.tools[row]
            let host = NSHostingView(rootView: cellContent(column.identifier.rawValue, tool: tool))
            host.translatesAutoresizingMaskIntoConstraints = false
            let cell = NSTableCellView()
            cell.addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
                host.topAnchor.constraint(equalTo: cell.topAnchor),
                host.bottomAnchor.constraint(equalTo: cell.bottomAnchor),
            ])
            return cell
        }

        @ViewBuilder private func cellContent(_ column: String, tool: ExternalTool) -> some View {
            switch column {
            case "grip":
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.secondary)
                    .help(L10n.text("Drag to reorder"))
                    .accessibilityLabel(L10n.text("Drag to reorder"))
            case "name":
                let application = tool.kind == .application ? tool.application : nil
                let actionTitle = application.map { L10n.format("Open In %@", $0.deletingPathExtension().lastPathComponent) }
                    ?? tool.transferTitle ?? tool.kind.title
                HStack(spacing: parent.iconSpacing) {
                    Group {
                        if let application, FileManager.default.fileExists(atPath: application.path) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: application.path)).resizable().scaledToFit()
                        } else {
                            Image(systemName: tool.kind.symbol).foregroundStyle(Color.filetor)
                        }
                    }
                    .frame(width: parent.iconSize, height: parent.iconSize)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2 * parent.scale) {
                        Text(tool.name).help(tool.name)
                        Text(actionTitle)
                            .font(.system(size: 11 * parent.scale))
                            .foregroundStyle(.secondary)
                            .help(actionTitle)
                    }
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, parent.cellInset)
                .font(.system(size: 13 * parent.scale))
            case "fileTypes":
                let filters = tool.allowedExtensions.sorted() + tool.allowedMIMETypes.sorted()
                let label = filters.isEmpty ? "*" : filters.joined(separator: ", ")
                Text(label)
                    .font(.system(size: 13 * parent.scale))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, parent.cellInset)
                    .help(label)
            default:
                HStack(spacing: 4 * parent.scale) {
                    actionButton("pencil", title: L10n.text("Edit…")) { [weak self] in self?.parent.edit(tool) }
                    actionButton("trash", title: L10n.text("Remove")) { [weak self] in self?.parent.remove(tool) }
                }
                .padding(.leading, 3 * parent.scale)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }

        private func actionButton(_ symbol: String, title: String, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: 13 * parent.scale))
                    .frame(width: 28 * parent.scale, height: 26 * parent.scale)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .accessibilityLabel(title)
            .help(title)
        }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard parent.tools.count > 1, parent.tools.indices.contains(row) else { return nil }
            let item = NSPasteboardItem()
            item.setString(parent.tools[row].id.uuidString, forType: ExternalToolsTable.dragType)
            return item
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
                       forRowIndexes rowIndexes: IndexSet) {
            guard let row = rowIndexes.first else { return }
            let frame = tableView.rect(ofRow: row).intersection(tableView.visibleRect)
            guard !frame.isEmpty, let bitmap = tableView.bitmapImageRepForCachingDisplay(in: frame) else { return }
            tableView.cacheDisplay(in: frame, to: bitmap)
            let image = NSImage(size: frame.size)
            image.addRepresentation(bitmap)
            session.draggingFormation = .none
            session.enumerateDraggingItems(options: [], for: tableView, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
                item.setDraggingFrame(frame, contents: image)
            }
        }

        func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                       proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
            guard (info.draggingSource as? NSTableView) === tableView, (0...parent.tools.count).contains(row) else { return [] }
            let y = tableView.convert(info.draggingLocation, from: nil).y
            let insertion = operation == .on && row < parent.tools.count && y > tableView.rect(ofRow: row).midY ? row + 1 : row
            tableView.setDropRow(insertion, dropOperation: .above)
            return .move
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                       dropOperation operation: NSTableView.DropOperation) -> Bool {
            guard operation == .above, (info.draggingSource as? NSTableView) === tableView,
                  let value = info.draggingPasteboard.string(forType: ExternalToolsTable.dragType),
                  let id = UUID(uuidString: value) else { return false }
            return parent.move(id, row)
        }
    }

    private final class ToolTableView: NSTableView {
        override func drawGrid(inClipRect clipRect: NSRect) {
            guard numberOfRows > 0 else { return }
            let rowsRect = rect(ofRow: 0).union(rect(ofRow: numberOfRows - 1))
            let visibleRows = clipRect.intersection(rowsRect)
            if !visibleRows.isEmpty { super.drawGrid(inClipRect: visibleRows) }
        }

        override func canDragRows(with rowIndexes: IndexSet, at point: NSPoint) -> Bool {
            guard rowIndexes.count == 1, let grip = tableColumns.first, !grip.isHidden,
                  column(at: point) == column(withIdentifier: grip.identifier) else { return false }
            return super.canDragRows(with: rowIndexes, at: point)
        }
    }
}

struct ExternalToolEditor: View {
    @State var tool: ExternalTool
    let scale: CGFloat
    let finish: (ExternalTool?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            SettingsPageScrollView { fields }

            HStack(spacing: 10 * scale) {
                Spacer(minLength: 0)
                Button(L10n.text("Cancel"), action: cancel)
                    .buttonStyle(PathsButtonStyle(scale: scale))
                    .keyboardShortcut(.cancelAction)
                    .fixedSize()
                Button(L10n.text("Save")) {
                    tool.name = tool.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if tool.kind.isTransfer { tool.useForEdit = false }
                    finish(tool)
                }
                .buttonStyle(PathsButtonStyle(scale: scale, prominent: true))
                .fixedSize()
                .disabled(!tool.isConfigured)
            }
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 12 * scale) {
            field(L10n.text("Name")) {
                TextField(L10n.text("Tool name"), text: $tool.name)
                    .textFieldStyle(PathsTextFieldStyle(scale: scale))
            }
            field(L10n.text("Action")) {
                Picker(L10n.text("Action"), selection: kind) {
                    ForEach(ExternalTool.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .neutralMenuStyle()
                .labelsHidden()
            }
            VStack(alignment: .leading, spacing: 6 * scale) {
                Toggle(L10n.text("Show in Context Menu"), isOn: $tool.showsInContextMenu)
                if !tool.kind.isTransfer {
                    Toggle(L10n.text("Use for Edit"), isOn: $tool.useForEdit)
                }
            }
            .padding(.leading, 100 * scale)
            field(L10n.text("Extensions")) {
                TextField(L10n.text("Extensions"), text: $tool.extensions, prompt: Text(verbatim: "md, txt"))
                    .textFieldStyle(PathsTextFieldStyle(scale: scale))
            }
            field(L10n.text("MIME Types"), alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 5 * scale) {
                    TextField(L10n.text("MIME Types"), text: mimeTypes, prompt: Text(verbatim: "image/*, application/pdf"))
                        .textFieldStyle(PathsTextFieldStyle(scale: scale))
                    VStack(alignment: .leading, spacing: 3 * scale) {
                        Text(L10n.text("Use commas or spaces. Either field can match. Leave both blank for any type."))
                        if !tool.kind.isTransfer {
                            Text(L10n.text("Edit prefers matching filters. List order breaks ties."))
                        }
                    }
                    .font(.system(size: 11 * scale))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            switch tool.kind {
            case .application:
                field(L10n.text("Application")) {
                    if let url = tool.application { Text(url.deletingPathExtension().lastPathComponent).lineLimit(1) }
                    Button(L10n.text("Choose…"), action: chooseApplication)
                        .buttonStyle(PathsButtonStyle(scale: scale))
                }
            case .script:
                scriptEditor
            case .copyToFolder, .moveToFolder:
                field(L10n.text("Folder")) {
                    if let url = tool.destinationFolder {
                        Text((url.path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(url.path)
                    }
                    Button(L10n.text("Choose…"), action: chooseDestination)
                        .buttonStyle(PathsButtonStyle(scale: scale))
                }
            }
        }
    }

    private var kind: Binding<ExternalTool.Kind> {
        Binding(get: { tool.kind }, set: { kind in
            let suggestedTitle = tool.transferTitle
            tool.kind = kind
            if tool.name.isEmpty || tool.name == suggestedTitle { tool.name = tool.transferTitle ?? "" }
        })
    }

    private var mimeTypes: Binding<String> {
        Binding(get: { tool.mimeTypes ?? "" }, set: { tool.mimeTypes = $0.isEmpty ? nil : $0 })
    }

    private func cancel() { finish(nil) }

    private func field(_ title: String, alignment: VerticalAlignment = .center,
                       @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: alignment, spacing: 8 * scale) {
            Text(title).foregroundStyle(.secondary)
                .frame(width: 92 * scale, alignment: .leading)
            content()
        }
    }

    private var scriptEditor: some View {
        VStack(alignment: .leading, spacing: 8 * scale) {
            Text(L10n.text("Script")).fontWeight(.semibold)
            ExternalScriptField(text: $tool.script, scale: scale, title: L10n.text("Script"), cancel: cancel)

            HStack {
                Text(L10n.text("Arguments")).fontWeight(.semibold)
                Spacer()
                Menu(L10n.text("Add Argument")) {
                    ForEach(ExternalToolParameter.allCases) { parameter in
                        Button(parameter.title) { tool.arguments.append(.init(parameter: parameter)) }
                            .help(parameter.detail)
                    }
                    Divider()
                    Button(L10n.text("Literal Text")) { tool.arguments.append(.init()) }
                }
                .fixedSize()
            }
            if !tool.arguments.isEmpty {
                argumentTable
            }
            Text(L10n.text("The script runs in the active folder. Use $1 for the first argument or \"$@\" for all arguments."))
                .font(.system(size: 11 * scale)).foregroundStyle(.secondary)
            Toggle(L10n.text("Run once per selected file"), isOn: $tool.runPerFile)
            Toggle(L10n.text("Always show script output"), isOn: $tool.showOutput)
        }
    }

    private var argumentTable: some View {
        let positions = argumentPositions

        return VStack(alignment: .leading, spacing: 6 * scale) {
            Grid(alignment: .leading, horizontalSpacing: 10 * scale, verticalSpacing: 6 * scale) {
                GridRow {
                    Text(L10n.text("Position"))
                    Text(L10n.text("Argument"))
                    Text(L10n.text("Description"))
                    Color.clear.frame(width: 14 * scale, height: 1)
                }
                .font(.system(size: 11 * scale, weight: .semibold))
                .foregroundStyle(.secondary)

                ForEach($tool.arguments) { $argument in
                    Divider().gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        Text(verbatim: positions[argument.id] ?? "$n")
                            .font(.system(size: 12 * scale, design: .monospaced))
                            .fixedSize()
                        Group {
                            if let parameter = argument.parameter {
                                Text(parameter.title)
                            } else {
                                TextField(L10n.text("Literal Text"), text: $argument.text)
                                    .textFieldStyle(PathsTextFieldStyle(scale: scale))
                            }
                        }
                        .frame(width: 136 * scale, alignment: .leading)
                        Text(argument.parameter?.detail ?? "")
                            .font(.system(size: 11 * scale))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            let id = argument.id
                            tool.arguments.removeAll { $0.id == id }
                        } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(L10n.text("Remove"))
                    }
                }
            }
            .padding(8 * scale)
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.primary.opacity(0.15))
                    .allowsHitTesting(false)
            }

            if positions.values.contains(where: { $0.hasSuffix("…") }) {
                Text(L10n.text("An ellipsis marks a list of files. $n depends on how many files are passed before it."))
                    .font(.system(size: 11 * scale)).foregroundStyle(.secondary)
            }
        }
    }

    private var argumentPositions: [UUID: String] {
        var positions: [UUID: String] = [:]
        var positionIsFixed = true
        for (index, argument) in tool.arguments.enumerated() {
            let position = index + 1
            let reference = position < 10 ? "$\(position)" : "${\(position)}"
            let passesFileList = argument.parameter == .targetSelection || (argument.parameter == .selection && !tool.runPerFile)
            positions[argument.id] = (positionIsFixed ? reference : "$n") + (passesFileList ? "…" : "")
            if passesFileList { positionIsFixed = false }
        }
        return positions
    }

    private func chooseApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if panel.runModal() == .OK, let url = panel.url {
            tool.application = url
            if tool.name.isEmpty { tool.name = url.deletingPathExtension().lastPathComponent }
        }
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = tool.destinationFolder
        panel.prompt = L10n.text("Choose")
        if panel.runModal() == .OK, let url = panel.url {
            let suggestedTitle = tool.transferTitle
            tool.destinationFolder = url
            if tool.name.isEmpty || tool.name == suggestedTitle, let title = tool.transferTitle { tool.name = title }
        }
    }
}

struct ExternalScriptField: View {
    @Binding var text: String
    let scale: CGFloat
    let title: String
    var scrolls = false
    let cancel: () -> Void

    var body: some View {
        Group {
            if scrolls {
                GeometryReader { geometry in
                    ScrollView(.vertical) { editor(minimumHeight: geometry.size.height) }
                        .settingsPageScrollMargins()
                }
            } else {
                editor(minimumHeight: 74 * scale)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.primary.opacity(0.15))
                .allowsHitTesting(false)
        }
    }

    private func editor(minimumHeight: CGFloat) -> some View {
        ScriptTextView(source: text, scale: scale, title: title, minimumHeight: minimumHeight,
                       change: { text = $0 }, cancel: cancel)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

private struct ScriptTextView: NSViewRepresentable {
    let source: String
    let scale: CGFloat
    let title: String
    let minimumHeight: CGFloat
    let change: (String) -> Void
    let cancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(change: change) }

    func makeNSView(context: Context) -> TextView {
        let view = TextView(usingTextLayoutManager: false)
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        view.smartInsertDeleteEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = false
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.heightTracksTextView = false
        view.textContainer?.lineFragmentPadding = 0
        view.setAccessibilityLabel(title)
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: TextView, context: Context) {
        context.coordinator.change = change
        view.cancel = cancel
        let font = NSFont.monospacedSystemFont(ofSize: 12 * scale, weight: .regular)
        let inset = NSSize(width: 8 * scale, height: 6 * scale)
        if view.font != font { view.font = font }
        if view.textContainerInset != inset { view.textContainerInset = inset }
        if !view.string.utf16.elementsEqual(source.utf16) { view.string = source }
        context.coordinator.updateHighlight(in: view, source: source, colorScheme: context.environment.colorScheme)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: TextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0,
              let container = view.textContainer, let layout = view.layoutManager else { return nil }
        let inset = view.textContainerInset
        container.size = CGSize(width: max(1, width - 2 * inset.width), height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        // The extra line fragment holds the caret after a trailing newline.
        let textHeight = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentUsedRect.maxY)
        return CGSize(width: width, height: max(minimumHeight, ceil(textHeight + 2 * inset.height)))
    }

    static func dismantleNSView(_ view: TextView, coordinator: Coordinator) {
        view.delegate = nil
        coordinator.highlightTask?.cancel()
    }

    final class TextView: NSTextView {
        var cancel: () -> Void = {}

        override func insertNewline(_ sender: Any?) {
            let selection = selectedRange()
            let source = string as NSString
            guard let prefix = editableLinePrefix(in: source, before: selection.location) else {
                super.insertNewline(sender)
                return
            }

            let indent = leadingIndent(in: source.substring(with: prefix))
            if indent.isEmpty {
                super.insertNewline(sender)
            } else {
                insertText("\n\(indent)", replacementRange: selection)
            }
        }

        override func deleteBackward(_ sender: Any?) {
            let selection = selectedRange()
            let source = string as NSString
            guard selection.length == 0, let prefix = editableLinePrefix(in: source, before: selection.location),
                  prefix.length > 0 else {
                super.deleteBackward(sender)
                return
            }
            let indent = source.substring(with: prefix)
            guard leadingIndent(in: indent).endIndex == indent.endIndex else {
                super.deleteBackward(sender)
                return
            }

            var previousIndentLength = 0
            let precedingLines = NSRange(location: 0, length: prefix.location)
            source.enumerateSubstrings(in: precedingLines, options: [.byLines, .reverse]) { line, _, _, stop in
                guard let line else { return }
                let previousIndent = self.leadingIndent(in: line)
                guard previousIndent.endIndex != line.endIndex, previousIndent.utf16.count < prefix.length,
                      indent.hasPrefix(previousIndent) else { return }
                previousIndentLength = previousIndent.utf16.count
                stop.pointee = true
            }
            let removedIndent = NSRange(location: prefix.location + previousIndentLength,
                                        length: prefix.length - previousIndentLength)
            insertText("", replacementRange: removedIndent)
        }

        private func editableLinePrefix(in source: NSString, before location: Int) -> NSRange? {
            guard !hasMarkedText(), selectedRanges.count == 1, location <= source.length else { return nil }
            let lineStart = source.lineRange(for: NSRange(location: location, length: 0)).location
            return NSRange(location: lineStart, length: location - lineStart)
        }

        private func leadingIndent(in line: String) -> Substring {
            line.prefix { $0 == " " || $0 == "\t" }
        }

        override func cancelOperation(_ sender: Any?) { cancel() }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        private static let highlighter = Highlight()
        private var requestedSource: String?
        private var requestedScheme: ColorScheme?
        var highlightTask: Task<Void, Never>?
        var change: (String) -> Void

        init(change: @escaping (String) -> Void) { self.change = change }

        func textDidChange(_ notification: Notification) {
            if let view = notification.object as? NSTextView { change(view.string) }
        }

        func updateHighlight(in view: NSTextView, source: String, colorScheme: ColorScheme) {
            if requestedScheme == colorScheme, let requestedSource,
               requestedSource.utf16.elementsEqual(source.utf16) { return }
            requestedSource = source
            requestedScheme = colorScheme
            highlightTask?.cancel()
            guard !source.isEmpty else { return }

            let colors: HighlightColors = colorScheme == .dark ? .dark(.xcode) : .light(.xcode)
            highlightTask = Task { [weak view] in
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                let result = try? await Self.highlighter.request(source, mode: .languageIgnoreIllegal(.bash), colors: colors)
                guard !Task.isCancelled, let view, view.string.utf16.elementsEqual(source.utf16),
                      let layout = view.layoutManager else { return }
                let range = NSRange(location: 0, length: source.utf16.count)
                // Keep syntax colors out of the text storage and undo history.
                layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
                guard let result, let styled = try? NSAttributedString(result.attributedText, including: \.appKit),
                      styled.string.utf16.elementsEqual(source.utf16) else { return }
                styled.enumerateAttribute(.foregroundColor, in: range) { color, tokenRange, _ in
                    if let color { layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: tokenRange) }
                }
            }
        }
    }
}
