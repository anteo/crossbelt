import AppKit
import SwiftUI

struct FileListView: View {
    @Bindable var pane: PaneModel
    let app: AppModel

    @AppStorage("textSize") private var textSize = 1
    @AppStorage("striped") private var striped = true
    @AppStorage("statusBar") private var statusBar = true
    @AppStorage("listIconSize") private var listIconSize = 17.0
    @AppStorage("gridIconSize") private var gridIconSize = 48.0
    @AppStorage(ThemedFolderIcon.preferenceKey) private var themedFolders = ThemedFolderIcon.enabledByDefault
    @AppStorage("folderColor") private var folderColor = "multi"
    @State private var freeSpace: (url: URL, text: String)?
    var isActive = false
    var isBesideSidebar = false

    private var scale: CGFloat { UIScale.value(textSize) }
    private var nameLeadingInset: CGFloat { isBesideSidebar ? 4 : 0 }
    private var viewPreferences: FileViewPreferences { .shared }

    var body: some View {
        if let location = pane.location as? NetworkPane {
            NetworkListView(pane: pane, location: location, app: app, scale: scale, iconSize: $gridIconSize, striped: striped,
                            isActive: isActive, nameLeadingInset: nameLeadingInset)
        } else {
            filePane
        }
    }

    private var filePane: some View {
        let freeSpaceURL = statusBar && pane.tagFilter == nil && !pane.searchActive && pane.fileDirectory?.isFileURL == true
            ? pane.fileDirectory : nil
        let metadataSortRequest = pane.metadataSortRequest
        return PaneLayout(scale: scale, isActive: isActive, dual: app.dual) {
            FolderPaneHeader(
                pane: pane, app: app, status: statusBar || pane.searchActive ? statusText : nil,
                scale: scale, gridIconSize: $gridIconSize
            )
        } content: {
            SearchSummaryBar(pane: pane, scale: scale)
            table.focusEffectDisabled()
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
        .task(id: metadataSortRequest) {
            if let metadataSortRequest { await pane.readMetadataSort(metadataSortRequest) }
        }
    }

    private var table: some View {
        tableContent.overlay {
            if pane.fileContent == .folder, pane.isOpening {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.text("Opening folder…"))
                        .font(.system(size: 13 * scale))
                        .foregroundStyle(Color.primary.opacity(0.55))
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let find = pane.quickFileFind {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(L10n.text("Quick search"))
                    Text(find.text).lineLimit(1).truncationMode(.head)
                    Text(L10n.format("(%@ found)", "\(find.matches.count)"))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .accessibilityElement(children: .combine)
                .font(.system(size: 12 * scale))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .padding(8)
                .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var tableContent: some View {
        if pane.viewMode == 1 {
            IconGridView(
                pane: pane, app: app, scale: scale, gridIconSize: CGFloat(gridIconSize),
                showExtensions: viewPreferences.showExtensions, iconPreviews: viewPreferences.iconPreviews
            )
        } else if pane.viewMode == 2 {
            ColumnsView(pane: pane, app: app, scale: scale)
        } else if pane.viewMode == PaneModel.galleryViewMode {
            GalleryView(
                pane: pane, app: app, scale: scale, gridIconSize: CGFloat(gridIconSize),
                showExtensions: viewPreferences.showExtensions, iconPreviews: viewPreferences.iconPreviews
            )
        } else {
            listTable
        }
    }

    private var listTable: some View {
        FileTableView(
            pane: pane, app: app,
            navigationGeneration: pane.navigationGeneration,
            fileMetadataRevision: pane.fileMetadataRevision,
            metadataSources: pane.metadataSources.sources,
            scriptHelpers: pane.externalTools.scriptHelpers,
            items: pane.visibleFiles(),
            selection: pane.selection,
            renameRequest: app.renameRequest(in: pane),
            folderToReveal: pane.folderToReveal,
            selectionColor: AccentStore.shared.customColor,
            sort: pane.currentSort,
            nameLeadingInset: nameLeadingInset,
            scale: scale,
            striped: striped,
            compact: false,
            iconSize: CGFloat(min(listIconSize, 40)),
            showExtensions: viewPreferences.showExtensions,
            truncateNamesInMiddle: viewPreferences.truncateNamesInMiddle,
            dateDisplay: viewPreferences.dateDisplay,
            previews: viewPreferences.iconPreviews,
            themed: themedFolders,
            tint: FolderTint(folderColor),
            loading: pane.loading,
            showFolder: pane.fileContent != .folder
        )
        .overlay {
            let error = pane.isFlatView ? pane.searchError ?? pane.errorMessage : pane.errorMessage
            if pane.fileContent == .folder || (pane.isFlatView && pane.searchResults.isEmpty), let msg = error {
                ContentUnavailableView(L10n.text("Cannot open folder"), systemImage: "lock", description: Text(msg))
            }
        }
    }

    /// Reads the free space off the main thread, so a slow or sleeping disk cannot freeze the window.
    nonisolated private static func readFreeSpace(_ url: URL) -> String {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let b = v?.volumeAvailableCapacityForImportantUsage else { return "" }
        return ByteCountFormatter.string(fromByteCount: b, countStyle: .file) + L10n.text(" available")
    }

    private var statusText: String {
        if pane.viewMode == 2, pane.fileContent == .folder, pane.columns.isLoading(in: pane) {
            return L10n.text("Loading…")
        }
        let items = pane.visibleFiles(ordered: false)
        let selected = pane.selectedFiles(in: items)
        if let tag = pane.tagFilter {
            let count = L10n.count("%lld items", items.count)
            let results = pane.savedSearchID != nil ? L10n.format("%@ in %@", "\(count)", "\(tag)") : L10n.format("%@ tagged %@", "\(count)", "\(tag)")
            return (pane.tagSearching ? L10n.text("Searching, ") : "") + results + (selectionStatus(selected).map { ", " + $0 } ?? "")
        }
        if pane.searchActive {
            let n = items.lazy.filter { $0.folderReadError == nil }.count
            let results = L10n.count(pane.isFlatView ? "%lld files" : "%lld results", n)
            let folders = pane.foldersScanned
            let progress: String
            if pane.currentSearch.folder.isEmpty {
                progress = pane.searching ? L10n.text("Searching this Mac…") : L10n.format("%@ on this Mac", "\(results)")
            } else if !pane.currentSearch.includesSubfolders {
                progress = pane.searching ? L10n.text("Searching this folder…") : results
            } else {
                progress = pane.searching ? L10n.format("%@, searching (%@)", results, L10n.count("%lld folders", folders))
                    : L10n.format("%@ in %@ (searched)", results, L10n.count("%lld folders", folders))
            }
            let limit = pane.isFlatView && n >= SavedSearch.folderResultLimit
                ? L10n.format(". Showing the first %@ entries", SavedSearch.folderResultLimit.formatted()) : ""
            return progress + (selectionStatus(selected).map { ", " + $0 } ?? "") + limit
        }

        let total = items.count
        let count = L10n.count("%lld items", total)
        let status = selectionStatus(selected, total: total) ?? count
        if let freeSpace, freeSpace.url == pane.fileDirectory, !freeSpace.text.isEmpty {
            return status + ", " + freeSpace.text
        }
        return status
    }

    private func selectionStatus(_ selected: [FileItem], total: Int? = nil) -> String? {
        guard !selected.isEmpty else { return nil }
        let count = selected.count.formatted()
        var text = if let total {
            L10n.format("%@ of %@ selected", count, total.formatted())
        } else {
            L10n.format("%@ selected", count)
        }

        var remaining = Set(selected.map(\.url))
        var bytes: Int64 = 0
        for item in selected where !item.isDirectory || item.sizeCalculated {
            guard remaining.remove(item.url) != nil else { continue }
            bytes += item.size
        }
        let sizedCount = selected.count - remaining.count
        if sizedCount > 0 {
            let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            text += remaining.isEmpty ? " (\(size))" : L10n.format(" (%@ for %@ of %@)", "\(size)", "\(sizedCount.formatted())", "\(selected.count.formatted())")
        }
        if selected.contains(where: \.sizePending) { text += L10n.text(", calculating sizes…") }
        return text
    }
}

extension NSEvent {
    var isUnmodifiedTab: Bool {
        keyCode == 48 && modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    }
}

/// Handles file-pane focus and clearing before the search field editor receives the keystroke.
struct FilePaneFocusHandler: NSViewRepresentable {
    let app: AppModel
    let isFocused: () -> Bool
    let onTab: () -> Void
    let onEscape: () -> Void
    let onDown: () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.handleKey = { event in
            guard isFocused() else { return false }
            if event.keyCode == 53, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                onEscape()
                return true
            }
            if PaneNavigationKey(event) == .down,
               event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
               (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true {
                onDown()
                return true
            }
            let command = CommandCatalog["focusActivePane"]
            let context = CommandContext(app: app)
            if event.isUnmodifiedTab {
                guard command.canRun(in: context) else { return false }
                onTab()
            } else if !command.activeShortcuts.contains(where: { $0.matches(event) }) {
                return false
            }
            return command.perform(in: context)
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

// MARK: - Active search conditions

struct SearchSummaryBar: View {
    let pane: PaneModel
    let scale: CGFloat

    private var rowHeight: CGFloat { 22 * scale }

    var body: some View {
        let query = pane.displayedSearch
        let scope = pane.supportsRemoteSearch
            ? (query?.includesSubfolders == true ? L10n.text("+ subfolders") : nil)
            : query?.scopeDescription(relativeTo: pane.browsingDirectory)
        if query != nil || pane.aiAsking || pane.aiMessage != nil {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    if pane.aiAsking {
                        ProgressView().controlSize(.small)
                        Text(L10n.text("Asking AI…")).foregroundStyle(.secondary)
                    } else if let query {
                        SuggestionFlow(spacing: 6) {
                            Text(L10n.text("Search Results")).fontWeight(.semibold).fixedSize()
                            ForEach(Array(query.chips.enumerated()), id: \.offset) { _, text in
                                SearchChip(text: text, height: rowHeight)
                            }
                            if let scope {
                                Text(scope).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let message = pane.aiMessage {
                        Text(message).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button { pane.clearSearch() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .frame(width: rowHeight, height: rowHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(L10n.text("Clear Search"))
                    .help(L10n.text("Clear Search"))
                }
                .font(.system(size: 12.5 * scale))
                .frame(minHeight: rowHeight)
                .padding(.horizontal, 10)
                .padding(.vertical, 6 * scale)
                if (pane.searchActive || pane.savedSearchID != nil), let error = pane.searchError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12 * scale))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 6 * scale)
                }
                Divider()
            }
        }
    }
}
