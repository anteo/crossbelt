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
                    Rectangle().fill(Color.filetor)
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
    let onNewTab: () -> Void
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let title: () -> Title
    @ViewBuilder let status: () -> Status
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 0) {
            icon()
                .font(.system(size: 26 * scale))
                .foregroundStyle(Color.primary.opacity(0.55))
                .frame(width: 32 * scale)
                .padding(.leading, 14)

            VStack(alignment: .leading, spacing: 2 * scale) {
                title()
                    .font(.system(size: 14 * scale))
                    .frame(height: 19 * scale)
                status()
                    .font(.system(size: 13 * scale))
                    .foregroundStyle(Color.primary.opacity(0.55))
                    .lineLimit(1)
                    .padding(.leading, 8 * scale)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            actions()

            Button(action: onNewTab) {
                Image(systemName: "plus")
                    .font(.system(size: 14 * scale))
                    .foregroundStyle(Color.primary.opacity(0.55))
                    .frame(width: 36 * scale, height: 30 * scale)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .help("New Tab")
            .accessibilityLabel("New Tab")
        }
    }
}

/// Clickable path and status above the file list.
struct FolderPaneHeader: View {
    let pane: PaneModel
    let app: AppModel
    let status: String?
    let scale: CGFloat
    let onNewTab: () -> Void
    @AppStorage("themedFolders") private var themedFolders = false
    @AppStorage("folderColor") private var folderColor = "multi"
    @State private var contentWidth: CGFloat = 0
    @State private var viewWidth: CGFloat = 0

    private var s: CGFloat { scale }

    private func crumbIcon(_ url: URL) -> NSImage {
        _ = folderColor
        if themedFolders, let style = ThemedFolderIcon.style(for: FileItem(url: url)) {
            return ThemedFolderIcon.image(style.theme, side: 15 * s, glyph: false, link: style.link)
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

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

    /// Mounted volume (under /Volumes) the pane is in, if any. Its crumbs start at the volume, not at the boot disk.
    private var volumeRoot: URL? {
        let parts = pane.currentURL.standardizedFileURL.pathComponents
        guard parts.count >= 3, parts[1] == "Volumes" else { return nil }
        let v = URL(filePath: "/Volumes/" + parts[2])
        // The boot disk shows up as a symlink in /Volumes; treat it as the normal root.
        if (try? v.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { return nil }
        return v
    }

    private var root: (url: URL, name: String, icon: String, ejectable: Bool) {
        if let cloud = CloudLocation.containing(pane.currentURL) {
            return (cloud.url, cloud.name, cloud.icon, false)
        }
        if let volume = volumeRoot {
            let local = (try? volume.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal ?? true
            let icon = local ? "externaldrive" : "externaldrive.connected.to.line.below"
            return (volume, volume.lastPathComponent, icon, true)
        }
        return (URL(filePath: "/"), FileManager.default.displayName(atPath: "/"), "internaldrive", false)
    }

    private func crumbs(from base: URL) -> [URL] {
        var list: [URL] = [base]
        var cur = base
        let skip = base.standardizedFileURL.pathComponents.count
        for part in pane.currentURL.standardizedFileURL.pathComponents.dropFirst(skip) {
            cur = cur.appending(path: part)
            list.append(cur)
        }
        return list
    }

    /// Right-click menu of a crumb (folder or disk in the path).
    @ViewBuilder private func crumbMenu(_ url: URL, ejectable: Bool) -> some View {
        let ownGroup = app.groups.first { g in g.tabs.contains { $0 === pane } }
        let otherGroup = app.groups.first { $0 !== ownGroup }
        Button("Open") { pane.navigate(to: url) }
        if app.dual, let otherGroup {
            Button("Open in Other Pane") { otherGroup.current.navigate(to: url) }
        }
        if let ownGroup {
            Button("Open in New Tab") { ownGroup.newTab(at: url) }
        }
        Divider()
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.path, forType: .string)
        }
        Button("Get Info") { app.getInfo([url]) }
        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        Button("Open in Terminal") {
            NSWorkspace.shared.open([url],
                                    withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                    configuration: NSWorkspace.OpenConfiguration())
        }
        Divider()
        Button("Add to Favorites") { app.favorites.insert([url], before: nil) }
        if ejectable {
            Divider()
            Button("Eject") { app.eject(url) }
        }
    }

    var body: some View {
        let location = root
        PaneHeaderBar(scale: scale, onNewTab: onNewTab) {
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
                HStack(spacing: 10) {
                    if pane.searching { ProgressView().controlSize(.small) }
                    Text(status).help(status)
                    if pane.searching {
                        Button("Stop") { pane.stopSearch() }
                            .controlSize(.small)
                            .fixedSize()
                    }
                }
            }
        } actions: {
            EmptyView()
        }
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
                                        Image(nsImage: crumbIcon(url))
                                            .resizable()
                                            .interpolation(.high)
                                            .frame(width: 15 * s, height: 15 * s)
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


/// iCloud Drive and cloud provider folders with friendly names. One provider with one account is just "Google Drive";
/// with several accounts the account is added, e.g. "Google Drive (name@example.com)".
nonisolated struct CloudLocation: Sendable {
    let name: String
    let icon: String
    let url: URL

    func canListContents() -> Bool {
        (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) != nil
    }

    static func all() -> [CloudLocation] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var out: [CloudLocation] = []
        let icloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if fm.fileExists(atPath: icloud.path) { out.append(CloudLocation(name: "iCloud Drive", icon: "icloud", url: icloud)) }
        let storage = home.appendingPathComponent("Library/CloudStorage")
        let dirs = (try? fm.contentsOfDirectory(at: storage, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for url in dirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let n = url.lastPathComponent
            let (provider, account): (String, String) = {
                if n.hasPrefix("GoogleDrive-") { return ("Google Drive", String(n.dropFirst("GoogleDrive-".count))) }
                if n.hasPrefix("OneDrive-") { return ("OneDrive", String(n.dropFirst("OneDrive-".count))) }
                if n.hasPrefix("Dropbox") { return ("Dropbox", "") }
                return (n, "")
            }()
            let same = dirs.filter { $0.lastPathComponent.hasPrefix(n.split(separator: "-").first.map(String.init) ?? n) }.count
            let name = (same > 1 && !account.isEmpty) ? "\(provider) (\(account))" : provider
            out.append(CloudLocation(name: name, icon: "cloud", url: url))
        }
        return out
    }

    /// The provider folder that contains the given location, if any.
    static func containing(_ location: URL) -> CloudLocation? {
        let path = location.standardizedFileURL.path
        guard path.contains("/Library/CloudStorage/") || path.contains("/Library/Mobile Documents/com~apple~CloudDocs") else { return nil }
        return all().first { path == $0.url.standardizedFileURL.path || path.hasPrefix($0.url.standardizedFileURL.path + "/") }
    }

    /// Title of a folder: the provider name for a cloud provider's own folder, otherwise the folder name.
    static func title(for url: URL) -> String {
        let last = url.lastPathComponent
        guard last.hasPrefix("GoogleDrive-") || last.hasPrefix("OneDrive-") || last.hasPrefix("Dropbox") || last == "com~apple~CloudDocs",
              let c = containing(url), c.url.standardizedFileURL.path == url.standardizedFileURL.path else {
            return (last.isEmpty || last == "/") ? FileManager.default.displayName(atPath: "/") : last
        }
        return c.name
    }
}
