import SwiftUI

/// Column view: each selected folder opens its contents in a new column to the right.
struct ColumnsView: View {
    let pane: PaneModel
    let app: AppModel
    let scale: CGFloat
    private var roots: [URL] { [pane.currentURL] + pane.columnChain }

    /// The row to highlight in a column: the folder that opens the next column, or the selected file in the last one.
    private func picked(_ i: Int) -> URL? {
        if i < pane.columnChain.count { return pane.columnChain[i] }
        guard let sel = pane.selection.first, sel.deletingLastPathComponent().standardizedFileURL == roots[i].standardizedFileURL else { return nil }
        return sel
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(roots.enumerated()), id: \.offset) { i, url in
                        ColumnList(pane: pane, app: app, url: url, isFirst: i == 0, scale: scale, showHidden: pane.showHidden, selected: picked(i)) { item in
                            choose(item, in: i)
                        } open: { item in
                            pane.open([item.url])
                        }
                        .frame(width: 240 * scale)
                        .id(i)
                        Divider()
                    }
                }
            }
            .onChange(of: roots.count) { _, n in
                withAnimation { proxy.scrollTo(n - 1, anchor: .trailing) }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func choose(_ item: FileItem, in column: Int) {
        pane.columnChain = Array(pane.columnChain.prefix(column))
        if item.isDirectory { pane.columnChain.append(item.url) }
        pane.selection = [item.url]
    }
}

private struct ColumnList: View {
    let pane: PaneModel
    let app: AppModel
    let url: URL
    /// The empty space of the first column has a menu; the commands there act on the folder of the pane.
    let isFirst: Bool
    let scale: CGFloat
    let showHidden: Bool
    let selected: URL?
    let onSelect: (FileItem) -> Void
    let open: (FileItem) -> Void
    @AppStorage("themedFolders") private var themedFolders = false
    @AppStorage("folderColor") private var folderColor = "multi"

    private var items: [FileItem] {
        let opts: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
        let urls = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: FileItem.keys, options: opts)) ?? []
        let all = urls.map { FileItem(url: $0) }
        let sorted = all.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return sorted.filter { $0.isDirectory } + sorted.filter { !$0.isDirectory }
    }

    var body: some View {
        GeometryReader { area in
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    let on = selected == item.url
                    HStack(spacing: 6 * scale) {
                        Image(nsImage: ThemedFolderIcon.icon(forFile: item.url, side: 17 * scale))
                            .resizable()
                            .frame(width: 17 * scale, height: 17 * scale)
                            .id("\(themedFolders)\(folderColor)")
                        if app.renameTarget == item.url && pane === app.active {
                            InlineNameField(pane: pane, app: app, fontSize: 13 * scale, alignment: .leading)
                        } else {
                            Text(item.name).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if item.isDirectory {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10 * scale, weight: .semibold))
                                .foregroundStyle(on ? Color.white : Color.primary.opacity(0.4))
                        }
                    }
                    .font(.system(size: 13 * scale))
                    .foregroundStyle(on ? Color.white : Color.primary)
                    .padding(.horizontal, 8)
                    .frame(height: 24 * scale)
                    .background(on ? Color.filetor : Color.clear)
                    .contentShape(Rectangle())
                    .overlay(FileMenuCatcher(pane: pane, app: app, url: item.url, items: { items }, prepare: {
                        InlineNameField.finish(pane, app)
                        if selected != item.url { onSelect(item) }
                    }))
                    .draggable(item.url)
                    .onTapGesture(count: 2) { open(item) }
                    .onTapGesture {
                        InlineNameField.finish(pane, app)
                        onSelect(item)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: area.size.height, alignment: .top)
            .background {
                if isFirst {
                    FileMenuCatcher(pane: pane, app: app, url: nil, items: { items },
                                    prepare: { InlineNameField.finish(pane, app) })
                }
            }
        }
        }
    }
}
