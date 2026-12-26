import AppKit
import QuickLookUI
import SwiftUI

struct GalleryView: View, FilePaneCommandTarget {
    let pane: PaneModel
    let app: AppModel
    let scale: CGFloat
    let gridIconSize: CGFloat
    let showExtensions: Bool
    let iconPreviews: Bool

    private var thumbnailSide: CGFloat { gridIconSize * scale }

    var keyboardItems: [FileItem] { pane.visibleFiles().filter { $0.folderReadError == nil } }

    func setFileSelection(_ urls: Set<URL>) { pane.setIconSelection(urls) }

    var body: some View {
        let entries = keyboardItems
        let current = selectedItem(in: entries)
        let generation = pane.navigationGeneration
        let isCurrent = { pane.isCurrentFileView(generation, mode: PaneModel.galleryViewMode) }
        let drop = FilePaneDrop(app: app, pane: pane, isCurrent: isCurrent)
        VStack(spacing: 0) {
            Group {
                if let current {
                    GalleryFilePreview(item: current, app: app, scale: scale)
                        .id(GalleryPreviewRevision(current))
                        .padding(16 * scale)
                } else {
                    PaneContentBackground(fileDrop: drop, pane: pane, onClick: focus, isCurrent: isCurrent)
                        .overlay {
                            if pane.fileContent == .folder, let error = pane.errorMessage {
                                ContentUnavailableView(L10n.text("Cannot open folder"), systemImage: "lock", description: Text(error))
                            }
                        }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let current {
                Text(current.displayName(showExtension: showExtensions))
                    .font(.system(size: 13 * scale, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 12 * scale)
                    .padding(.bottom, 6 * scale)
            }
            if !entries.isEmpty {
                Divider()
                strip(entries, current: current, isCurrent: isCurrent)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .background {
            PaneKeyboardResponder(app: app, pane: pane, fileCommandTarget: self) { event in
                isCurrent() && handleKey(event, entries: entries)
            }
        }
        .onChange(of: entries.first?.url, initial: true) { _, first in
            if isCurrent(), let first, selectedItem(in: entries) == nil {
                setFileSelection([first])
            }
        }
    }

    /// The moving end of a range is the item shown in the preview.
    func selectedItem(in entries: [FileItem]) -> FileItem? {
        let selected = pane.selectedFiles(in: entries)
        return selected.first { $0.url == pane.iconSelectionCursor.position } ?? selected.first
    }

    private func strip(_ entries: [FileItem], current: FileItem?, isCurrent: @escaping () -> Bool) -> some View {
        let verticalPadding = 6 * scale
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6 * scale) {
                    ForEach(entries) { item in
                        thumbnail(item, entries: entries, isCurrent: isCurrent)
                    }
                }
                .padding(.horizontal, 12 * scale)
                .padding(.vertical, verticalPadding)
            }
            .frame(height: thumbnailSide + 2 * (PaneIconGridLayout.iconSelectionInset + verticalPadding))
            .onChange(of: current?.id, initial: true) { _, id in
                if let id { proxy.scrollTo(id) }
            }
            .onChange(of: thumbnailSide) { _, _ in
                if let id = current?.id { proxy.scrollTo(id) }
            }
        }
    }

    private func thumbnail(_ item: FileItem, entries: [FileItem], isCurrent: @escaping () -> Bool) -> some View {
        let selected = pane.selection.contains(item.url)
        let interaction = PaneItemInteraction(
            select: { modifiers in select(item, modifiers: modifiers, in: entries) },
            open: { open(item) },
            dragURLs: { pane.dragURLs(startingAt: item) },
            fileDrop: FilePaneDrop(app: app, pane: pane, item: item, isCurrent: isCurrent),
            isCurrent: isCurrent,
            makeMenu: {
                if selected { focus() } else { select(item, in: entries) }
                return FileContextMenu.make(app: app, pane: pane, items: pane.selectedFiles())
            }
        )
        return PaneFileIcon(item: item, side: thumbnailSide, preview: iconPreviews, large: true,
                            selected: selected, interaction: interaction)
            .help(item.name)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.displayName(showExtension: showExtensions))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { if isCurrent() { select(item, in: entries) } }
            .accessibilityAction(named: Text(L10n.text("Open"))) { if isCurrent() { open(item) } }
    }

    private func select(_ item: FileItem, modifiers: NSEvent.ModifierFlags = [], in entries: [FileItem]) {
        focus()
        pane.selectIcon(item, modifiers: modifiers, in: entries)
    }

    private func open(_ item: FileItem) {
        CommandCatalog["open"].perform(in: CommandContext(app: app, sourcePane: pane, selection: [item]))
    }

    private func focus() { app.focusContent(of: pane) }

    func handleKey(_ event: NSEvent, entries: [FileItem]) -> Bool {
        let movement: PaneNavigationKey.Movement
        switch PaneNavigationKey(event) {
        case .left: movement = .offset(-1)
        case .right: movement = .offset(1)
        case .home: movement = .first
        case .end: movement = .last
        default: return false
        }
        guard let selection = pane.iconSelectionCursor.move(in: entries, using: movement,
                                                            extending: event.modifierFlags.contains(.shift),
                                                            selection: pane.selection) else { return false }
        pane.selection = selection
        return true
    }
}

private struct GalleryPreviewRevision: Hashable {
    let url: URL
    let modified: Date
    let size: Int64
    let providerVersion: String?

    init(_ item: FileItem) {
        url = item.url
        modified = item.modified
        size = item.size
        providerVersion = item.providerVersion
    }
}

private struct GalleryFilePreview: View {
    let item: FileItem
    let app: AppModel
    let scale: CGFloat
    @State private var loading = false
    @State private var copy: LocalFileWorkspace.ExportedCopy?
    @State private var error: String?

    var body: some View {
        let nativeURL = app.fileSystems.nativeURL(at: item.url)
        let canPreview = !item.expandable && app.fileSystems.canPreview(item)
        Group {
            if canPreview, let url = nativeURL ?? copy?.url {
                NativeGalleryPreview(url: url)
            } else {
                VStack(spacing: 10 * scale) {
                    PaneFileIcon(item: item, side: 88 * scale, large: true)
                    if loading {
                        ProgressView().accessibilityLabel(L10n.text("Loading…"))
                    } else if nativeURL == nil, canPreview {
                        Button(L10n.text("Load Preview")) {
                            error = nil
                            loading = true
                        }
                        .buttonStyle(PathsButtonStyle(scale: scale))
                    }
                    if let error {
                        Text(error).font(.system(size: 12 * scale)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task(id: loading) {
            guard loading else { return }
            do {
                let downloaded = try await app.remoteCopy(for: item)
                if !Task.isCancelled { copy = downloaded }
            } catch is CancellationError {
                // A different thumbnail can cancel this request.
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if !Task.isCancelled { loading = false }
        }
    }
}

private struct NativeGalleryPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        let holder = NSView()
        if let preview = QLPreviewView(frame: .zero, style: .normal) {
            preview.autostarts = false
            preview.shouldCloseWithWindow = false
            preview.autoresizingMask = [.width, .height]
            holder.addSubview(preview)
        }
        return holder
    }

    func updateNSView(_ holder: NSView, context: Context) {
        guard let preview = holder.subviews.first as? QLPreviewView else { return }
        preview.frame = holder.bounds
        if preview.previewItem?.previewItemURL != url { preview.previewItem = url as NSURL }
    }

    static func dismantleNSView(_ holder: NSView, coordinator: ()) {
        (holder.subviews.first as? QLPreviewView)?.close()
    }
}
