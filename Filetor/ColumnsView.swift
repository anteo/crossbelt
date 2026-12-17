import AppKit
import Observation
import SwiftUI

/// Column view: each selected folder opens its contents in a new column to the right.
struct ColumnsView: View, FilePaneCommandTarget {
    let pane: PaneModel
    let app: AppModel
    let scale: CGFloat

    private typealias FolderRequest = FileColumnState.FolderRequest
    private var columns: FileColumnState { pane.columns }
    private var roots: [URL] { columns.roots(at: pane.currentURL) }
    private var commandDirectory: URL { columns.directory(at: pane.currentURL) }

    func setFileSelection(_ urls: Set<URL>) {
        pane.selection = urls
        if let position = columns.selectionCursor.position, !urls.contains(position) { columns.selectionCursor.reset() }
    }

    var body: some View {
        let folders = roots
        let generation = pane.navigationGeneration
        let listings = folders.indices.map { columns.items(in: $0, of: pane) }
        let directory = commandDirectory
        let drop = FilePaneDrop(app: app, directory: directory) {
            pane.isCurrentFileView(generation, mode: 2) && pane.fileDirectory == directory
        }
        PaneColumns(count: folders.count, scale: scale, revealIndex: columns.activeColumn,
                    fileDrop: drop, pane: pane,
                    onEmptyClick: { clearSelection() }) { index in
            let request = FolderRequest(url: folders[index], showHidden: pane.showHidden)
            fileColumn(listings[index], request: request, index: index, generation: generation)
                .task(id: request) {
                    if index > 0 { await watch(request) }
                }
        }
        .background {
            PaneKeyboardResponder(app: app, pane: pane, fileCommandTarget: self) { event in
                pane.isCurrentFileView(generation, mode: 2) && handleKey(event)
            }
        }
    }

    private func fileColumn(_ items: [FileItem], request: FolderRequest, index: Int, generation: Int) -> some View {
        let directory = request.url
        let isCurrentView = {
            let currentRoots = roots
            return pane.isCurrentFileView(generation, mode: 2)
                && currentRoots.indices.contains(index) && currentRoots[index] == directory
        }
        let isCurrent = index == columns.activeColumn
        let position = isCurrent ? columns.selectionCursor.position : columns.picked[index]
        let scrollTarget = position ?? (index == 0 ? pane.folderToReveal : nil)
        return PaneColumnList(scrollTarget: scrollTarget, onEmptyClick: { clearSelection(in: index) },
                              fileDrop: FilePaneDrop(app: app, directory: directory, isCurrent: isCurrentView), pane: pane) {
            ForEach(items) { item in
                let activelySelected = isCurrent && pane.selection.contains(item.url)
                let onPath = (!isCurrent || pane.selection.isEmpty) && columns.picked[index] == item.url
                PaneColumnRow(name: item.name, scale: scale, selected: activelySelected || onPath,
                              showsDisclosure: item.isDirectory, selectionIsActive: activelySelected && app.active === pane) {
                    PaneFileIcon(item: item, side: 17 * scale)
                }
                .id(item.id)
                .overlay {
                    PaneItemInteraction(
                        select: { modifiers in
                            select(item, in: index, modifiers: modifiers, ordered: items)
                        },
                        open: { pane.open([item.url]) },
                        dragURLs: { pane.dragURLs(startingAt: item.url) },
                        fileDrop: FilePaneDrop(app: app, directory: item.isDirectory ? item.url : directory, isCurrent: isCurrentView),
                        isCurrent: isCurrentView,
                        makeMenu: {
                            if columns.activeColumn == index && pane.selection.contains(item.url) { focus() }
                            else { select(item, in: index, ordered: items) }
                            return FileContextMenu.make(app: app, pane: pane, items: pane.selectedFiles())
                        }
                    )
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(activelySelected ? .isSelected : [])
                .accessibilityAction { if isCurrentView() { select(item, in: index, ordered: items) } }
                .accessibilityAction(named: Text("Open")) { if isCurrentView() { pane.open([item.url]) } }
            }
        }
        .overlay {
            let error = index == 0 ? pane.errorMessage : columns.errors[request]
            if let error {
                ContentUnavailableView("Cannot open folder", systemImage: "lock", description: Text(error))
                    .allowsHitTesting(false)
            }
        }
    }

    private func clearSelection(in column: Int? = nil) {
        focus()
        if let column {
            columns.activeColumn = column
        }
        pane.selection.removeAll()
        columns.selectionCursor.reset()
        columns.picked = columns.picked.filter { index, url in columns.chain.indices.contains(index) && columns.chain[index] == url }
    }

    private func select(_ item: FileItem, in column: Int, modifiers: NSEvent.ModifierFlags = [], ordered items: [FileItem]) {
        focus()
        let selectsRange = modifiers.contains(.shift)
        guard selectsRange || modifiers.contains(.command) else {
            choose(item, in: column)
            return
        }

        let selection = column == columns.activeColumn
            ? Set(pane.selectedFiles(in: items).map(\.url))
            : columns.picked[column].map { Set([$0]) } ?? []
        if column != columns.activeColumn { columns.selectionCursor.reset(to: columns.picked[column]) }
        if selectsRange {
            guard let range = columns.selectionCursor.extend(to: item.url, in: selection, ordered: items) else { return }
            applyRange(range, in: column)
        } else {
            pane.selection = columns.selectionCursor.toggle(item.url, in: selection, ordered: items)
            columns.trimBranch(after: column)
            columns.picked[column] = columns.selectionCursor.position
        }
        columns.activeColumn = column
    }

    private func applyRange(_ range: Set<URL>, in column: Int) {
        if range.count > 1 || columns.selectionCursor.position != columns.picked[column] { columns.trimBranch(after: column) }
        columns.picked[column] = columns.selectionCursor.position
        pane.selection = range
    }

    private func focus() {
        app.focusContent(of: pane)
    }

    private func choose(_ item: FileItem, in column: Int) {
        columns.trimBranch(after: column, opening: item.isDirectory ? item.url : nil)
        columns.picked[column] = item.url
        columns.activeColumn = column
        pane.selection = [item.url]
        columns.selectionCursor.reset(to: item.url)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard let key = PaneNavigationKey(event) else { return false }
        let column = min(columns.activeColumn, roots.count - 1)
        let extending = event.modifierFlags.contains(.shift)
        if extending && key != .down && key != .up { return false }
        switch key {
        case .left:
            guard column > 0 else { return false }
            columns.activeColumn = column - 1
            let parent = columns.picked[columns.activeColumn]
            pane.selection = parent.map { Set([$0]) } ?? []
            columns.selectionCursor.reset(to: parent)
        case .right:
            guard pane.selectedFiles(ordered: false).count <= 1, let selected = columns.picked[column] else { return false }
            if !roots.indices.contains(column + 1) {
                guard let folder = columns.items(in: column, of: pane).first(where: { $0.url == selected && $0.isDirectory }) else { return false }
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
        case .down, .up:
            let entries = columns.items(in: column, of: pane)
            let step = key == .down ? 1 : -1
            guard let selected = columns.selectionCursor.move(in: entries, by: step, extending: extending, selection: pane.selection),
                  let position = columns.selectionCursor.position else { return true }
            if extending {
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

    private func watch(_ request: FolderRequest) async {
        while !Task.isCancelled {
            let firstRead = columns.children[request] == nil && columns.errors[request] == nil
            if firstRead || NSApplication.shared.isActive {
                let result = await Task.detached(priority: .utility) { () -> FolderListing? in
                    guard var listing = PaneModel.readFolder(request.url, hidden: request.showHidden) else { return nil }
                    if listing.error == nil { listing.items = FileColumnState.columnOrder(listing.items) }
                    return listing
                }.value
                guard !Task.isCancelled, pane.isFolderLocation, columns.chain.contains(request.url),
                      pane.showHidden == request.showHidden else { return }
                if let result {
                    if let error = result.error {
                        if columns.children[request] == nil, columns.errors[request] != error {
                            columns.errors[request] = error
                        }
                    } else {
                        if columns.errors[request] != nil { columns.errors[request] = nil }
                        let listing = result.items
                        if columns.children[request] != listing {
                            columns.children[request] = listing
                            columns.reconcileBranch(in: request.url, items: listing, pane: pane)
                            if roots.indices.contains(columns.activeColumn), roots[columns.activeColumn] == request.url {
                                let surviving = pane.selection.intersection(listing.map(\.url))
                                if surviving != pane.selection { pane.selection = surviving }
                            }
                        }
                    }
                }
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }
}

@Observable
final class FileColumnState {
    var chain: [URL] = []
    var picked: [Int: URL] = [:]
    var children: [FolderRequest: [FileItem]] = [:]
    var errors: [FolderRequest: String] = [:]
    var activeColumn = 0
    var selectionCursor = FileSelectionCursor()

    func reset() {
        chain = []
        picked = [:]
        children = [:]
        errors = [:]
        activeColumn = 0
        selectionCursor.reset()
    }

    func roots(at root: URL) -> [URL] { [root] + chain }

    func directory(at root: URL) -> URL {
        let folders = roots(at: root)
        return folders.indices.contains(activeColumn) ? folders[activeColumn] : root
    }

    func isLoading(in pane: PaneModel) -> Bool {
        guard activeColumn > 0 else { return pane.isAwaitingFolder }
        let request = FolderRequest(url: directory(at: pane.currentURL), showHidden: pane.showHidden)
        return children[request] == nil && errors[request] == nil
    }

    /// Only a successful read of the parent can confirm that a folder in the open path disappeared.
    func reconcileBranch(in directory: URL, items: [FileItem], pane: PaneModel) {
        guard let parent = roots(at: pane.currentURL).firstIndex(of: directory), chain.indices.contains(parent),
              !items.contains(where: { $0.isDirectory && $0.url == chain[parent] }) else { return }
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
        children = children.filter { chain.contains($0.key.url) }
        errors = errors.filter { chain.contains($0.key.url) }
    }

    func items(in column: Int, of pane: PaneModel, ordered: Bool = true) -> [FileItem] {
        let folders = roots(at: pane.currentURL)
        guard folders.indices.contains(column) else { return [] }
        let sorted: [FileItem]
        if column == 0 {
            if pane.tagFilter != nil || pane.searchActive { return pane.visibleRootFiles(ordered: ordered) }
            sorted = ordered ? Self.columnOrder(pane.items) : pane.items
        } else {
            sorted = children[FolderRequest(url: folders[column], showHidden: pane.showHidden)] ?? []
        }
        let filter = pane.filter
        guard column == activeColumn, !filter.isEmpty, pane.tagFilter == nil, !pane.searchActive else { return sorted }
        return sorted.filter { $0.name.localizedCaseInsensitiveContains(filter) }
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
    let count: Int
    let scale: CGFloat
    var revealIndex: Int? = nil
    var fileDrop: FilePaneDrop? = nil
    var pane: PaneModel? = nil
    let onEmptyClick: () -> Void
    @ViewBuilder let content: (Int) -> Content

    var body: some View {
        GeometryReader { viewport in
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
        }
    }
}

struct PaneColumnList<ID: Hashable, Content: View>: View {
    let scrollTarget: ID?
    let onEmptyClick: () -> Void
    var fileDrop: FilePaneDrop? = nil
    var pane: PaneModel? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0, content: content)
                        .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .top)
                        .background {
                            PaneContentBackground(fileDrop: fileDrop, pane: pane, onClick: onEmptyClick)
                        }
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
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        let highlighted = selected && selectionIsActive
        let muted = Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
        HStack(spacing: 6 * scale) {
            icon()
            Text(name).lineLimit(1)
            Spacer(minLength: 0)
            if showsDisclosure {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10 * scale, weight: .semibold))
                    .foregroundStyle(highlighted ? Color.white : Color.primary.opacity(0.4))
                    .accessibilityHidden(true)
            }
        }
        .font(.system(size: 13 * scale))
        .foregroundStyle(highlighted ? Color.white : Color.primary)
        .padding(.horizontal, 8)
        .frame(height: 24 * scale)
        .background(highlighted ? Color.filetor : selected ? muted : Color.clear)
        .contentShape(Rectangle())
    }
}
