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
    @State private var columnStatus: ColumnStatus?
    @FocusState private var fileAreaFocused: Bool
    var isActive = false
    var isBesideSidebar = false
    var onNewTab: () -> Void = {}

    /// Icon size in the icon view follows the Row size slider (14...40 maps to 32...128).
    private var gridIconSide: CGFloat { 32 + CGFloat(min(listIconSize, 40) - 14) / 26 * 96 }

    private var scale: CGFloat { UIScale.value(textSize) }

    var body: some View {
        let _ = foldersFirst   // re-sort the lists as soon as the setting changes
        @Bindable var model = app
        let freeSpaceURL = statusBar && !pane.showsNetwork && pane.tagFilter == nil && !pane.searchActive
            ? pane.currentURL : nil
        VStack(alignment: .leading, spacing: 0) {
            PaneHeader(
                pane: pane, app: app, status: statusBar || pane.searchActive ? statusText : nil,
                onNewTab: onNewTab
            )
            Group {
                if isActive {
                    Rectangle()
                        .fill(Color.filetor)
                } else {
                    Divider()
                }
            }
            .frame(height: app.dual ? 2 : nil)
            if app.showFilterBar && pane === app.active && !app.searchFieldVisible {
                FilterBar(pane: pane, app: app, scale: scale)
                Divider()
            }
            AIQueryBar(pane: pane, scale: scale)
            table.focusEffectDisabled()
        }
        .alert("Rename", isPresented: Binding(
            get: { app.active === pane && pane.viewMode != 0 && !pane.showsNetwork && app.renameTarget != nil },
            set: { _ in }
        )) {
            TextField("Name", text: $model.renameText)
            Button("Cancel", role: .cancel) { app.renameTarget = nil }
            Button("Rename") { app.commitRename() }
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
            if pane.showsNetwork {
                NetworkListView(app: app, scale: scale)
                    .background(Color(nsColor: .textBackgroundColor))
            }
            if pane.isOpening {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Opening folder…")
                        .font(.system(size: 13 * scale))
                        .foregroundStyle(Color.primary.opacity(0.55))
                }
            }
        }
        .focusable(usesSwiftUIFileFocus)
        .focused($fileAreaFocused)
        .simultaneousGesture(TapGesture().onEnded {
            if usesSwiftUIFileFocus { fileAreaFocused = true }
        })
        .onChange(of: pane.fileAreaFocusRequest) { _, _ in
            if usesSwiftUIFileFocus, app.active === pane { fileAreaFocused = true }
        }
        .onKeyPress(.tab, phases: .down) { press in
            guard usesSwiftUIFileFocus, fileAreaFocused,
                  press.modifiers.intersection([.command, .option, .control, .shift]) == .shift,
                  app.focusDropStack(from: pane) else { return .ignored }
            fileAreaFocused = false
            return .handled
        }
        .background {
            PlainTabHandler {
                fileAreaFocused && app.focusOtherPane(from: pane)
            }
        }
    }

    private var usesSwiftUIFileFocus: Bool { pane.showsNetwork }

    @ViewBuilder
    private var tableContent: some View {
        if pane.viewMode == 1 {
            IconGridView(
                pane: pane, app: app, scale: scale, gridIconSize: gridIconSide,
                showExtensions: showExtensions, iconPreviews: iconPreviews
            )
        } else if pane.viewMode == 2 {
            ColumnsView(pane: pane, app: app, scale: scale) { columnStatus = $0 }
        } else {
            listTable
        }
    }

    private var listTable: some View {
        FileTableView(
            pane: pane, app: app,
            items: pane.sortedItems,
            selection: pane.selection,
            folderToReveal: pane.folderToReveal,
            selectionColor: AccentStore.shared.customColor,
            sortOrder: pane.sortOrder,
            nameLeadingInset: isBesideSidebar ? 4 : 0,
            scale: scale,
            striped: striped,
            compact: false,
            iconSize: CGFloat(min(listIconSize, 40)),
            showExtensions: showExtensions,
            previews: iconPreviews,
            themed: themedFolders,
            tint: FolderTint(folderColor),
            loading: pane.loading,
            focusRequest: pane.fileAreaFocusRequest,
            showFolder: pane.searchActive || pane.tagFilter != nil
        )
        .overlay {
            if let msg = pane.errorMessage {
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
        if pane.showsNetwork {
            let n = app.network.servers.count
            return n == 1 ? "1 server" : "\(n) servers"
        }
        if let tag = pane.tagFilter {
            let items = pane.sortedItems
            let count = items.count == 1 ? "1 item" : "\(items.count.formatted()) items"
            let results = pane.savedSearchID != nil ? "\(count) in \(tag)" : "\(count) tagged \(tag)"
            let selected = selectionStatus(in: items).map { ", " + $0 } ?? ""
            return (pane.tagSearching ? "Searching, " : "") + results + selected
        }
        if pane.searchActive {
            let n = pane.searchResults.count
            let results = n == 1 ? "1 result" : "\(n.formatted()) results"
            let folders = pane.foldersScanned.formatted()
            let progress = pane.searching ? "\(results), searching (\(folders) folders)" : "\(results) in \(folders) folders"
            return progress + (selectionStatus(in: pane.searchResults).map { ", " + $0 } ?? "")
        }

        let items: [FileItem]
        let total: Int
        if pane.viewMode == 2 {
            guard let columnStatus, columnStatus.paneID == pane.id, columnStatus.root == pane.currentURL,
                  let columnTotal = columnStatus.total else { return "Loading…" }
            items = columnStatus.selectedItems
            total = columnTotal
        } else {
            items = pane.sortedItems
            total = items.count
        }
        let count = total == 1 ? "1 item" : "\(total.formatted()) items"
        let selection = pane.viewMode == 2 ? Set(items.map(\.url)) : pane.selection
        let status = selectionStatus(in: items, total: total, selection: selection) ?? count
        if let freeSpace, freeSpace.url == pane.currentURL, !freeSpace.text.isEmpty {
            return status + ", " + freeSpace.text
        }
        return status
    }

    private func selectionStatus(in items: [FileItem], total: Int? = nil, selection: Set<URL>? = nil) -> String? {
        let selection = selection ?? pane.selection
        guard !selection.isEmpty else { return nil }
        var text = selection.count.formatted()
        if let total { text += " of \(total.formatted())" }
        text += " selected"

        var remaining = selection
        var bytes: Int64 = 0
        for item in items where !item.isDirectory || item.sizeCalculated {
            guard remaining.remove(item.url) != nil else { continue }
            bytes += item.size
        }
        // Columns and search results can carry a separate copy of a folder listed in the pane.
        if !remaining.isEmpty {
            for item in pane.items where item.sizeCalculated {
                guard remaining.remove(item.url) != nil else { continue }
                bytes += item.size
            }
        }

        let sizedCount = selection.count - remaining.count
        if sizedCount > 0 {
            let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            text += remaining.isEmpty ? " (\(size))" : " (\(size) for \(sizedCount.formatted()) of \(selection.count.formatted()))"
        }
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
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(aiProvider != 0 ? "Filter or ask AI" : "Filter selected pane", text: $pane.filter)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { if aiProvider != 0, !pane.filter.isEmpty { pane.askAI(pane.filter) } }
                    .onKeyPress(.escape) { close(); return .handled }
                    .background {
                        PlainTabHandler { focused && app.focusActiveFileArea() }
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
            if aiProvider != 0, !pane.filter.isEmpty {
                Button { pane.askAI(pane.filter) } label: { Image(systemName: "sparkles") }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.filetor)
                    .help("Ask AI (↩)")
            }
            Picker("", selection: $pane.searchSubfolders) {
                Text("This folder").tag(false)
                Text("Subfolders").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Button("Done") { close() }
                .buttonStyle(.plain)
                .foregroundStyle(Color.filetor)
                .font(.system(size: 12.5 * scale))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .onAppear { focused = true }
        .onChange(of: app.filterBarFocus) { _, _ in focused = true }
    }
}

extension NSEvent {
    var isPlainTab: Bool {
        keyCode == 48 && modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    }

    var isShiftTab: Bool {
        keyCode == 48 && modifierFlags.intersection([.command, .option, .control, .shift]) == .shift
    }
}

/// Handles Tab before AppKit's field editor or focus traversal consumes it.
struct PlainTabHandler: NSViewRepresentable {
    let action: () -> Bool

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.action = action
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class MonitorView: NSView {
        var action: (() -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window, event.isPlainTab,
                      self.action?() == true else { return event }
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
