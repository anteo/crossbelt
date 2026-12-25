import SwiftUI
import QuickLookThumbnailing

/// Right-hand info panel: details of the selected item, or of the current folder when nothing is selected.
struct InfoPanel: View {
    let app: AppModel
    @AppStorage("textSize") private var textSize = 1
    @AppStorage(ThemedFolderIcon.preferenceKey) private var themedFolders = ThemedFolderIcon.enabledByDefault
    @AppStorage("folderColor") private var folderColor = "multi"
    @State private var totalSize: Int64?
    @State private var thumbnail: NSImage?

    private var s: CGFloat { UIScale.value(textSize) }

    var body: some View {
        if let directory = app.active.fileDirectory {
            details(directory, selection: app.activeFileSelection.sorted { $0.path < $1.path })
        }
    }

    private func details(_ directory: URL, selection urls: [URL]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14 * s) {
                if urls.count > 1 {
                    multiple(urls)
                } else {
                    single(urls.first ?? directory, isFolderView: urls.isEmpty)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 270 * s)
        .background(Color.primary.opacity(0.025))
        .task(id: urls) {
            thumbnail = nil
            if urls.count == 1, let url = urls.first {
                let request = QLThumbnailGenerator.Request(
                    fileAt: url,
                    size: CGSize(width: 240 * s, height: 220 * s),
                    scale: NSScreen.main?.backingScaleFactor ?? 2,
                    representationTypes: .thumbnail
                )
                if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request), !Task.isCancelled {
                    thumbnail = rep.nsImage
                }
            }
        }
        .task(id: urls + [directory]) {
            totalSize = nil
            let list = urls.isEmpty ? [directory] : urls
            let size = await Task.detached(priority: .userInitiated) {
                list.map { FileTools.size(of: $0) }.reduce(0, +)
            }.value
            if !Task.isCancelled { totalSize = size }
        }
    }

    private func single(_ url: URL, isFolderView: Bool) -> some View {
        let item = FileItem(url: url)
        return VStack(alignment: .leading, spacing: 14 * s) {
            HStack {
                Spacer()
                if let thumbnail, !isFolderView {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 238 * s, maxHeight: 220 * s)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                } else {
                    Image(nsImage: ThemedFolderIcon.icon(forFile: url, side: 84 * s))
                        .resizable()
                        .frame(width: 84 * s, height: 84 * s)
                        .id("\(themedFolders)\(folderColor)")
                }
                Spacer()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent)
                    .font(.system(size: 15 * s, weight: .semibold))
                    .textSelection(.enabled)
                if isFolderView {
                    Text(L10n.text("Current folder")).foregroundStyle(.secondary)
                }
            }
            Divider()
            row(L10n.text("Kind"), item.kind)
            row(L10n.text("Size"), sizeText)
            row(L10n.text("Path"), FileReference(url).displayPath)
            Divider()
            row(L10n.text("Created"), date(item.created))
            row(L10n.text("Modified"), date(item.modified))
            row(L10n.text("Last opened"), date(item.lastOpened))
        }
        .font(.system(size: 12.5 * s))
    }

    private func multiple(_ urls: [URL]) -> some View {
        VStack(alignment: .leading, spacing: 14 * s) {
            Text(L10n.format("%@ items selected", "\(urls.count)"))
                .font(.system(size: 15 * s, weight: .semibold))
            Divider()
            row(L10n.text("Total size"), sizeText)
        }
        .font(.system(size: 12.5 * s))
    }

    private var sizeText: String {
        guard let totalSize else { return L10n.text("Calculating…") }
        return ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
    }

    private func date(_ d: Date) -> String {
        d == .distantPast ? "--" : d.formatted(date: .abbreviated, time: .shortened)
    }

    private func row(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 11 * s)).foregroundStyle(Color.primary.opacity(0.45))
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
