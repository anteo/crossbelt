import AppKit
import SwiftUI

/// Column view: each selected folder opens its contents in a new column to the right.
struct ColumnsView: View, FilePaneCommandTarget {
    let pane: PaneModel
    let app: AppModel
    let scale: CGFloat
    let onStatusChange: (ColumnStatus) -> Void

    /// Folders opened to the right of the first column (the first column is the pane's current folder).
    @State private var chain: [URL] = []
    @State private var picked: [Int: URL] = [:]
    @State private var children: [FolderRequest: [FileItem]] = [:]
    @State private var activeColumn = 0
    @State private var focusRequest = 0
    @State private var selectionCursor = FileSelectionCursor()

    private var roots: [URL] { [pane.currentURL] + chain }

    var visibleFiles: [FileItem] { items(in: activeColumn) }
    var commandDirectory: URL { roots.indices.contains(activeColumn) ? roots[activeColumn] : pane.currentURL }

    func setFileSelection(_ urls: Set<URL>) {
        pane.selection = urls
        if let position = selectionCursor.position, !urls.contains(position) { selectionCursor.reset() }
    }

    var body: some View {
        let folders = roots
        let listings = folders.indices.map { items(in: $0) }
        let current = min(activeColumn, folders.count - 1)
        let request = FolderRequest(url: folders[current], showHidden: pane.showHidden)
        let loading = current == 0 ? pane.isOpening : children[request] == nil
        let selection = pane.selection
        let status = ColumnStatus(
            paneID: pane.id, root: folders[0], total: loading ? nil : listings[current].count,
            selectedItems: selection.isEmpty ? [] : listings[current].filter { selection.contains($0.url) }
        )
        PaneColumns(count: folders.count, scale: scale, revealIndex: activeColumn,
                    fileDrop: FilePaneDrop(app: app, directory: commandDirectory), pane: pane,
                    onEmptyClick: { clearSelection() }) { index in
            let request = FolderRequest(url: folders[index], showHidden: pane.showHidden)
            fileColumn(listings[index], in: request.url, index: index)
                .task(id: request) {
                    if index > 0 { await watch(request) }
                }
        }
        .background {
            PaneKeyboardResponder(app: app, pane: pane, request: focusRequest, fileCommandTarget: self, handle: handleKey)
        }
        .onChange(of: pane.currentURL) { _, _ in
            chain = []
            picked = [:]
            children = [:]
            activeColumn = 0
            selectionCursor.reset()
        }
        .onChange(of: pane.showHidden) { _, _ in
            children = [:]
        }
        .onChange(of: commandDirectory, initial: true) { _, directory in
            pane.columnDirectory = directory
        }
        .onChange(of: status, initial: true) { _, status in onStatusChange(status) }
    }

    private func fileColumn(_ items: [FileItem], in directory: URL, index: Int) -> some View {
        let isCurrent = index == activeColumn
        let position = isCurrent ? selectionCursor.position : picked[index]
        let scrollTarget = position ?? (index == 0 ? pane.folderToReveal : nil)
        return PaneColumnList(scrollTarget: scrollTarget, onEmptyClick: { clearSelection(in: index) },
                              fileDrop: FilePaneDrop(app: app, directory: directory), pane: pane) {
            ForEach(items) { item in
                let activelySelected = isCurrent && pane.selection.contains(item.url)
                let onPath = (!isCurrent || pane.selection.isEmpty) && picked[index] == item.url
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
                        fileDrop: FilePaneDrop(app: app, directory: item.isDirectory ? item.url : directory),
                        makeMenu: {
                            if activeColumn == index && pane.selection.contains(item.url) { focus() }
                            else { select(item, in: index, ordered: items) }
                            let chosen = items.filter { pane.selection.contains($0.url) }
                            return FileContextMenu.make(app: app, pane: pane, items: chosen)
                        }
                    )
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(activelySelected ? .isSelected : [])
                .accessibilityAction { select(item, in: index, ordered: items) }
                .accessibilityAction(named: Text("Open")) { pane.open([item.url]) }
            }
        }
    }

    private func clearSelection(in column: Int? = nil) {
        focus()
        if let column {
            activeColumn = column
            pane.columnDirectory = commandDirectory
        }
        pane.selection.removeAll()
        selectionCursor.reset()
        picked = picked.filter { index, url in chain.indices.contains(index) && chain[index] == url }
    }

    private func select(_ item: FileItem, in column: Int, modifiers: NSEvent.ModifierFlags = [], ordered items: [FileItem]) {
        focus()
        let selectsRange = modifiers.contains(.shift)
        guard selectsRange || modifiers.contains(.command) else {
            choose(item, in: column)
            return
        }

        let selection = column == activeColumn ? pane.selection : picked[column].map { Set([$0]) } ?? []
        if column != activeColumn { selectionCursor.reset(to: picked[column]) }
        if selectsRange {
            guard let range = selectionCursor.extend(to: item.url, in: selection, ordered: items) else { return }
            applyRange(range, in: column)
        } else {
            pane.selection = selectionCursor.toggle(item.url, in: selection, ordered: items)
            updateBranch(from: column)
            picked[column] = selectionCursor.position
        }
        activeColumn = column
    }

    private func applyRange(_ range: Set<URL>, in column: Int) {
        if range.count > 1 || selectionCursor.position != picked[column] { updateBranch(from: column) }
        picked[column] = selectionCursor.position
        pane.selection = range
    }

    private func focus() {
        app.activate(pane)
        focusRequest += 1
    }

    private func items(in column: Int) -> [FileItem] {
        let folders = roots
        guard folders.indices.contains(column) else { return [] }
        let sorted: [FileItem]
        if column == 0 {
            if pane.tagFilter != nil || pane.searchActive { return pane.sortedItems }
            let entries = pane.items
            if let first = entries.first, first.url.deletingLastPathComponent().standardizedFileURL.path != pane.currentURL.standardizedFileURL.path {
                // A background navigation can briefly keep the old folder's entries alive.
                return []
            }
            sorted = Self.columnOrder(entries)
        } else {
            sorted = children[FolderRequest(url: folders[column], showHidden: pane.showHidden)] ?? []
        }
        let filter = pane.filter
        guard column == activeColumn, !filter.isEmpty, pane.tagFilter == nil, !pane.searchActive else { return sorted }
        return sorted.filter { $0.name.localizedCaseInsensitiveContains(filter) }
    }

    private func choose(_ item: FileItem, in column: Int) {
        updateBranch(from: column, opening: item.isDirectory ? item.url : nil)
        picked[column] = item.url
        activeColumn = column
        pane.selection = [item.url]
        selectionCursor.reset(to: item.url)
    }

    private func updateBranch(from column: Int, opening folder: URL? = nil) {
        chain = Array(chain.prefix(column)) + (folder.map { [$0] } ?? [])
        picked = picked.filter { $0.key <= column }
        children = children.filter { chain.contains($0.key.url) }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard let key = PaneNavigationKey(event) else { return false }
        let column = min(activeColumn, roots.count - 1)
        let extending = event.modifierFlags.contains(.shift)
        if extending && key != .down && key != .up { return false }
        switch key {
        case .left:
            guard column > 0 else { return false }
            activeColumn = column - 1
            let parent = picked[activeColumn]
            pane.selection = parent.map { Set([$0]) } ?? []
            selectionCursor.reset(to: parent)
        case .right:
            guard pane.selection.count <= 1, let selected = picked[column] else { return false }
            if !roots.indices.contains(column + 1) {
                guard let folder = items(in: column).first(where: { $0.url == selected && $0.isDirectory }) else { return false }
                choose(folder, in: column)
            }
            activeColumn = column + 1
            if let picked = picked[activeColumn] {
                pane.selection = [picked]
                selectionCursor.reset(to: picked)
            } else if let first = items(in: activeColumn).first {
                choose(first, in: activeColumn)
            } else {
                pane.selection = []
                selectionCursor.reset()
            }
        case .down, .up:
            let entries = items(in: column)
            let step = key == .down ? 1 : -1
            guard let selected = selectionCursor.move(in: entries, by: step, extending: extending, selection: pane.selection),
                  let position = selectionCursor.position else { return true }
            if extending {
                applyRange(selected, in: column)
            } else if (selected != pane.selection || position != picked[column]),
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
            if children[request] == nil || NSApplication.shared.isActive {
                let listing = await Task.detached(priority: .utility) {
                    let options: FileManager.DirectoryEnumerationOptions = request.showHidden ? [] : [.skipsHiddenFiles]
                    let urls = (try? FileManager.default.contentsOfDirectory(
                        at: request.url, includingPropertiesForKeys: FileItem.keys, options: options
                    )) ?? []
                    return Self.columnOrder(urls.map { FileItem(url: $0) })
                }.value
                guard !Task.isCancelled, chain.contains(request.url), pane.showHidden == request.showHidden else { return }
                if children[request] != listing {
                    children[request] = listing
                    if roots.indices.contains(activeColumn), roots[activeColumn] == request.url {
                        let surviving = pane.selection.intersection(listing.map(\.url))
                        if surviving != pane.selection { pane.selection = surviving }
                    }
                }
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    nonisolated private static func columnOrder(_ entries: [FileItem]) -> [FileItem] {
        entries.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    nonisolated private struct FolderRequest: Hashable, Sendable {
        let url: URL
        let showHidden: Bool
    }
}

struct ColumnStatus: Equatable {
    let paneID: UUID
    let root: URL
    let total: Int?
    let selectedItems: [FileItem]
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
                .onChange(of: revealIndex) { _, index in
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
