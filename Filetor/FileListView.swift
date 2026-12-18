import AppKit
import SwiftUI

struct FileListView: View {
    @Bindable var pane: PaneModel
    let app: AppModel

    @AppStorage("textSize") private var textSize = 1
    @AppStorage("foldersFirst") private var foldersFirst = true
    @AppStorage("striped") private var striped = true
    @AppStorage("statusBar") private var statusBar = true
    @AppStorage("listIconSize") private var listIconSize = 17.0
    @AppStorage("showExtensions") private var showExtensions = true
    @AppStorage("iconPreviews") private var iconPreviews = false
    @AppStorage("themedFolders") private var themedFolders = false
    @AppStorage("folderColor") private var folderColor = "multi"
    @State private var freeSpace: (url: URL, text: String)?
    var isActive = false
    var isBesideSidebar = false

    /// Icon size in the icon view follows the Row size slider (14...40 maps to 32...128).
    private var gridIconSide: CGFloat { 32 + CGFloat(min(listIconSize, 40) - 14) / 26 * 96 }

    private var scale: CGFloat { UIScale.value(textSize) }
    private var nameLeadingInset: CGFloat { isBesideSidebar ? 4 : 0 }

    var body: some View {
        if let location = pane.location as? NetworkPane {
            NetworkListView(pane: pane, location: location, app: app, scale: scale, iconSize: gridIconSide, striped: striped,
                            isActive: isActive, nameLeadingInset: nameLeadingInset)
        } else {
            filePane
        }
    }

    private var filePane: some View {
        let _ = foldersFirst   // re-sort the lists as soon as the setting changes
        @Bindable var model = app
        let modalRename = pane.viewMode == 0 ? nil : app.renameRequest(in: pane)
        let freeSpaceURL = statusBar && pane.tagFilter == nil && !pane.searchActive && pane.fileDirectory?.isFileURL == true
            ? pane.fileDirectory : nil
        return PaneLayout(scale: scale, isActive: isActive, dual: app.dual) {
            FolderPaneHeader(
                pane: pane, app: app, status: statusBar || pane.searchActive ? statusText : nil,
                scale: scale
            )
        } content: {
            if app.showFilterBar && pane === app.active && !app.searchFieldVisible {
                FilterBar(pane: pane, app: app, scale: scale)
                Divider()
            }
            AIQueryBar(pane: pane, scale: scale)
            table.focusEffectDisabled()
        }
        .alert("Rename", isPresented: Binding(
            get: { modalRename != nil && app.renameRequest(in: pane) == modalRename },
            set: { _ in }
        ), presenting: modalRename) { request in
            TextField("Name", text: $model.renameText)
            Button("Cancel", role: .cancel) { app.cancelRename(request) }
            Button("Rename") { app.commitRename(request, name: app.renameText) }
        }
        .background {
            ForEach(pane.directoryWatches, id: \.self) { watch in
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .task { await pane.watchDirectory(watch) }
            }
        }
        .task(id: freeSpaceURL) {
            guard let url = freeSpaceURL else { return }
            while !Task.isCancelled {
                let text = await Task.detached(priority: .utility) { Self.readFreeSpace(url) }.value
                guard !Task.isCancelled else { return }
                if freeSpace?.url != url || freeSpace?.text != text { freeSpace = (url, text) }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    private var table: some View {
        tableContent.overlay {
            if pane.fileContent == .folder, pane.isOpening {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Opening folder…")
                        .font(.system(size: 13 * scale))
                        .foregroundStyle(Color.primary.opacity(0.55))
                }
            }
        }
    }

    @ViewBuilder
    private var tableContent: some View {
        if pane.viewMode == 1 {
            IconGridView(
                pane: pane, app: app, scale: scale, gridIconSize: gridIconSide,
                showExtensions: showExtensions, iconPreviews: iconPreviews
            )
        } else if pane.viewMode == 2 {
            ColumnsView(pane: pane, app: app, scale: scale)
        } else {
            listTable
        }
    }

    private var listTable: some View {
        FileTableView(
            pane: pane, app: app,
            navigationGeneration: pane.navigationGeneration,
            items: pane.visibleFiles(),
            selection: pane.selection,
            renameRequest: app.renameRequest(in: pane),
            folderToReveal: pane.folderToReveal,
            selectionColor: AccentStore.shared.customColor,
            sortOrder: pane.sortOrder,
            nameLeadingInset: nameLeadingInset,
            scale: scale,
            striped: striped,
            compact: false,
            iconSize: CGFloat(min(listIconSize, 40)),
            showExtensions: showExtensions,
            previews: iconPreviews,
            themed: themedFolders,
            tint: FolderTint(folderColor),
            loading: pane.loading,
            showFolder: pane.fileContent != .folder
        )
        .overlay {
            if pane.fileContent == .folder, let msg = pane.errorMessage {
                ContentUnavailableView("Cannot open folder", systemImage: "lock", description: Text(msg))
            }
        }
    }

    /// Reads the free space off the main thread, so a slow or sleeping disk cannot freeze the window.
    nonisolated private static func readFreeSpace(_ url: URL) -> String {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let b = v?.volumeAvailableCapacityForImportantUsage else { return "" }
        return ByteCountFormatter.string(fromByteCount: b, countStyle: .file) + " available"
    }

    private var statusText: String {
        if pane.viewMode == 2, pane.fileContent == .folder, pane.columns.isLoading(in: pane) {
            return "Loading…"
        }
        let items = pane.visibleFiles(ordered: false)
        let selected = pane.selectedFiles(in: items)
        if let tag = pane.tagFilter {
            let count = items.count == 1 ? "1 item" : "\(items.count.formatted()) items"
            let results = pane.savedSearchID != nil ? "\(count) in \(tag)" : "\(count) tagged \(tag)"
            return (pane.tagSearching ? "Searching, " : "") + results + (selectionStatus(selected).map { ", " + $0 } ?? "")
        }
        if pane.searchActive {
            let n = items.count
            let results = n == 1 ? "1 result" : "\(n.formatted()) results"
            let folders = pane.foldersScanned.formatted()
            let progress = pane.searching ? "\(results), searching (\(folders) folders)" : "\(results) in \(folders) folders"
            return progress + (selectionStatus(selected).map { ", " + $0 } ?? "")
        }

        let total = items.count
        let count = total == 1 ? "1 item" : "\(total.formatted()) items"
        let status = selectionStatus(selected, total: total) ?? count
        if let freeSpace, freeSpace.url == pane.fileDirectory, !freeSpace.text.isEmpty {
            return status + ", " + freeSpace.text
        }
        return status
    }

    private func selectionStatus(_ selected: [FileItem], total: Int? = nil) -> String? {
        guard !selected.isEmpty else { return nil }
        var text = selected.count.formatted()
        if let total { text += " of \(total.formatted())" }
        text += " selected"

        var remaining = Set(selected.map(\.url))
        var bytes: Int64 = 0
        for item in selected where !item.isDirectory || item.sizeCalculated {
            guard remaining.remove(item.url) != nil else { continue }
            bytes += item.size
        }
        let sizedCount = selected.count - remaining.count
        if sizedCount > 0 {
            let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            text += remaining.isEmpty ? " (\(size))" : " (\(size) for \(sizedCount.formatted()) of \(selected.count.formatted()))"
        }
        if selected.contains(where: \.sizePending) { text += ", calculating sizes…" }
        return text
    }
}

// MARK: - Filter bar (fallback when the toolbar has no Search field)

struct FilterBar: View {
    @Bindable var pane: PaneModel
    let app: AppModel
    let scale: CGFloat
    @AppStorage("aiProvider") private var aiProvider = 0
    @FocusState private var focused: Bool

    private func close() {
        pane.filter = ""
        app.showFilterBar = false
    }

    var body: some View {
        let aiEnabled = aiProvider != 0 && pane.supportsRecursiveSearch
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(aiEnabled ? "Filter or ask AI" : "Filter selected pane", text: $pane.filter)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { if aiEnabled, !pane.filter.isEmpty { pane.askAI(pane.filter) } }
                    .onKeyPress(.escape) { close(); return .handled }
                    .background {
                        FilePaneFocusHandler(app: app) { focused }
                    }
                if !pane.filter.isEmpty {
                    Button { pane.filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 12.5 * scale))
            .padding(.horizontal, 8)
            .padding(.vertical, 4 * scale)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            if aiEnabled, !pane.filter.isEmpty {
                Button { pane.askAI(pane.filter) } label: { Image(systemName: "sparkles") }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.filetor)
                    .help("Ask AI (↩)")
            }
            if pane.supportsRecursiveSearch {
                Picker("", selection: $pane.searchSubfolders) {
                    Text("This folder").tag(false)
                    Text("Subfolders").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            Button("Done") { close() }
                .buttonStyle(.plain)
                .foregroundStyle(Color.filetor)
                .font(.system(size: 12.5 * scale))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .onAppear { focused = true }
        .onChange(of: app.filterFocusRequest) { _, _ in focused = true }
    }
}

extension NSEvent {
    var isUnmodifiedTab: Bool {
        keyCode == 48 && modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    }
}

/// Handles Focus File Pane before AppKit's field editor receives the keystroke.
struct FilePaneFocusHandler: NSViewRepresentable {
    let app: AppModel
    let isFocused: () -> Bool

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.handleKey = { event in
            guard isFocused() else { return false }
            let command = CommandCatalog["focusActivePane"]
            guard event.isUnmodifiedTab || command.activeShortcuts.contains(where: { $0.matches(event) }) else { return false }
            return command.perform(in: CommandContext(app: app))
        }
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class MonitorView: NSView {
        var handleKey: ((NSEvent) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window, self.handleKey?(event) == true else { return event }
                return nil
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

// MARK: - Search described in words

/// Shows what the AI understood from a sentence: the filters as chips, or a short message when it failed.
struct AIQueryBar: View {
    @Bindable var pane: PaneModel
    let scale: CGFloat

    var body: some View {
        if pane.aiAsking || pane.aiQuery != nil || pane.aiMessage != nil {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles").foregroundStyle(Color.filetor)
                    if pane.aiAsking {
                        ProgressView().controlSize(.small)
                        Text("Reading your request…").foregroundStyle(.secondary)
                    } else if let query = pane.aiQuery {
                        ForEach(query.chips, id: \.self) { chip in
                            AIChip(text: chip, scale: scale)
                        }
                        Text("in this folder and its subfolders").foregroundStyle(.secondary).lineLimit(1)
                    } else if let message = pane.aiMessage {
                        Text(message).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if !pane.aiAsking {
                        Button("Clear") { pane.clearAI() }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.filetor)
                    }
                }
                .font(.system(size: 12 * scale))
                .padding(.horizontal, 10)
                .padding(.vertical, 6 * scale)
                Divider()
            }
        }
    }
}
