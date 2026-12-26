import AppKit
import SwiftUI

struct PaneLayout<Header: View, Content: View>: View {
    let scale: CGFloat
    let isActive: Bool
    let dual: Bool
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header()
                .padding(.vertical, 4 * scale)
                .frame(minHeight: 44 * scale)
            Group {
                if dual && isActive {
                    Rectangle().fill(Color.crossbelt)
                } else {
                    Divider()
                }
            }
            .frame(height: dual ? 2 : nil)
            content()
        }
    }
}

struct PaneHeaderBar<Icon: View, Title: View, Status: View, Actions: View>: View {
    let scale: CGFloat
    var gridIconSize: Binding<Double>? = nil
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let title: () -> Title
    @ViewBuilder let status: () -> Status
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 0) {
            icon()
                .font(.system(size: 26 * scale))
                .foregroundStyle(Color.crossbelt)
                .frame(width: 32 * scale)
                .padding(.leading, 14)

            VStack(alignment: .leading, spacing: 2 * scale) {
                title()
                    .font(.system(size: 14 * scale))
                    .frame(height: 19 * scale)
                HStack(spacing: 6 * scale) {
                    status()
                        .font(.system(size: 13 * scale))
                        .foregroundStyle(Color.primary.opacity(0.55))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let gridIconSize {
                        GridIconSizeControls(size: gridIconSize, scale: scale)
                    }
                }
                .padding(.leading, 8 * scale)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            actions()
        }
        .padding(.trailing, 8 * scale)
    }
}

private struct GridIconSizeControls: View {
    @Binding var size: Double
    let scale: CGFloat

    private let sizes = 32.0...160.0
    private let step = 16.0

    var body: some View {
        HStack(spacing: 3 * scale) {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 11 * scale))
                .foregroundStyle(.secondary)
                .help(L10n.text("Icon Size"))
                .accessibilityHidden(true)
            sizeButton("minus", title: L10n.text("Decrease Icon Size"), size: max(sizes.lowerBound, size - step))
            IconSlider(value: $size, range: sizes, scale: 0.65 * scale, step: step, trackThickness: 3)
                .frame(minWidth: 34 * scale, maxWidth: 52 * scale)
                .help(L10n.text("Icon Size"))
                .accessibilityLabel(L10n.text("Icon Size"))
            sizeButton("plus", title: L10n.text("Increase Icon Size"), size: min(sizes.upperBound, size + step))
        }
    }

    private func sizeButton(_ icon: String, title: String, size newSize: Double) -> some View {
        SizeButton(icon: icon, title: title, scale: scale, enabled: newSize != size) { size = newSize }
            .frame(width: 16 * scale, height: 17 * scale)
    }

    // Keep the click on the button when the surrounding pane also observes taps for activation.
    private struct SizeButton: NSViewRepresentable {
        let icon: String
        let title: String
        let scale: CGFloat
        let enabled: Bool
        let action: () -> Void

        func makeNSView(context: Context) -> NSButton {
            let button = NSButton()
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.setButtonType(.momentaryPushIn)
            button.target = context.coordinator
            button.action = #selector(Coordinator.press)
            return button
        }

        func updateNSView(_ button: NSButton, context: Context) {
            context.coordinator.action = action
            button.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10 * scale, weight: .semibold))
            button.contentTintColor = NSColor(Color.crossbelt)
            button.isEnabled = enabled
            button.toolTip = title
            button.setAccessibilityLabel(title)
        }

        func makeCoordinator() -> Coordinator { Coordinator() }

        final class Coordinator: NSObject {
            var action: (() -> Void)?

            @objc func press() { action?() }
        }
    }
}

/// Clickable path and status above the file list.
struct FolderPaneHeader: View {
    let pane: PaneModel
    let app: AppModel
    let status: String?
    let scale: CGFloat
    @Binding var gridIconSize: Double
    @State private var contentWidth: CGFloat = 0
    @State private var viewWidth: CGFloat = 0

    private var s: CGFloat { scale }

    /// Shows the end of a long path, or the start when everything fits. Runs again whenever the pane is resized,
    /// so an offset from an earlier, narrower layout never sticks.
    private func align(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            if contentWidth <= viewWidth + 0.5 {
                proxy.scrollTo("start", anchor: .leading)
            } else {
                proxy.scrollTo("end", anchor: .trailing)
            }
        }
    }

    private func crumbs(from base: URL) -> [URL] {
        var list: [URL] = [base]
        var cur = base
        let skip = base.pathComponents.count
        for part in pane.currentURL.pathComponents.dropFirst(skip) {
            cur = cur.appending(path: part, directoryHint: .isDirectory)
            list.append(cur)
        }
        return list
    }

    /// Right-click menu of a crumb (folder or disk in the path).
    @ViewBuilder private func crumbMenu(_ url: URL, ejectable: Bool) -> some View {
        let file = FileItem(reference: FileReference(url), isDirectory: true)
        let context = CommandContext(app: app, sourcePane: pane, selection: [file], targetURL: url)
        crumbAction("open", in: context)
        if app.dual { crumbAction("openInOtherPane", in: context) }
        crumbAction("openInNewTab", in: context)
        Divider()
        crumbAction("copyPath", in: context)
        if pane.fileSystems.nativeURL(at: url) != nil {
            crumbAction("getInfo", in: context)
            crumbAction("revealInFinder", in: context)
            crumbAction("terminal", in: context)
        }
        Divider()
        crumbAction("favorites", in: context)
        crumbAction("saveConnection", in: context)
        if FileReference(url).sameLocation(as: FileReference(url).root ?? url),
           let container = pane.fileSystems.containerPresentation(at: url) {
            Divider()
            Button(container.closeTitle) { app.closeFileSystem(at: url) }
        }
        if ejectable {
            Divider()
            crumbAction("eject", in: context)
        }
    }

    private func crumbAction(_ id: String, in context: CommandContext) -> some View {
        let command = CommandCatalog[id]
        return Button(command.title(in: context)) { command.perform(in: context) }
            .disabled(!command.canRun(in: context))
    }

    var body: some View {
        let location = pane.pathRoot
        let readingMetadata = pane.showsMetadataReading
        let status = readingMetadata ? L10n.text("Reading metadata…") : self.status
        let showsIconSize = pane.viewMode == 1 || pane.viewMode == PaneModel.galleryViewMode
        PaneHeaderBar(scale: scale, gridIconSize: showsIconSize ? $gridIconSize : nil) {
            Button { pane.navigate(to: location.url) } label: {
                Image(systemName: location.icon)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(location.name)
            .contextMenu { crumbMenu(location.url, ejectable: location.ejectable) }
        } title: {
            pathBar(base: location.url, name: location.name, ejectable: location.ejectable)
        } status: {
            if let status {
                HStack(spacing: 8 * s) {
                    if let container = pane.fileSystems.containerPresentation(at: pane.currentURL),
                       !pane.fileSystems.allows(.write, at: pane.currentURL) {
                        Image(systemName: "lock")
                            .help(container.readOnlyTitle)
                            .accessibilityLabel(container.readOnlyTitle)
                    }
                    Text(status)
                        .help(status)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if readingMetadata || pane.searchActive || pane.savedSearchID != nil || pane.canStopSearch {
                        progressControls(readingMetadata: readingMetadata)
                    }
                }
                .frame(height: 17 * s)
            }
        } actions: {
            EmptyView()
        }
    }

    private func progressControls(readingMetadata: Bool) -> some View {
        let command = CommandCatalog["stopSearch"]
        let context = CommandContext(app: app, sourcePane: pane)
        let running = readingMetadata || pane.canStopSearch
        let canStopMetadataSort = readingMetadata && pane.readingMetadataSort
        return HStack(spacing: 6 * s) {
            Color.clear.frame(width: 14 * s, height: 14 * s)
                .overlay {
                    if readingMetadata || (running && !pane.aiAsking) { ProgressView().controlSize(.mini) }
                }
                .accessibilityHidden(true)
            if !readingMetadata || canStopMetadataSort || pane.canStopSearch {
                Button(L10n.text("Stop")) {
                    if canStopMetadataSort { pane.stopMetadataSort() }
                    else { command.perform(in: context) }
                }
                .controlSize(.mini)
                .tint(Color.primary)
                .accessibilityLabel(Text(canStopMetadataSort ? L10n.text("Stop") : command.title))
                .disabled(!canStopMetadataSort && !command.canRun(in: context))
            }
        }
        .fixedSize()
        .opacity(running ? 1 : 0)
        .allowsHitTesting(running)
        .accessibilityHidden(!running)
    }

    private func pathBar(base: URL, name: String, ejectable: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    Color.clear.frame(width: 0, height: 1).id("start")
                    HStack(spacing: 6 * s) {
                        ForEach(Array(crumbs(from: base).enumerated()), id: \.element) { index, url in
                            if index > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9 * s, weight: .semibold))
                                    .foregroundStyle(Color.primary.opacity(0.35))
                                    .accessibilityHidden(true)
                            }
                            Button { pane.navigate(to: url) } label: {
                                HStack(spacing: 5 * s) {
                                    if index > 0 {
                                        PaneFileIcon(folder: url, side: 15 * s)
                                    }
                                    Text(index == 0 ? name : url.lastPathComponent)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                            .contextMenu { crumbMenu(url, ejectable: index == 0 && ejectable) }
                        }
                    }
                    .padding(.leading, 8 * s)
                    .padding(.trailing, 14)
                    Color.clear.frame(width: 0, height: 1).id("end")
                }
                .background(GeometryReader { g in
                    Color.clear.onChange(of: g.size.width, initial: true) { _, w in contentWidth = w; align(proxy) }
                })
            }
            .background(GeometryReader { g in
                Color.clear.onChange(of: g.size.width, initial: true) { _, w in viewWidth = w; align(proxy) }
            })
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 12 * s)
                    Rectangle()
                }
            }
            .onChange(of: pane.currentURL) { _, _ in align(proxy) }
        }
        .help(pane.currentURL.path)
    }
}

nonisolated struct FolderPathRoot: Sendable {
    let url: URL
    let name: String
    let icon: String
    let ejectable: Bool

    private static let systemURL = URL(filePath: "/", directoryHint: .isDirectory)

    static func candidate(for url: URL) -> URL {
        if let provider = CloudLocation.rootCandidate(for: url) { return provider }
        let parts = url.standardizedFileURL.pathComponents
        if parts.count >= 3, parts[1] == "Volumes" {
            return URL(filePath: "/Volumes/" + parts[2], directoryHint: .isDirectory)
        }
        return systemURL
    }

    static func placeholder(for candidate: URL) -> Self {
        if candidate == systemURL { return Self(url: systemURL, name: "/", icon: "internaldrive", ejectable: false) }
        let icon = candidate.path.hasPrefix("/Volumes/") ? "externaldrive" : "cloud"
        return Self(url: candidate, name: candidate.lastPathComponent, icon: icon, ejectable: false)
    }

    static func read(_ candidate: URL) -> Self {
        if candidate.path.hasPrefix("/Volumes/") {
            let values = try? candidate.resourceValues(forKeys: [.isSymbolicLinkKey, .volumeIsLocalKey])
            // The boot volume can appear under /Volumes as a link to the system root.
            if values?.isSymbolicLink != true {
                let icon = values?.volumeIsLocal == false ? "externaldrive.connected.to.line.below" : "externaldrive"
                return Self(url: candidate, name: candidate.lastPathComponent, icon: icon, ejectable: true)
            }
        } else if candidate != systemURL,
                  let cloud = CloudLocation.all().first(where: { $0.url.standardizedFileURL.path == candidate.path }) {
            return Self(url: cloud.url, name: cloud.name, icon: cloud.icon, ejectable: false)
        }
        return Self(url: systemURL, name: FileManager.default.displayName(atPath: "/"), icon: "internaldrive", ejectable: false)
    }
}

/// iCloud Drive and cloud provider folders with friendly names. One provider with one account is just "Google Drive";
/// with several accounts the account is added, e.g. "Google Drive (name@example.com)".
nonisolated struct CloudLocation: Sendable {
    let name: String
    let icon: String
    let url: URL

    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let iCloud = home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory)
    private static let storage = home.appending(path: "Library/CloudStorage", directoryHint: .isDirectory)

    func canListContents() -> Bool {
        (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) != nil
    }

    static func all() -> [CloudLocation] {
        let fm = FileManager.default
        var out: [CloudLocation] = []
        if fm.fileExists(atPath: iCloud.path) { out.append(CloudLocation(name: L10n.text("iCloud Drive"), icon: "icloud", url: iCloud)) }
        let dirs = (try? fm.contentsOfDirectory(at: storage, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for url in dirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let n = url.lastPathComponent
            let (provider, account): (String, String) = {
                if n.hasPrefix("GoogleDrive-") { return (L10n.text("Google Drive"), String(n.dropFirst("GoogleDrive-".count))) }
                if n.hasPrefix("OneDrive-") { return (L10n.text("OneDrive"), String(n.dropFirst("OneDrive-".count))) }
                if n.hasPrefix("Dropbox") { return ("Dropbox", "") }
                return (n, "")
            }()
            let same = dirs.filter { $0.lastPathComponent.hasPrefix(n.split(separator: "-").first.map(String.init) ?? n) }.count
            let name = (same > 1 && !account.isEmpty) ? "\(provider) (\(account))" : provider
            out.append(CloudLocation(name: name, icon: "cloud", url: url))
        }
        return out
    }

    static func rootCandidate(for location: URL) -> URL? {
        let path = location.standardizedFileURL.path
        if path == iCloud.path || path.hasPrefix(iCloud.path + "/") { return iCloud }
        let prefix = storage.path + "/"
        guard path.hasPrefix(prefix), let provider = path.dropFirst(prefix.count).split(separator: "/").first else { return nil }
        return storage.appending(path: String(provider), directoryHint: .isDirectory)
    }
}
