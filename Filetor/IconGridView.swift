import AppKit
import QuickLookThumbnailing
import SwiftUI

/// Icon view: grid of large icons with names under them.
struct IconGridView: View, FilePaneCommandTarget {
    let pane: PaneModel
    let app: AppModel
    let scale: CGFloat
    let gridIconSize: CGFloat
    let showExtensions: Bool
    let iconPreviews: Bool

    @State private var selectionCursor = FileSelectionCursor()
    @State private var focusRequest = 0

    var visibleFiles: [FileItem] { pane.sortedItems }
    var commandDirectory: URL { pane.currentURL }

    func setFileSelection(_ urls: Set<URL>) {
        pane.selection = urls
        if let position = selectionCursor.position, !urls.contains(position) { selectionCursor.reset() }
    }

    var body: some View {
        let entries = visibleFiles
        PaneIconGrid(app: app, pane: pane, iconSize: gridIconSize, scale: scale,
                     scrollTarget: selectionCursor.position ?? pane.folderToReveal,
                     focusRequest: focusRequest, fileCommandTarget: self) {
            focus()
            pane.selection = []
            selectionCursor.reset()
        } handleKey: { event, columns in
            handleKey(event, entries: entries, columns: columns)
        } content: {
            ForEach(entries) { item in
                tile(item, entries: entries).id(item.id)
            }
        }
        .onChange(of: pane.currentURL) { _, _ in selectionCursor.reset() }
    }

    private func tile(_ item: FileItem, entries: [FileItem]) -> some View {
        let selected = pane.selection.contains(item.url)
        return VStack(spacing: 4) {
            PaneFileIcon(item: item, side: gridIconSize * scale, preview: iconPreviews, large: true)
            Text(item.displayName(showExtension: showExtensions))
                .font(.system(size: 12 * scale))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .padding(.horizontal, 4)
                .background(selected ? Color.filetor : Color.clear, in: RoundedRectangle(cornerRadius: 4))
        }
        .padding(6)
        .frame(maxWidth: .infinity)
        .background(selected ? Color.primary.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .overlay {
            PaneItemInteraction(
                select: { modifiers in
                    select(item, modifiers: modifiers, in: entries)
                },
                open: { pane.open([item.url]) },
                dragURLs: { pane.dragURLs(startingAt: item.url) },
                fileDrop: FilePaneDrop(app: app, directory: item.isDirectory ? item.url : commandDirectory),
                makeMenu: {
                    if pane.selection.contains(item.url) { focus() }
                    else { select(item, in: entries) }
                    let chosen = entries.filter { pane.selection.contains($0.url) }
                    return FileContextMenu.make(app: app, pane: pane, items: chosen)
                }
            )
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction { select(item, in: entries) }
        .accessibilityAction(named: Text("Open")) { pane.open([item.url]) }
    }

    private func select(_ item: FileItem, modifiers: NSEvent.ModifierFlags = [], in entries: [FileItem]) {
        focus()
        if modifiers.contains(.shift) {
            if let range = selectionCursor.extend(to: item.url, in: pane.selection, ordered: entries) {
                pane.selection = range
            }
        } else if modifiers.contains(.command) {
            pane.selection = selectionCursor.toggle(item.url, in: pane.selection, ordered: entries)
        } else {
            pane.selection = [item.url]
            selectionCursor.reset(to: item.url)
        }
    }

    private func focus() {
        app.activate(pane)
        focusRequest += 1
    }

    private func handleKey(_ event: NSEvent, entries: [FileItem], columns: Int) -> Bool {
        guard let offset = PaneNavigationKey(event)?.gridOffset(columns: columns) else { return false }
        if let selected = selectionCursor.move(in: entries, by: offset,
                                               extending: event.modifierFlags.contains(.shift), selection: pane.selection) {
            pane.selection = selected
        }
        return true
    }
}

struct PaneIconGrid<ID: Hashable, Content: View>: View {
    let app: AppModel
    let pane: PaneModel
    let iconSize: CGFloat
    let scale: CGFloat
    let scrollTarget: ID?
    let focusRequest: Int
    var fileCommandTarget: (any FilePaneCommandTarget)? = nil
    let onEmptyClick: () -> Void
    let handleKey: (NSEvent, Int) -> Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        let minimumWidth = PaneIconGridLayout.minimumWidth(iconSize: iconSize, scale: scale)
        GeometryReader { viewport in
            let columns = PaneIconGridLayout.columnCount(width: viewport.size.width, iconSize: iconSize, scale: scale)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: minimumWidth), spacing: PaneIconGridLayout.spacing)],
                              spacing: 10, content: content)
                        .padding(PaneIconGridLayout.padding)
                        .frame(minHeight: viewport.size.height, alignment: .top)
                        .background {
                            PaneContentBackground(fileDrop: fileCommandTarget.map { FilePaneDrop(app: app, directory: $0.commandDirectory) },
                                                  pane: pane, onClick: onEmptyClick)
                        }
                }
                .onChange(of: scrollTarget, initial: true) { _, target in
                    if let target { proxy.scrollTo(target) }
                }
            }
            .background {
                PaneKeyboardResponder(app: app, pane: pane, request: focusRequest, fileCommandTarget: fileCommandTarget) { event in
                    handleKey(event, columns)
                }
            }
        }
    }
}

enum PaneIconGridLayout {
    static let spacing: CGFloat = 6
    static let padding: CGFloat = 12

    static func minimumWidth(iconSize: CGFloat, scale: CGFloat) -> CGFloat {
        max(96, iconSize + 44) * scale
    }

    static func columnCount(width: CGFloat, iconSize: CGFloat, scale: CGFloat) -> Int {
        max(1, Int((width - 2 * padding + spacing) / (minimumWidth(iconSize: iconSize, scale: scale) + spacing)))
    }
}

/// Loads file-specific icons outside view construction. Large icons can also show Quick Look previews.
struct PaneFileIcon: View {
    let item: FileItem
    let side: CGFloat
    var preview = false
    var large = false

    @AppStorage("themedFolders") private var themedFolders = false
    @AppStorage("folderColor") private var folderColor = "multi"
    @State private var image: NSImage?

    var body: some View {
        let tint = FolderTint(folderColor)
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Image(systemName: item.isDirectory ? "folder" : "doc")
                    .font(.system(size: side * 0.65))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
        .task(id: IconRequest(url: item.url, side: side, preview: preview, themed: themedFolders, tint: tint)) {
            await load(tint: tint)
        }
    }

    private func load(tint: FolderTint) async {
        if themedFolders, let style = ThemedFolderIcon.style(for: item) {
            image = ThemedFolderIcon.image(style.theme, side: side, glyph: large ? true : nil,
                                          link: style.link, tint: tint)
            return
        }

        let url = item.url
        let backing = NSScreen.main?.backingScaleFactor ?? 2
        let pixels = side * backing
        let bitmap = await Task.detached(priority: .utility) { () -> CGImage? in
            guard !Task.isCancelled else { return nil }
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            var rect = CGRect(x: 0, y: 0, width: pixels, height: pixels)
            return icon.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }.value
        guard !Task.isCancelled else { return }
        image = bitmap.map { NSImage(cgImage: $0, size: NSSize(width: side, height: side)) }

        guard preview, !item.isDirectory else { return }
        let step = (side / 16).rounded(.up) * 16
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: step, height: step),
                                                   scale: backing, representationTypes: .thumbnail)
        if let result = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request),
           !Task.isCancelled {
            image = result.nsImage
        }
    }

    private struct IconRequest: Equatable {
        let url: URL
        let side: CGFloat
        let preview: Bool
        let themed: Bool
        let tint: FolderTint
    }
}
