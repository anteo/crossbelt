import SwiftUI
import Quartz
import QuickLookThumbnailing

/// Gallery view: a large preview of the selected item and a strip of thumbnails under it.
struct GalleryView: View {
    let pane: PaneModel
    let app: AppModel
    let scale: CGFloat
    let showExtensions: Bool
    let themed: Bool
    @FocusState private var focused: Bool

    var body: some View {
        let items = pane.sortedItems
        let current = items.first { pane.selection.contains($0.url) } ?? items.first
        VStack(spacing: 0) {
            if let current {
                LargePreview(url: current.url)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(menu(for: current.url))
                    .padding(24)
                VStack(spacing: 2) {
                    if app.renameTarget == current.url && pane === app.active {
                        InlineNameField(pane: pane, app: app, fontSize: 14 * scale)
                            .frame(maxWidth: 320)
                    } else {
                        Text(current.displayName(showExtension: showExtensions))
                            .font(.system(size: 14 * scale, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(details(current))
                        .font(.system(size: 12 * scale))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 16)
                strip(items, current: current)
            } else {
                Color.clear.overlay(menu(for: nil))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .contentShape(Rectangle())
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .simultaneousGesture(TapGesture().onEnded { focused = true })
        .onAppear { focused = true }
        .onKeyPress(.leftArrow) { step(-1) }
        .onKeyPress(.rightArrow) { step(1) }
        .onKeyPress(.space) { preview() }
        .onKeyPress(.return) { confirm() }
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in trash() }
        // The first item counts as selected, so the toolbar actions work on what is shown.
        .task(id: items.first?.url) {
            if !items.contains(where: { pane.selection.contains($0.url) }), let first = items.first {
                pane.selection = [first.url]
            }
        }
    }

    /// The same right-click menu as in the list.
    private func menu(for url: URL?) -> FileMenuCatcher {
        FileMenuCatcher(pane: pane, app: app, url: url, items: { pane.sortedItems }) {
            InlineNameField.finish(pane, app)
            focused = true
        }
    }

    private func strip(_ items: [FileItem], current: FileItem) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(items) { item in
                        let on = pane.selection.contains(item.url) || item.url == current.url
                        Thumbnail(item: item, side: 56 * scale, themed: themed)
                            .padding(4)
                            .background(RoundedRectangle(cornerRadius: 8).fill(on ? Color.filetor : Color.clear))
                            .contentShape(Rectangle())
                            .help(item.name)
                            .overlay(menu(for: item.url))
                            .draggable(item.url)
                            .onTapGesture(count: 2) { pane.open([item.url]) }
                            .onTapGesture {
                                InlineNameField.finish(pane, app)
                                focused = true
                                if NSEvent.modifierFlags.contains(.command) {
                                    if pane.selection.contains(item.url) { pane.selection.remove(item.url) } else { pane.selection.insert(item.url) }
                                } else {
                                    pane.selection = [item.url]
                                }
                            }
                            .id(item.url)
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(height: 64 * scale)
            .padding(.vertical, 16)
            .onChange(of: current.url) { _, url in proxy.scrollTo(url) }
            .onAppear { proxy.scrollTo(current.url, anchor: .center) }
        }
    }

    private func details(_ item: FileItem) -> String {
        var parts = [item.kind]
        if !item.isDirectory || item.sizeCalculated { parts.append(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)) }
        parts.append(item.modified.formatted(date: .abbreviated, time: .omitted))
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func step(_ delta: Int) -> KeyPress.Result {
        guard app.renameTarget == nil else { return .ignored }
        let items = pane.sortedItems
        guard !items.isEmpty else { return .ignored }
        let now = items.firstIndex { pane.selection.contains($0.url) } ?? 0
        pane.selection = [items[min(max(now + delta, 0), items.count - 1)].url]
        return .handled
    }

    private func preview() -> KeyPress.Result {
        guard app.renameTarget == nil else { return .ignored }
        guard let url = pane.selection.first else { return .ignored }
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        if ArchiveKind.isArchive(url) || (v?.isDirectory == true && v?.isPackage != true) {
            app.spacePreview = url
        } else {
            app.quickLook(pane.selection)
        }
        return .handled
    }

    /// Return opens or renames, as set in Settings for the list.
    private func confirm() -> KeyPress.Result {
        guard app.renameTarget == nil else { return .ignored }
        guard !pane.selection.isEmpty else { return .ignored }
        if UserDefaults.standard.bool(forKey: "returnOpens") { pane.open(pane.selection) } else { app.beginRename(pane.selection) }
        return .handled
    }

    private func trash() -> KeyPress.Result {
        guard app.renameTarget == nil else { return .ignored }
        guard UserDefaults.standard.bool(forKey: "deleteKeyTrashes"), !pane.selection.isEmpty else { return .ignored }
        app.trash(pane.selection)
        return .handled
    }
}

/// The large Quick Look preview: pictures, PDF pages, video, text and so on.
private struct LargePreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        let holder = NSView()
        if let view = QLPreviewView(frame: .zero, style: .normal) {
            view.autostarts = false
            view.shouldCloseWithWindow = false
            view.autoresizingMask = [.width, .height]
            holder.addSubview(view)
        }
        return holder
    }

    func updateNSView(_ holder: NSView, context: Context) {
        guard let view = holder.subviews.first as? QLPreviewView else { return }
        view.frame = holder.bounds
        if view.previewItem?.previewItemURL != url { view.previewItem = url as NSURL }
    }

    static func dismantleNSView(_ holder: NSView, coordinator: ()) {
        (holder.subviews.first as? QLPreviewView)?.close()
    }
}

private struct Thumbnail: View {
    let item: FileItem
    let side: CGFloat
    let themed: Bool
    @State private var image: NSImage?

    var body: some View {
        let style = themed ? ThemedFolderIcon.style(for: item) : nil
        Image(nsImage: style.map { ThemedFolderIcon.image($0.theme, side: side, glyph: true, link: $0.link) } ?? image ?? NSWorkspace.shared.icon(forFile: item.url.path))
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: side, height: side)
            .task(id: item.url) {
                image = nil
                guard !item.isDirectory else { return }
                let request = QLThumbnailGenerator.Request(
                    fileAt: item.url,
                    size: CGSize(width: side, height: side),
                    scale: NSScreen.main?.backingScaleFactor ?? 2,
                    representationTypes: .thumbnail
                )
                if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                    image = rep.nsImage
                }
            }
    }
}
