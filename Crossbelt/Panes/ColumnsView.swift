import AppKit
import Observation
import SwiftUI

private let columnRowHeight: CGFloat = 24

/// Column view: each selected folder opens its contents in a new column to the right.
struct ColumnsView: View, FilePaneCommandTarget {
    let pane: PaneModel
    let app: AppModel
    let scale: CGFloat

    private typealias FolderRequest = FileColumnState.FolderRequest
    private var columns: FileColumnState { pane.columns }
    private var showsFolders: Bool { pane.fileContent == .folder }
    private var commandDirectory: URL { pane.fileDirectory ?? pane.currentURL }
    private var roots: [URL] { showsFolders ? columns.roots(at: pane.currentURL) : [commandDirectory] }
    private var activeColumn: Int { showsFolders ? columns.activeColumn : 0 }

    private func items(in column: Int) -> [FileItem] {
        showsFolders ? columns.items(in: column, of: pane) : pane.visibleFiles()
    }

    func setFileSelection(_ urls: Set<URL>) {
        pane.selection = urls
        if let position = columns.selectionCursor.position, !urls.contains(position) { columns.selectionCursor.reset() }
    }

    var body: some View {
        let folders = roots
        let generation = pane.navigationGeneration
        let listings = folders.indices.map { items(in: $0) }
        let directory = commandDirectory
        let drop = FilePaneDrop(app: app, pane: pane) {
            pane.isCurrentFileView(generation, mode: 2) && pane.fileDirectory == directory
        }
        PaneColumns(app: app, pane: pane, count: folders.count, scale: scale, revealIndex: activeColumn,
                    fileDrop: drop, fileCommandTarget: self, onEmptyClick: { clearSelection() }) { event, pageRows in
            pane.isCurrentFileView(generation, mode: 2) && handleKey(event, pageRows: pageRows)
        } content: { index in
            let request = FolderRequest(url: folders[index], showHidden: pane.showHidden)
            fileColumn(listings[index], request: request, index: index, generation: generation)
        }
    }

    private func fileColumn(_ items: [FileItem], request: FolderRequest, index: Int, generation: Int) -> some View {
        let directory = request.url
        let writeDirectory = showsFolders ? directory : nil
        let isCurrentView = {
            let currentRoots = roots
            return pane.isCurrentFileView(generation, mode: 2)
                && currentRoots.indices.contains(index) && currentRoots[index] == directory
        }
        let isCurrent = index == activeColumn
        let position = isCurrent ? columns.selectionCursor.position : columns.picked[index]
        let scrollTarget = position ?? (index == 0 ? pane.folderToReveal : nil)
        let marquee = PaneMarqueeSelection(isCurrent: isCurrentView, selected: {
            if index == activeColumn { return Set(pane.selectedFiles(in: items).map(\.url)) }
            return columns.picked[index].map { Set([$0]) } ?? []
        }, focus: focus) { urls in
            applyMarquee(urls, in: index)
        }
        return PaneColumnList(scrollTarget: scrollTarget, onEmptyClick: { clearSelection(in: index) },
                              fileDrop: FilePaneDrop(app: app, pane: pane, column: writeDirectory, isCurrent: isCurrentView),
                              pane: pane, marqueeSelection: marquee, trailingSpace: 8 * scale) {
            ForEach(items) { item in
                let activelySelected = isCurrent && pane.selection.contains(item.url)
                let onPath = showsFolders && (!isCurrent || pane.selection.isEmpty) && columns.picked[index] == item.url
                PaneColumnRow(name: item.name, scale: scale, selected: activelySelected || onPath,
                              showsDisclosure: showsFolders && item.isDirectory && pane.fileSystems.canOpen(item),
                              selectionIsActive: activelySelected && app.active === pane, fileURL: item.url,
                              folderReadError: item.folderReadError) {
                    PaneFileIcon(item: item, side: 17 * scale)
                }
                .id(item.id)
                .overlay {
                    PaneItemInteraction(
                        select: { modifiers in
                            select(item, in: index, modifiers: modifiers, ordered: items)
                        },
                        open: { CommandCatalog["open"].perform(in: CommandContext(app: app, sourcePane: pane, selection: [item])) },
                        dragURLs: { pane.dragURLs(startingAt: item) },
                        fileDrop: FilePaneDrop(app: app, pane: pane, item: item, column: writeDirectory, isCurrent: isCurrentView),
                        isCurrent: isCurrentView,
                        makeMenu: {
                            if activeColumn == index && pane.selection.contains(item.url) { focus() }
                            else { select(item, in: index, ordered: items) }
                            return FileContextMenu.make(app: app, pane: pane, items: pane.selectedFiles())
                        }
                    )
                }
                .help(item.folderReadError ?? "")
                .accessibilityElement(children: .combine)
                .accessibilityHint(item.folderReadError ?? "")
                .accessibilityAddTraits(activelySelected ? .isSelected : [])
                .accessibilityAction { if isCurrentView() { select(item, in: index, ordered: items) } }
                .accessibilityAction(named: Text(L10n.text("Open"))) { if isCurrentView() { CommandCatalog["open"].perform(in: CommandContext(app: app, sourcePane: pane, selection: [item])) } }
                .paneMarqueeItem(item.url)
            }
        }
        .overlay {
            let error = index == 0 ? pane.errorMessage : columns.listings[request]?.error
            if showsFolders, let error {
                ContentUnavailableView(L10n.text("Cannot open folder"), systemImage: "lock", description: Text(error))
                    .allowsHitTesting(false)
            }
        }
    }

    private func clearSelection(in column: Int? = nil) {
        focus()
        pane.selection.removeAll()
        columns.selectionCursor.reset()
        guard showsFolders else { return }
        if let column {
            columns.activeColumn = column
        }
        columns.picked = columns.picked.filter { index, url in columns.chain.indices.contains(index) && columns.chain[index] == url }
    }

    private func applyMarquee(_ urls: Set<URL>, in column: Int) {
        guard !urls.isEmpty else { clearSelection(in: column); return }
        pane.selection = urls
        columns.selectionCursor.reset()
        guard showsFolders else { return }
        let single = urls.count == 1 ? urls.first : nil
        if urls.count > 1 || single != columns.picked[column] { columns.trimBranch(after: column) }
        columns.picked[column] = single
        columns.activeColumn = column
    }

    private func select(_ item: FileItem, in column: Int, modifiers: NSEvent.ModifierFlags = [], ordered items: [FileItem]) {
        focus()
        let selectsRange = modifiers.contains(.shift)
        guard selectsRange || modifiers.contains(.command) else {
            choose(item, in: column)
            return
        }

        let selection = column == activeColumn
            ? Set(pane.selectedFiles(in: items).map(\.url))
            : columns.picked[column].map { Set([$0]) } ?? []
        if column != activeColumn { columns.selectionCursor.reset(to: columns.picked[column]) }
        if selectsRange {
            guard let range = columns.selectionCursor.extend(to: item.url, in: selection, ordered: items) else { return }
            applyRange(range, in: column)
        } else {
            pane.selection = columns.selectionCursor.toggle(item.url, in: selection, ordered: items)
            if showsFolders {
                columns.trimBranch(after: column)
                columns.picked[column] = columns.selectionCursor.position
            }
        }
        if showsFolders { columns.activeColumn = column }
    }

    private func applyRange(_ range: Set<URL>, in column: Int) {
        pane.selection = range
        guard showsFolders else { return }
        if range.count > 1 || columns.selectionCursor.position != columns.picked[column] { columns.trimBranch(after: column) }
        columns.picked[column] = columns.selectionCursor.position
    }

    private func focus() {
        app.focusContent(of: pane)
    }

    private func choose(_ item: FileItem, in column: Int) {
        pane.selection = [item.url]
        columns.selectionCursor.reset(to: item.url)
        guard showsFolders else { return }
        columns.trimBranch(after: column, opening: item.isDirectory && pane.fileSystems.canOpen(item) ? item.url : nil)
        columns.picked[column] = item.url
        columns.activeColumn = column
    }

    private func handleKey(_ event: NSEvent, pageRows: Int) -> Bool {
        guard let key = PaneNavigationKey(event) else { return false }
        let column = min(activeColumn, roots.count - 1)
        let extending = event.modifierFlags.contains(.shift)
        if extending && (key == .left || key == .right) { return false }
        switch key {
        case .left:
            guard column > 0 else { return false }
            columns.activeColumn = column - 1
            let parent = columns.picked[columns.activeColumn]
            pane.selection = parent.map { Set([$0]) } ?? []
            columns.selectionCursor.reset(to: parent)
        case .right:
            guard showsFolders, pane.selectedFiles(ordered: false).count <= 1, let selected = columns.picked[column] else { return false }
            if !roots.indices.contains(column + 1) {
                guard let folder = columns.items(in: column, of: pane).first(where: { $0.url == selected && $0.isDirectory && pane.fileSystems.canOpen($0) }) else { return false }
                choose(folder, in: column)
            }
            columns.activeColumn = column + 1
            if let picked = columns.picked[columns.activeColumn] {
                pane.selection = [picked]
                columns.selectionCursor.reset(to: picked)
            } else if let first = columns.items(in: columns.activeColumn, of: pane).first {
                choose(first, in: columns.activeColumn)
            } else {
                pane.selection = []
                columns.selectionCursor.reset()
            }
        case .down, .up, .home, .end, .pageUp, .pageDown:
            guard let movement = key.selectionMovement(columns: 1, pageRows: pageRows) else { return false }
            let entries = items(in: column)
            guard let selected = columns.selectionCursor.move(in: entries, using: movement, extending: extending, selection: pane.selection),
                  let position = columns.selectionCursor.position else { return true }
            if !showsFolders {
                pane.selection = selected
            } else if extending {
                applyRange(selected, in: column)
            } else if (selected != pane.selection || position != columns.picked[column]),
                      let item = entries.first(where: { $0.url == position }) {
                choose(item, in: column)
            }
        case .enter:
            return false
        }
        return true
    }

}

@Observable
final class FileColumnState {
    var chain: [URL] = []
    var picked: [Int: URL] = [:]
    var listings: [FolderRequest: FolderListing] = [:]
    var activeColumn = 0
    var selectionCursor = FileSelectionCursor()

    func reset() {
        chain = []
        picked = [:]
        listings = [:]
        activeColumn = 0
        selectionCursor.reset()
    }

    func restore(folders: [URL], activeColumn: Int) {
        reset()
        chain = folders
        picked = Dictionary(uniqueKeysWithValues: folders.enumerated().map { ($0.offset, $0.element) })
        self.activeColumn = min(max(0, activeColumn), folders.count)
    }

    func roots(at root: URL) -> [URL] { [root] + chain }

    func directory(at root: URL) -> URL {
        let folders = roots(at: root)
        return folders.indices.contains(activeColumn) ? folders[activeColumn] : root
    }

    func isLoading(in pane: PaneModel) -> Bool {
        guard activeColumn > 0 else { return pane.isAwaitingFolder }
        let request = FolderRequest(url: directory(at: pane.currentURL), showHidden: pane.showHidden)
        return listings[request] == nil
    }

    func applyListing(_ listing: FolderListing, for request: FolderRequest, in pane: PaneModel) {
        if let error = listing.error {
            let previous = listings[request]
            // A transient read error leaves the last successful snapshot available.
            if previous == nil || (previous?.error != nil && previous?.error != error) {
                listings[request] = listing
            }
            return
        }
        listings[request] = listing
        reconcileBranch(in: request.url, items: listing.items, pane: pane)
        if directory(at: pane.currentURL) == request.url {
            pane.retainSelection(in: request.url, items: listing.items, onlyThisDirectory: true)
        }
    }

    func applyTagChanges(_ map: [URL: [String]]) {
        for request in Array(listings.keys) {
            guard var listing = listings[request] else { continue }
            var changed = false
            for i in listing.items.indices {
                if let tags = map[listing.items[i].url], tags != listing.items[i].tags {
                    listing.items[i].tags = tags
                    changed = true
                }
            }
            if changed { listings[request] = listing }
        }
    }

    /// Only a successful read of the parent can confirm that a folder in the open path disappeared.
    func reconcileBranch(in directory: URL, items: [FileItem], pane: PaneModel) {
        guard let parent = roots(at: pane.currentURL).firstIndex(of: directory), chain.indices.contains(parent) else { return }
        let opened = chain[parent]
        let reference = FileReference(opened)
        if let item = items.first(where: { $0.isDirectory && reference.sameLocation(as: $0.url) }) {
            if item.url != opened {
                chain[parent] = item.url
                picked[parent] = item.url
                listings = listings.filter { $0.key.url != opened }
            }
            return
        }
        trimBranch(after: parent)
        picked[parent] = nil
        if activeColumn > parent {
            activeColumn = parent
            pane.selection.removeAll()
            selectionCursor.reset()
        }
    }

    func trimBranch(after column: Int, opening folder: URL? = nil) {
        chain = Array(chain.prefix(column)) + (folder.map { [$0] } ?? [])
        picked = picked.filter { $0.key <= column }
        listings = listings.filter { chain.contains($0.key.url) }
    }

    func items(in column: Int, of pane: PaneModel, ordered: Bool = true) -> [FileItem] {
        let folders = roots(at: pane.currentURL)
        guard folders.indices.contains(column) else { return [] }
        let sorted: [FileItem]
        if column == 0 {
            sorted = ordered ? Self.columnOrder(pane.items) : pane.items
        } else {
            sorted = listings[FolderRequest(url: folders[column], showHidden: pane.showHidden)]?.items ?? []
        }
        let term = pane.currentSearch.textTerm
        let visible = column == activeColumn && !term.isEmpty
            ? sorted.filter { SavedSearch.contains(term, in: $0.name) } : sorted
        return pane.applyingFolderSizes(to: visible)
    }

    nonisolated static func columnOrder(_ entries: [FileItem]) -> [FileItem] {
        entries.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    nonisolated struct FolderRequest: Hashable, Sendable {
        let url: URL
        let showHidden: Bool
    }
}

struct PaneColumns<Content: View>: View {
    let app: AppModel
    let pane: PaneModel
    let count: Int
    let scale: CGFloat
    var revealIndex: Int? = nil
    var fileDrop: FilePaneDrop? = nil
    var fileCommandTarget: (any FilePaneCommandTarget)? = nil
    let onEmptyClick: () -> Void
    let handleKey: (NSEvent, Int) -> Bool
    @ViewBuilder let content: (Int) -> Content

    var body: some View {
        GeometryReader { viewport in
            let pageRows = max(1, Int(viewport.size.height / (columnRowHeight * scale)))
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(0..<count, id: \.self) { index in
                            content(index)
                                .frame(width: 240 * scale)
                                .id(index)
                            Divider()
                        }
                    }
                    .frame(minWidth: viewport.size.width, minHeight: viewport.size.height, alignment: .topLeading)
                    .background {
                        PaneContentBackground(fileDrop: fileDrop, pane: pane, onClick: onEmptyClick)
                    }
                }
                .onChange(of: count) { _, count in
                    if count > 0 { withAnimation { proxy.scrollTo(count - 1, anchor: .trailing) } }
                }
                .onChange(of: revealIndex, initial: true) { _, index in
                    if let index, (0..<count).contains(index) { proxy.scrollTo(index) }
                }
            }
            .background {
                PaneKeyboardResponder(app: app, pane: pane, fileCommandTarget: fileCommandTarget) { event in
                    handleKey(event, pageRows)
                }
            }
        }
    }
}

struct PaneColumnList<ID: Hashable, Content: View>: View {
    let scrollTarget: ID?
    let onEmptyClick: () -> Void
    var fileDrop: FilePaneDrop? = nil
    var pane: PaneModel? = nil
    var marqueeSelection: PaneMarqueeSelection? = nil
    var trailingSpace: CGFloat = 0
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0, content: content)
                        .padding(.trailing, trailingSpace)
                        .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .top)
                        .modifier(PaneMarqueeBackground(fileDrop: fileDrop, pane: pane, onClick: onEmptyClick,
                                                        selection: marqueeSelection))
                }
                .onChange(of: scrollTarget, initial: true) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
    }
}

struct PaneColumnRow<Icon: View>: View {
    let name: String
    let scale: CGFloat
    let selected: Bool
    let showsDisclosure: Bool
    var selectionIsActive = true
    var fileURL: URL? = nil
    var folderReadError: String? = nil
    @ViewBuilder let icon: () -> Icon
    @Environment(\.paneMarqueePreview) private var marqueePreview

    var body: some View {
        let previewSelection = fileURL.flatMap { marqueePreview?.contains($0) }
        let selected = previewSelection ?? self.selected
        let highlighted = previewSelection ?? (self.selected && selectionIsActive)
        let muted = Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
        HStack(spacing: 6 * scale) {
            icon()
            Text(name).lineLimit(1)
            Spacer(minLength: 0)
            if folderReadError != nil {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
            } else if showsDisclosure {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10 * scale, weight: .semibold))
                    .foregroundStyle(highlighted ? Color.white : Color.primary.opacity(0.4))
                    .accessibilityHidden(true)
            }
        }
        .font(.system(size: 13 * scale))
        .foregroundStyle(highlighted ? Color.white : Color.primary)
        .padding(.horizontal, 8)
        .frame(height: columnRowHeight * scale)
        .background(highlighted ? Color.crossbelt : selected ? muted : Color.clear)
        .contentShape(Rectangle())
    }
}
