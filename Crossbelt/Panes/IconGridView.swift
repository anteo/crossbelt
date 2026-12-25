import AppKit
import AVFoundation
import ImageIO
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// Icon view: grid of large icons with names under them.
struct IconGridView: View, FilePaneCommandTarget {
    let pane: PaneModel
    let app: AppModel
    let scale: CGFloat
    let gridIconSize: CGFloat
    let showExtensions: Bool
    let iconPreviews: Bool

    func setFileSelection(_ urls: Set<URL>) {
        pane.selection = urls
        if let position = pane.iconSelectionCursor.position, !urls.contains(position) { pane.iconSelectionCursor.reset() }
    }

    var body: some View {
        let entries = pane.visibleFiles()
        let generation = pane.navigationGeneration
        let isCurrent = { pane.isCurrentFileView(generation, mode: 1) }
        let marquee = PaneMarqueeSelection(isCurrent: isCurrent, selected: { pane.selection }, focus: focus) { urls in
            pane.iconSelectionCursor.reset()
            pane.selection = urls
        }
        PaneIconGrid(app: app, pane: pane, iconSize: gridIconSize, scale: scale,
                     scrollTarget: pane.iconSelectionCursor.position ?? pane.folderToReveal, fileCommandTarget: self,
                     marqueeSelection: marquee) {
            guard isCurrent() else { return }
            focus()
            pane.selection = []
            pane.iconSelectionCursor.reset()
        } handleKey: { event, columns, pageRows in
            pane.isCurrentFileView(generation, mode: 1) && handleKey(event, entries: entries, columns: columns, pageRows: pageRows)
        } content: {
            ForEach(entries) { item in
                tile(item, entries: entries, generation: generation).id(item.id)
            }
        }
    }

    private func tile(_ item: FileItem, entries: [FileItem], generation: Int) -> some View {
        let selected = pane.selection.contains(item.url)
        let isCurrent = { pane.isCurrentFileView(generation, mode: 1) }
        let interaction = PaneItemInteraction(
            select: { modifiers in select(item, modifiers: modifiers, in: entries) },
            open: { CommandCatalog["open"].perform(in: CommandContext(app: app, sourcePane: pane, selection: [item])) },
            dragURLs: { pane.dragURLs(startingAt: item) },
            fileDrop: FilePaneDrop(app: app, pane: pane, item: item, isCurrent: isCurrent),
            isCurrent: isCurrent,
            makeMenu: {
                if pane.selection.contains(item.url) { focus() }
                else { select(item, in: entries) }
                return FileContextMenu.make(app: app, pane: pane, items: pane.selectedFiles())
            }
        )
        return PaneIconTile(name: item.displayName(showExtension: showExtensions), scale: scale,
                            selected: selected, selectionIsActive: app.active === pane, fileURL: item.url,
                            folderReadError: item.folderReadError, fileInteraction: interaction) { selected in
            PaneFileIcon(item: item, side: gridIconSize * scale, preview: iconPreviews, large: true,
                         selected: selected, interaction: interaction)
        }
        .help(item.folderReadError ?? "")
        .accessibilityElement(children: .combine)
        .accessibilityHint(item.folderReadError ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction { if isCurrent() { select(item, in: entries) } }
        .accessibilityAction(named: Text(L10n.text("Open"))) { if isCurrent() { CommandCatalog["open"].perform(in: CommandContext(app: app, sourcePane: pane, selection: [item])) } }
    }

    private func select(_ item: FileItem, modifiers: NSEvent.ModifierFlags = [], in entries: [FileItem]) {
        focus()
        if modifiers.contains(.shift) {
            if let range = pane.iconSelectionCursor.extend(to: item.url, in: pane.selection, ordered: entries) {
                pane.selection = range
            }
        } else if modifiers.contains(.command) {
            let selection = Set(pane.selectedFiles(in: entries).map(\.url))
            pane.selection = pane.iconSelectionCursor.toggle(item.url, in: selection, ordered: entries)
        } else {
            pane.selection = [item.url]
            pane.iconSelectionCursor.reset(to: item.url)
        }
    }

    private func focus() {
        app.focusContent(of: pane)
    }

    private func handleKey(_ event: NSEvent, entries: [FileItem], columns: Int, pageRows: Int) -> Bool {
        guard let movement = PaneNavigationKey(event)?.selectionMovement(columns: columns, pageRows: pageRows) else { return false }
        if let selected = pane.iconSelectionCursor.move(in: entries, using: movement,
                                                        extending: event.modifierFlags.contains(.shift), selection: pane.selection) {
            pane.selection = selected
        }
        return true
    }
}

struct PaneIconTile<Icon: View>: View {
    let name: String
    var subtitle: String? = nil
    let scale: CGFloat
    let selected: Bool
    let selectionIsActive: Bool
    var fileURL: URL? = nil
    var folderReadError: String? = nil
    var fileInteraction: PaneItemInteraction? = nil
    @ViewBuilder let icon: (Bool) -> Icon
    @Environment(\.paneMarqueePreview) private var marqueePreview

    var body: some View {
        let selected = fileURL.flatMap { marqueePreview?.contains($0) } ?? self.selected
        let selectionColor = selectionIsActive ? Color.crossbelt : Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
        let iconBackdrop = Color.primary.opacity(0.08)
        VStack(spacing: PaneIconGridLayout.tileSpacing) {
            icon(selected)
                .overlay(alignment: .bottomTrailing) {
                    if folderReadError != nil {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 12 * scale, weight: .semibold))
                            .foregroundStyle(.red)
                            .padding(3 * scale)
                            .background(Color(nsColor: .windowBackgroundColor), in: Circle())
                            .offset(x: 4 * scale)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                }
            Text(name)
                .font(.system(size: PaneIconGridLayout.nameFontSize * scale))
                .multilineTextAlignment(.center)
                .lineLimit(PaneIconGridLayout.nameLines)
                .foregroundStyle(selected && selectionIsActive ? Color.white : Color.primary)
                .padding(.horizontal, fileInteraction == nil ? 4 : 8)
                .padding(.vertical, fileInteraction == nil ? 0 : PaneIconGridLayout.labelSelectionInset)
                .background(selected ? selectionColor : .clear, in: RoundedRectangle(cornerRadius: 4))
                .overlay { fileInteraction }
                .paneMarqueeItem(fileURL)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 11 * scale))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(PaneIconGridLayout.tilePadding)
        .frame(maxWidth: .infinity)
        .background {
            if selected && fileInteraction == nil {
                RoundedRectangle(cornerRadius: 8).fill(iconBackdrop)
            }
        }
    }
}

struct PaneIconGrid<ID: Hashable, Content: View>: View {
    let app: AppModel
    let pane: PaneModel
    let iconSize: CGFloat
    let scale: CGFloat
    let scrollTarget: ID?
    var fileCommandTarget: (any FilePaneCommandTarget)? = nil
    var marqueeSelection: PaneMarqueeSelection? = nil
    let onEmptyClick: () -> Void
    let handleKey: (NSEvent, Int, Int) -> Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        let minimumWidth = PaneIconGridLayout.minimumWidth(iconSize: iconSize, scale: scale)
        let generation = pane.navigationGeneration
        let drop = fileCommandTarget.flatMap { target in
            FilePaneDrop(app: app, pane: target.pane) { pane.isCurrentFileView(generation, mode: 1) }
        }
        GeometryReader { viewport in
            let columns = PaneIconGridLayout.columnCount(width: viewport.size.width, iconSize: iconSize, scale: scale)
            let pageRows = PaneIconGridLayout.pageRows(height: viewport.size.height, iconSize: iconSize, scale: scale,
                                                       hasSelectionInsets: marqueeSelection != nil)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: minimumWidth), spacing: PaneIconGridLayout.spacing, alignment: .top)],
                              spacing: PaneIconGridLayout.rowSpacing, content: content)
                        .padding(PaneIconGridLayout.padding)
                        .frame(minHeight: viewport.size.height, alignment: .top)
                        .modifier(PaneMarqueeBackground(fileDrop: drop, pane: pane, onClick: onEmptyClick,
                                                        selection: marqueeSelection))
                }
                .onChange(of: scrollTarget, initial: true) { _, target in
                    if let target { proxy.scrollTo(target) }
                }
            }
            .background {
                PaneKeyboardResponder(app: app, pane: pane, fileCommandTarget: fileCommandTarget) { event in
                    handleKey(event, columns, pageRows)
                }
            }
        }
    }
}

enum PaneIconGridLayout {
    static let spacing: CGFloat = 6
    static let padding: CGFloat = 12
    static let rowSpacing: CGFloat = 10
    static let tileSpacing: CGFloat = 4
    static let tilePadding: CGFloat = 6
    static let iconSelectionInset: CGFloat = 5
    static let labelSelectionInset: CGFloat = 3
    static let nameFontSize: CGFloat = 12
    static let nameLines = 2

    static func minimumWidth(iconSize: CGFloat, scale: CGFloat) -> CGFloat {
        max(96, iconSize + 44) * scale
    }

    static func columnCount(width: CGFloat, iconSize: CGFloat, scale: CGFloat) -> Int {
        max(1, Int((width - 2 * padding + spacing) / (minimumWidth(iconSize: iconSize, scale: scale) + spacing)))
    }

    static func pageRows(height: CGFloat, iconSize: CGFloat, scale: CGFloat, hasSelectionInsets: Bool = false) -> Int {
        // Use the taller, two-line labels to estimate a page even before the next rows are drawn.
        let labelHeight = CGFloat(nameLines) * nameFontSize * 1.25
        let selectionInsets = hasSelectionInsets ? 2 * (iconSelectionInset + labelSelectionInset) : 0
        let rowHeight = (iconSize + labelHeight) * scale + tileSpacing + 2 * tilePadding + rowSpacing + selectionInsets
        return max(1, Int((height - 2 * padding + rowSpacing) / rowHeight))
    }
}

/// Loads file-specific icons outside view construction. Large icons can also show Quick Look previews.
struct PaneFileIcon: View {
    private let item: FileItem?
    private let url: URL
    let side: CGFloat
    private let preview: Bool
    private let large: Bool
    private let selected: Bool
    private let interaction: PaneItemInteraction?

    @AppStorage(ThemedFolderIcon.preferenceKey) private var themedFolders = ThemedFolderIcon.enabledByDefault
    @AppStorage("folderColor") private var folderColor = "multi"
    @State private var image: NSImage?
    @State private var loadedThumbnail: NSImage?

    init(item: FileItem, side: CGFloat, preview: Bool = false, large: Bool = false,
         selected: Bool = false, interaction: PaneItemInteraction? = nil) {
        self.item = item
        url = item.url
        self.side = side
        self.preview = preview
        self.large = large
        self.selected = selected
        self.interaction = interaction
    }

    init(folder: URL, side: CGFloat) {
        item = nil
        url = folder
        self.side = side
        preview = false
        large = false
        selected = false
        interaction = nil
    }

    var body: some View {
        let tint = FolderTint(folderColor)
        let previewItem = self.previewItem
        let style = thumbnailStyle
        let thumbnail = previewItem.flatMap {
            PaneFilePreview.cachedImage(for: $0, side: side, style: style) ?? loadedThumbnail
        }
        let displayImage = image ?? previewItem.map { FileTableView.Coordinator.rowIcon(for: $0) }
        let inset = interaction == nil ? 0 : PaneIconGridLayout.iconSelectionInset
        Group {
            if let thumbnail, let layout = PaneThumbnailLayout(image: thumbnail, url: url, side: side,
                                                               usesPaper: style == .quickLook) {
                let corners = RoundedRectangle(cornerRadius: layout.cornerRadius)
                Image(nsImage: thumbnail)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: layout.size.width, height: layout.contentHeight)
                    .frame(height: layout.size.height, alignment: .top)
                    .background { if layout.isPaper { Color.white } }
                    .clipShape(corners)
                    .shadow(color: .black.opacity(PaneThumbnailLayout.shadowOpacity),
                            radius: layout.shadowRadius, y: layout.shadowOffset)
            } else if let displayImage {
                Image(nsImage: displayImage).resizable().interpolation(.high)
                    .frame(width: side, height: side)
            } else {
                Image(systemName: item?.isDirectory == false ? "doc" : "folder")
                    .font(.system(size: side * 0.65))
                    .foregroundStyle(.secondary)
                    .frame(width: side, height: side)
            }
        }
        .padding(inset)
        .overlay { interaction }
        .paneMarqueeItem(interaction == nil ? nil : url)
        .frame(width: side + 2 * inset, height: side + 2 * inset)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.primary.opacity(0.12))
                    .allowsHitTesting(false)
            }
        }
        .accessibilityHidden(true)
        .task(id: IconRequest(url: url, created: item?.created, modified: item?.modified, fileSize: previewItem?.size,
                              side: side, preview: preview, themed: themedFolders, tint: tint)) {
            await load(tint: tint)
        }
    }

    private var thumbnailStyle: PaneFilePreview.Style {
        guard large, previewItem != nil, let type = UTType(filenameExtension: url.pathExtension) else { return .quickLook }
        if type.conforms(to: .image) { return .photo }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        return .quickLook
    }

    private var previewItem: FileItem? {
        guard preview, url.isFileURL, let item, !item.isDirectory else { return nil }
        return item
    }

    private func load(tint: FolderTint) async {
        guard url.isFileURL else {
            if themedFolders, item?.isDirectory != false {
                image = ThemedFolderIcon.image(.plain, side: side, glyph: false, tint: tint)
            } else {
                image = item.map { FileTableView.Coordinator.rowIcon(for: $0) }
            }
            return
        }
        if themedFolders {
            let file: FileItem
            if let item { file = item }
            else { file = await Task.detached(priority: .utility) { [url] in FileItem(url: url) }.value }
            let style = await ThemedFolderIcon.loadStyle(for: file)
            guard !Task.isCancelled else { return }
            if let style {
                let glyph: Bool? = item == nil ? false : large ? true : nil
                image = ThemedFolderIcon.image(style.theme, side: side, glyph: glyph, link: style.link, tint: tint)
                return
            }
        }

        if let item = previewItem {
            let linksToFolder = item.isLink && !item.isPackage ? await ThemedFolderIcon.resolveLinkDestination(for: item) : false
            guard !Task.isCancelled else { return }
            let style = thumbnailStyle
            if !linksToFolder, let thumbnail = await PaneFilePreview.image(for: item, side: side, style: style) {
                if !Task.isCancelled { loadedThumbnail = thumbnail }
                return
            }
        }

        guard !Task.isCancelled else { return }
        let fileImage = await PanePathIcon.image(for: url, side: side, item: item)
        if !Task.isCancelled {
            loadedThumbnail = nil
            image = fileImage
        }
    }

    private struct IconRequest: Equatable {
        let url: URL
        let created: Date?
        let modified: Date?
        let fileSize: Int64?
        let side: CGFloat
        let preview: Bool
        let themed: Bool
        let tint: FolderTint
    }
}

struct PaneThumbnailLayout {
    static let shadowOpacity = 0.24

    let size: CGSize
    let contentHeight: CGFloat
    let isPaper: Bool
    let cornerRadius: CGFloat
    let shadowRadius: CGFloat
    let shadowOffset: CGFloat

    init?(image: NSImage, url: URL, side: CGFloat, usesPaper: Bool = true) {
        let source = image.size
        guard source.width > 0, source.height > 0, side > 0 else { return nil }
        isPaper = usesPaper && source.width == source.height
            && UTType(filenameExtension: url.pathExtension)?.conforms(to: .text) == true
        let proportions = isPaper ? CGSize(width: 3, height: 4) : source
        let scale = side / max(proportions.width, proportions.height)
        size = CGSize(width: proportions.width * scale, height: proportions.height * scale)
        contentHeight = size.width * source.height / source.width
        cornerRadius = min(8, side * 0.1)
        shadowRadius = min(3, side * 0.08)
        shadowOffset = min(1, side * 0.04)
    }

    static func rowImage(_ image: NSImage, url: URL, side: CGFloat) -> NSImage {
        let inset = min(3, side * 0.1)
        guard let layout = Self(image: image, url: url, side: side - 2 * inset) else { return image }
        return NSImage(size: CGSize(width: side, height: side), flipped: false) { canvas in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let frame = CGRect(x: canvas.midX - layout.size.width / 2, y: canvas.midY - layout.size.height / 2,
                               width: layout.size.width, height: layout.size.height)
            let path = CGPath(roundedRect: frame, cornerWidth: layout.cornerRadius, cornerHeight: layout.cornerRadius,
                              transform: nil)

            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -layout.shadowOffset), blur: layout.shadowRadius,
                              color: NSColor.black.withAlphaComponent(shadowOpacity).cgColor)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.saveGState()
            context.addPath(path)
            context.clip()
            if layout.isPaper {
                context.setFillColor(NSColor.white.cgColor)
                context.fill(frame)
            }
            context.interpolationQuality = .high
            let content = CGRect(x: frame.minX, y: frame.maxY - layout.contentHeight,
                                 width: frame.width, height: layout.contentHeight)
            image.draw(in: content, from: .zero, operation: .sourceOver, fraction: 1)
            context.restoreGState()
            context.endTransparencyLayer()
            context.restoreGState()
            return true
        }
    }
}

@MainActor enum PaneFilePreview {
    enum Style: String {
        case quickLook, photo, video
    }

    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    private static var loading: [String: Task<Void, Never>] = [:]

    static func cachedImage(for item: FileItem, side: CGFloat, style: Style = .quickLook) -> NSImage? {
        let key = cacheKey(for: item, side: roundedSide(side), scale: backingScale, style: style)
        return cache.object(forKey: key as NSString)
    }

    static func image(for item: FileItem, side: CGFloat, style: Style = .quickLook) async -> NSImage? {
        guard item.url.isFileURL, !Task.isCancelled else { return nil }
        let side = roundedSide(side)
        let scale = backingScale
        let key = cacheKey(for: item, side: side, scale: scale, style: style)
        if let image = cache.object(forKey: key as NSString) { return image }

        let task: Task<Void, Never>
        if let inFlight = loading[key] {
            task = inFlight
        } else {
            task = Task { @MainActor in
                defer { loading[key] = nil }
                let pixels = Int((side * scale).rounded(.up))
                let bitmap: CGImage?
                switch style {
                case .quickLook:
                    bitmap = nil
                case .photo:
                    bitmap = await Task.detached(priority: .utility) {
                        photoThumbnail(at: item.url, maxPixels: pixels)
                    }.value
                case .video:
                    bitmap = await videoThumbnail(at: item.url, maxPixels: pixels)
                }
                if let bitmap {
                    let image = NSImage(cgImage: bitmap, size: NSSize(width: bitmap.width, height: bitmap.height))
                    cache.setObject(image, forKey: key as NSString, cost: bitmap.bytesPerRow * bitmap.height)
                    return
                }
                let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: side, height: side),
                                                           scale: scale, representationTypes: .thumbnail)
                if let thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                    cache.setObject(thumbnail.nsImage, forKey: key as NSString, cost: pixels * pixels * 4)
                }
            }
            loading[key] = task
        }
        await task.value
        return cache.object(forKey: key as NSString)
    }

    private static func videoThumbnail(at url: URL, maxPixels: Int) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        return (try? await generator.image(at: .zero))?.image
    }

    private nonisolated static func photoThumbnail(at url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static var backingScale: CGFloat { NSScreen.main?.backingScaleFactor ?? 2 }

    /// Groups nearby icon sizes so a zoom step can reuse the same thumbnail.
    private static func roundedSide(_ side: CGFloat) -> CGFloat { (side / 16).rounded(.up) * 16 }

    private static func cacheKey(for item: FileItem, side: CGFloat, scale: CGFloat, style: Style) -> String {
        "\(item.url.absoluteString)|\(side)|\(scale)|\(style.rawValue)|\(item.created.timeIntervalSinceReferenceDate)|\(item.modified.timeIntervalSinceReferenceDate)|\(item.size)"
    }
}

@MainActor enum PanePathIcon {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 1024
        return cache
    }()
    private static var loading: [String: Task<CGImage?, Never>] = [:]

    static func cachedImage(for url: URL, side: CGFloat, item: FileItem? = nil) -> NSImage? {
        cache.object(forKey: cacheKey(for: url, pixels: pixelSize(for: side), item: item) as NSString)
    }

    static func image(for url: URL, side: CGFloat, item: FileItem? = nil) async -> NSImage? {
        guard url.isFileURL else { return nil }
        let pixels = pixelSize(for: side)
        let key = cacheKey(for: url, pixels: pixels, item: item)
        if let image = cache.object(forKey: key as NSString) { return image }
        let reader: Task<CGImage?, Never>
        if let existing = loading[key] {
            reader = existing
        } else {
            reader = Task.detached(priority: .utility) {
                let icon = NSWorkspace.shared.icon(forFile: url.path)
                var rect = CGRect(x: 0, y: 0, width: pixels, height: pixels)
                return icon.cgImage(forProposedRect: &rect, context: nil, hints: nil)
            }
            loading[key] = reader
        }
        let bitmap = await reader.value
        if let image = cache.object(forKey: key as NSString) { return image }
        loading[key] = nil
        guard let bitmap else { return nil }
        let image = NSImage(cgImage: bitmap, size: NSSize(width: pixels, height: pixels))
        cache.setObject(image, forKey: key as NSString)
        return image
    }

    private static func pixelSize(for side: CGFloat) -> CGFloat {
        max(16, ((side * (NSScreen.main?.backingScaleFactor ?? 2)) / 16).rounded(.up) * 16)
    }

    private static func cacheKey(for url: URL, pixels: CGFloat, item: FileItem?) -> String {
        let key = "\(Int(pixels)):\(url.path)"
        guard let item, item.isLink else { return key }
        return "\(key)|\(item.created.timeIntervalSinceReferenceDate)|\(item.modified.timeIntervalSinceReferenceDate)"
    }
}
