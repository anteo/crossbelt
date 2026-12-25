import SwiftUI
import UniformTypeIdentifiers

nonisolated struct Place: Identifiable, Hashable, Sendable {
    let name: String
    let icon: String
    let url: URL
    var id: URL { url }
}

struct SidebarView: View {
    let app: AppModel
    @Environment(\.appearsActive) private var appearsActive
    @AppStorage("textSize") private var textSize = 1
    @AppStorage(ThemedFolderIcon.preferenceKey) private var themedFolders = ThemedFolderIcon.enabledByDefault
    @AppStorage("folderColor") private var folderColor = "multi"

    private var favorites: [Place] { app.favorites.urls.map { app.favorites.place(for: $0) } }

    @AppStorage("sidebarCollapsed") private var collapsedRaw = ""

    private func isCollapsed(_ title: String) -> Bool { collapsedRaw.split(separator: ",").contains(Substring(title)) }

    private func toggleCollapsed(_ title: String) {
        var set = Set(collapsedRaw.split(separator: ",").map(String.init))
        if set.contains(title) { set.remove(title) } else { set.insert(title) }
        collapsedRaw = set.joined(separator: ",")
    }

    @AppStorage("sidebarOrder") private var orderRaw = "Favorites,Folders,Locations,Searches,Tags"
    @AppStorage("hiddenSidebarSections") private var hiddenRaw = ""
    @AppStorage(SidebarFolderTree.visibilityKey) private var showFolderTree = false
    @State private var folderTree = SidebarFolderTree()
    @State private var draggingSection: String?
    /// Order while dragging; a plain @State so moves animate (the saved order follows).
    @State private var liveOrder: [String]?
    @State private var draggingFavorite: URL?
    /// The sidebar in window coordinates, to tell whether a drag of a favorite ended outside it.
    @State private var sidebarFrame: CGRect = .zero

    /// Sections that can be dragged; Locations holds Cloud, Disks and Network.
    private static let allSections = ["Favorites", "Folders", "Locations", "Searches", "Tags"]
    /// Entry types that can be shown or hidden from the sidebar's context menu.
    private static let hideable: [(id: String, title: String)] = [
        ("Favorites", L10n.text("Favorites")), ("Folders", L10n.text("Folders")),
        ("Cloud", L10n.text("Cloud Storage")), ("Disks", L10n.text("Disks")),
        ("Network", L10n.text("Network")), ("Connections", L10n.text("Connections")), ("Searches", L10n.text("Searches")), ("Tags", L10n.text("Tags")),
        (AppModel.dropStackSection, L10n.text("Drop Stack"))]
    private var locationsVisible: Bool {
        ["Cloud", "Disks", "Network", "Connections"].contains { !hiddenSections.contains($0) }
    }

    private var hiddenSections: Set<String> { Set(hiddenRaw.split(separator: ",").map(String.init)) }

    private func setHidden(_ title: String, _ hidden: Bool) {
        CommandCatalog["sidebarSection"].perform(in: CommandContext(app: app, text: title, flag: hidden))
    }

    /// Right-click anywhere in the sidebar: tick the sections to show.
    @ViewBuilder private var sectionsMenu: some View {
        ForEach(Self.hideable, id: \.id) { item in
            Toggle(item.title, isOn: item.id == "Folders" ? $showFolderTree : Binding(
                get: { !hiddenSections.contains(item.id) },
                set: { setHidden(item.id, !$0) }))
        }
        Divider()
        let command = CommandCatalog["sidebarSettings"]
        Button(command.title) { command.perform(in: CommandContext(app: app)) }
    }

    /// Saved section order, placing the new folder tree below Favorites if it has no saved position.
    private var order: [String] {
        if let liveOrder { return liveOrder }
        var out: [String] = []
        for t in orderRaw.split(separator: ",").map(String.init) where Self.allSections.contains(t) && !out.contains(t) { out.append(t) }
        for t in Self.allSections where !out.contains(t) { out.append(t) }
        if !orderRaw.split(separator: ",").contains("Folders"), let index = out.firstIndex(of: "Favorites") {
            out.removeAll { $0 == "Folders" }
            out.insert("Folders", at: index + 1)
        }
        return out
    }

    /// Moves a section to the position of `target` (below it when dragged downwards, above it when dragged upwards).
    private func moveSection(_ title: String, onto target: String) {
        var o = order
        guard let from = o.firstIndex(of: title), let to = o.firstIndex(of: target), from != to else { return }
        o.remove(at: from)
        o.insert(title, at: to)
        liveOrder = o
        orderRaw = o.joined(separator: ",")
    }

    /// Clears the drag state once the mouse button is released, also when the drag is cancelled.
    private func watchDragEnd() {
        Task { @MainActor in
            while NSEvent.pressedMouseButtons != 0 { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(150))
            // A favorite dragged out of the sidebar and let go is removed from Favorites (a drop inside the
            // sidebar has already cleared the drag state).
            if let fav = app.draggingFavorite, !pointerInSidebar() {
                app.removeDraggedFavorite(fav)
            }
            app.draggingFavorite = nil
            draggingSection = nil
            draggingFavorite = nil
            draggingLocation = nil
        }
    }

    /// True when the mouse is over the sidebar (also when its position is not known, so nothing is removed by mistake).
    private func pointerInSidebar() -> Bool {
        guard sidebarFrame != .zero,
              let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }),
              let height = window.contentView?.bounds.height else { return true }
        let p = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        return sidebarFrame.contains(CGPoint(x: p.x, y: height - p.y))
    }

    private func dragCard(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13 * s, weight: .semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 8 * s)
            .frame(width: 200 * s, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(.regularMaterial))
    }

    private func sectionDelegate(_ title: String, urls: Bool = false) -> SectionDropDelegate {
        SectionDropDelegate(
            title: title,
            dragging: $draggingSection,
            draggingFavorite: draggingFavorite,
            acceptsURLs: urls,
            move: { from, to in moveSection(from, onto: to) },
            app: app
        )
    }

    @ViewBuilder private func sectionView(_ title: String) -> some View {
        switch title {
        case "Folders":
            if showFolderTree {
                foldersSection
                    .onDrop(of: [.text], delegate: sectionDelegate("Folders"))
            }
        case "Locations":
            if locationsVisible {
                locationsSection
                    .onDrop(of: [.text], delegate: sectionDelegate("Locations"))
            }
        case "Searches":
            if !hiddenSections.contains("Searches") {
                searchesSection
                    .onDrop(of: [.text], delegate: sectionDelegate("Searches"))
            }
        case "Tags":
            if !hiddenSections.contains("Tags") {
                tagsSection
                    .onDrop(of: [.text], delegate: sectionDelegate("Tags"))
            }
        default:
            if !hiddenSections.contains("Favorites") {
                section("Favorites", favorites, isFavorites: true)
                    .onDrop(of: [.text, .fileURL], delegate: sectionDelegate("Favorites", urls: true))
            }
        }
    }

    private var foldersSection: some View {
        VStack(alignment: .leading, spacing: 2 * s) {
            sectionHeader("Folders")
            if !isCollapsed("Folders") {
                let pane = app.active
                let showHidden = pane.showHidden
                let directory = pane.isFolderLocation && pane.fileContent == .folder && folderTree.contains(pane.currentURL)
                    ? pane.currentURL : nil
                VStack(alignment: .leading, spacing: 2 * s) {
                    ForEach(folderTree.rows(showHidden: showHidden)) { row in
                        folderRow(row, selected: directory.map { FileReference(row.url).sameLocation(as: $0) } ?? false)
                            .task(id: row.needsListing ? showHidden : nil) {
                                guard row.needsListing else { return }
                                await folderTree.loadChildren(of: row.url, showHidden: showHidden, fileSystems: app.fileSystems)
                            }
                    }
                }
                .onChange(of: directory, initial: true) { _, directory in
                    if let directory { folderTree.reveal(directory, showHidden: showHidden) }
                }
                .onChange(of: directory == nil ? nil : pane.sidebarFolderSnapshot, initial: true) { _, snapshot in
                    if let snapshot { folderTree.apply(snapshot) }
                }
            }
        }
    }

    private func folderRow(_ row: SidebarFolderTree.Row, selected: Bool) -> some View {
        let name = row.url.lastPathComponent
        let expansionLabel = L10n.format(row.isExpanded ? "Collapse %@" : "Expand %@", name)
        let command = CommandCatalog.folder(row.url, title: name)
        return HStack(spacing: 6 * s) {
            if row.isExpandable {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { folderTree.toggle(row.url) }
                } label: {
                    Image(systemName: row.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9 * s, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14 * s, height: 18 * s)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expansionLabel)
                .help(expansionLabel)
            } else {
                Color.clear.frame(width: 14 * s, height: 18 * s)
                    .accessibilityHidden(true)
            }
            Button { command.perform(in: CommandContext(app: app)) } label: {
                HStack(spacing: 8 * s) {
                    if themedFolders, row.depth > 0 {
                        glassFolderIcon(named: name)
                    } else {
                        Image(systemName: row.depth == 0 ? "house" : "folder")
                            .font(.system(size: 12.5 * s))
                            .foregroundStyle(Color.crossbelt)
                            .frame(width: 20 * s)
                    }
                    Text(name)
                        .font(.system(size: 13 * s))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 4 * s)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(row.url.path)
        }
        .padding(.leading, 8 + CGFloat(row.depth) * 12 * s)
        .padding(.trailing, 8)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.primary.opacity(0.09) : Color.clear))
    }

    private func glassFolderIcon(named name: String) -> some View {
        Image(nsImage: ThemedFolderIcon.image(FolderTheme(folderName: name) ?? .plain, side: 22 * s,
                                              glyph: false, tint: FolderTint(folderColor)))
            .resizable()
            .interpolation(.high)
            .frame(width: 20 * s, height: 20 * s)
    }

    /// One row of the Locations section: a cloud provider, a disk or Network.
    private struct LocationEntry: Identifiable {
        let id: String
        let place: Place?      // nil = Network
        let ejectable: Bool
    }

    @AppStorage("locationsOrder") private var locOrderRaw = ""
    @State private var draggingLocation: String?
    /// Order while dragging; a plain @State so the moves animate like the Favorites (the saved order follows).
    @State private var liveLocOrder: [String]?

    /// Default order (cloud, disks, Network) with the saved manual order applied on top.
    private var locationEntries: [LocationEntry] {
        var all: [LocationEntry] = []
        if !hiddenSections.contains("Cloud") {
            all += cloud.map { LocationEntry(id: "cloud:" + $0.url.path, place: $0, ejectable: false) }
        }
        if !hiddenSections.contains("Disks") {
            let represented = hiddenSections.contains("Connections") ? [] : app.connectionSessions.representedMountPaths(
                devices.map(\.mount), saved: app.connections.items
            )
            all += devices.map(\.place).filter { !represented.contains($0.url.standardizedFileURL.path) }
                .map { LocationEntry(id: "disk:" + $0.url.path, place: $0, ejectable: $0.url.path != "/") }
        }
        if !hiddenSections.contains("Network") {
            all.append(LocationEntry(id: "network", place: nil, ejectable: false))
        }
        let saved = liveLocOrder ?? locOrderRaw.split(separator: "\n").map(String.init)
        var out: [LocationEntry] = []
        for id in saved { if let e = all.first(where: { $0.id == id }), !out.contains(where: { $0.id == id }) { out.append(e) } }
        for e in all where !out.contains(where: { $0.id == e.id }) { out.append(e) }
        return out
    }

    private func moveLocation(_ id: String, onto target: String) {
        var ids = locationEntries.map(\.id)
        guard let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: target), from != to else { return }
        ids.remove(at: from)
        ids.insert(id, at: to)
        liveLocOrder = ids
        locOrderRaw = ids.joined(separator: "\n")
    }

    /// Cloud storage, disks (with eject) and Network in one section, like Finder; rows can be dragged into any order.
    private var locationsSection: some View {
        VStack(alignment: .leading, spacing: 2 * s) {
            sectionHeader("Locations")
            ForEach(isCollapsed("Locations") ? [] : locationEntries) { e in
                locationRow(e)
            }
            if !isCollapsed("Locations"), !hiddenSections.contains("Connections") {
                connectionsSection
            }
        }
    }

    private var connectionsSection: some View {
        VStack(alignment: .leading, spacing: 2 * s) {
            sectionHeader("Connections", addCommand: CommandCatalog["newConnection"], draggable: false)
                .padding(.top, 5 * s)

            if !isCollapsed("Connections") {
                ForEach(app.connections.items) { connection in
                    let session = app.connectionSessions.active[connection.id]
                    let connected = session?.usable == true
                    let active = connected && app.active.fileDirectory.flatMap { directory in
                        session.flatMap { FileReference.relativePath(of: directory, under: $0.root) }
                    } != nil
                    let opening = app.connectionSessions.opening == connection.id
                    let disconnecting = app.connectionSessions.isEjectingConnection(connection.id)
                    HStack(spacing: 8 * s) {
                        Button { app.openConnection(connection, in: app.active) } label: {
                            HStack(spacing: 8 * s) {
                                Image(systemName: connection.kind.icon)
                                    .foregroundStyle(Color.crossbelt)
                                    .frame(width: 20 * s)
                                Text(connection.title).lineLimit(1)
                            }
                            .font(.system(size: 13 * s))
                            .padding(.vertical, 5 * s)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(connection.kind.title + " · " + (connection.url?.host ?? connection.title))

                        if opening || disconnecting {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 18 * s, height: 18 * s)
                                .accessibilityLabel(Text(disconnecting ? L10n.text("Disconnecting") : L10n.text("Connecting")))
                        } else if connected {
                            ejectButton(L10n.text("Disconnect")) { app.disconnectConnection(connection) }
                        }
                    }
                    .padding(.horizontal, 8)
                    .background(RoundedRectangle(cornerRadius: 7).fill(active ? Color.primary.opacity(0.09) : Color.clear))
                    .contentShape(Rectangle())
                    .disabled(app.connectionSessions.opening != nil || disconnecting)
                    .contextMenu {
                        Button(L10n.text("Edit…")) { app.editConnection(connection) }
                            .disabled(disconnecting)
                        if connected && !disconnecting {
                            Button(L10n.text("Disconnect")) { app.disconnectConnection(connection) }
                        }
                        Divider()
                        Button(L10n.text("Remove Connection")) { app.removeConnection(connection) }
                            .disabled(disconnecting)
                    }
                }
            }
        }
    }

    private func ejectButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "eject.fill")
                .font(.system(size: 10 * s))
                .frame(width: 18 * s)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(SidebarActionHover())
        .accessibilityLabel(Text(title))
        .help(Text(title))
    }

    @ViewBuilder private func locationRow(_ e: LocationEntry) -> some View {
        let name = e.place?.name ?? L10n.text("Network")
        let on: Bool = {
            if let p = e.place {
                return app.active.isShowingFolder(p.url)
            }
            return app.active.location is NetworkPane
        }()
        HStack(spacing: 8 * s) {
            Image(systemName: e.place?.icon ?? "globe")
                .font(.system(size: 12.5 * s))
                .foregroundStyle(Color.crossbelt)
                .frame(width: 20 * s)
            Text(name)
                .font(.system(size: 13 * s))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if e.ejectable, let p = e.place {
                ejectButton(L10n.text("Eject")) {
                    CommandCatalog["eject"].perform(in: CommandContext(app: app, targetURL: p.url))
                }
                .disabled(app.connectionSessions.isEjectingMount(at: p.url))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5 * s)
        .background(RoundedRectangle(cornerRadius: 7).fill(on ? Color.primary.opacity(0.09) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture {
            if let p = e.place {
                CommandCatalog["open"].perform(in: CommandContext(app: app, targetURL: p.url))
            } else {
                CommandCatalog["browseNetwork"].perform(in: CommandContext(app: app))
            }
        }
        .onDrag {
            draggingLocation = e.id
            watchDragEnd()
            return NSItemProvider(object: e.id as NSString)
        } preview: {
            dragCard(name)
        }
        .onDrop(of: [.text], delegate: LocationRowDropDelegate(
            id: e.id,
            dragging: $draggingLocation,
            move: { from, to in withAnimation(.easeInOut(duration: 0.22)) { moveLocation(from, onto: to) } },
            draggingSection: draggingSection,
            moveSection: { from in withAnimation(.easeInOut(duration: 0.22)) { moveSection(from, onto: "Locations") } }))
    }

    @State private var tick = 0
    @State private var availableCloud: [CloudLocation] = []
    @State private var devices: [MountedDevice] = []

    nonisolated private struct MountedDevice: Equatable, Sendable {
        let place: Place
        let mount: ConnectionSessions.MountedShare
    }

    nonisolated private static func readMountedDevices() -> [MountedDevice] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsInternalKey, .volumeURLForRemountingKey]
        let vols = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return vols.map { url in
            let v = try? url.resourceValues(forKeys: Set(keys))
            let name = url.path == "/" ? FileManager.default.displayName(atPath: "/") : (v?.volumeName ?? url.lastPathComponent)
            let place = Place(name: name, icon: (v?.volumeIsInternal ?? true) ? "internaldrive" : "externaldrive", url: url)
            let address = v?.volumeURLForRemounting.flatMap { SavedConnection.historyAddress($0.absoluteString) }
            return MountedDevice(place: place, mount: .init(root: url, address: address))
        }
    }

    private func refreshMountedDevices() async {
        let reader = Task.detached(priority: .utility) { Self.readMountedDevices() }
        let mounted = await withTaskCancellationHandler { await reader.value } onCancel: { reader.cancel() }
        guard !Task.isCancelled else { return }
        if devices != mounted { devices = mounted }
        recognizeMountedConnections()
    }

    private func recognizeMountedConnections() {
        app.connectionSessions.recognizeMountedShares(devices.map(\.mount), saved: app.connections.items)
    }

    private var cloud: [Place] {
        availableCloud.map { Place(name: $0.name, icon: $0.icon, url: $0.url) }
    }

    private func refreshCloudLocations() async {
        let locations = await Task.detached(priority: .utility) { CloudLocation.all() }.value
        guard !Task.isCancelled else { return }

        var readable = Set(availableCloud.map(\.url)).intersection(locations.map(\.url))
        availableCloud = locations.filter { readable.contains($0.url) }
        await withTaskGroup(of: (URL, Bool).self) { group in
            for location in locations {
                group.addTask(priority: .utility) { (location.url, location.canListContents()) }
            }
            // A slow provider can finish after locations that are already ready to show.
            for await (url, canList) in group {
                guard !Task.isCancelled else { return }
                if canList { readable.insert(url) } else { readable.remove(url) }
                availableCloud = locations.filter { readable.contains($0.url) }
            }
        }
    }

    private var s: CGFloat { UIScale.value(textSize) }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14 * s) {
                        ForEach(order, id: \.self) { title in
                            sectionView(title)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollContentBackground(.hidden)
                .frame(maxHeight: .infinity)

                if app.showsSidebarTransfers {
                    SidebarTransfers(app: app, scale: s)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 8)
                }

                if app.isDropStackVisible(hiddenSections: hiddenRaw) {
                    dropStack(maximumListHeight: geometry.size.height * 0.45)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                }
            }
        }
        .contentShape(Rectangle())
        .contextMenu { sectionsMenu }
        .background(Color.primary.opacity(0.04))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { sidebarFrame = $0 }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in tick += 1 }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in tick += 1 }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in tick += 1 }
        .task(id: tick) { await refreshCloudLocations() }
        .task(id: tick) { await refreshMountedDevices() }
        .onChange(of: app.connections.items) { _, _ in recognizeMountedConnections() }
    }

    @ViewBuilder private func sectionHeader(_ title: String, addCommand: AppCommand? = nil, draggable: Bool = true) -> some View {
        let label = L10n.text(title)
        let header = HStack(spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { toggleCollapsed(title) }
            } label: {
                HStack(spacing: 4) {
                    Text(label)
                        .font(.system(size: 11.5 * s, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: isCollapsed(title) ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8 * s, weight: .bold))
                        .fixedSize()
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: addCommand == nil ? 0 : 18 * s)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isCollapsed(title) ? L10n.format("Expand %@", label) : L10n.format("Collapse %@", label))
            .help(label)
            if let addCommand {
                let context = CommandContext(app: app)
                Button { addCommand.perform(in: context) } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12.5 * s))
                        .frame(width: 18 * s, height: 18 * s)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(SidebarActionHover())
                .disabled(!addCommand.canRun(in: context))
                .accessibilityLabel(Text(addCommand.title))
                .help(addCommand.title)
            }
        }
        .foregroundStyle(Color.secondary)
        .padding(.horizontal, 8)
        .padding(.bottom, 2 * s)
        .contentShape(Rectangle())

        if draggable {
            header.onDrag {
                draggingSection = title
                watchDragEnd()
                return NSItemProvider(object: title as NSString)
            } preview: {
                dragCard(title)
            }
        } else {
            header
        }
    }

    private func section(_ title: String, _ places: [Place], ejectURLs: Set<URL> = [], isFavorites: Bool = false, trailing: AnyView? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2 * s) {
            sectionHeader(title)
            ForEach(isCollapsed(title) ? [] : places) { p in
                let on = app.active.isShowingFolder(p.url) || (SavedConnection.favoriteID(p.url).flatMap { id in
                    let path = p.url.pathComponents.filter { $0 != "/" }
                    return app.connectionSessions.active[id]?.resolve(path)
                }.map { app.active.isShowingFolder($0) } ?? false)
                HStack(spacing: 8 * s) {
                    if isFavorites, themedFolders, ["folder", "menubar.dock.rectangle", "doc", "arrow.down.circle", "house", "square.grid.2x2"].contains(p.icon) {
                        glassFolderIcon(named: p.name)
                    } else {
                        Image(systemName: p.icon)
                            .font(.system(size: 12.5 * s))
                            .foregroundStyle(Color.crossbelt)
                            .frame(width: 20 * s)
                    }
                    Text(p.name)
                        .font(.system(size: 13 * s))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if ejectURLs.contains(p.url) {
                        ejectButton(L10n.text("Eject")) {
                            CommandCatalog["eject"].perform(in: CommandContext(app: app, targetURL: p.url))
                        }
                        .disabled(app.connectionSessions.isEjectingMount(at: p.url))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5 * s)
                .background(RoundedRectangle(cornerRadius: 7).fill(on ? Color.primary.opacity(0.09) : Color.clear))
                .contentShape(Rectangle())
                .onTapGesture {
                    if isFavorites {
                        CommandCatalog.folder(p.url, title: p.name).perform(in: CommandContext(app: app))
                    } else {
                        CommandCatalog["open"].perform(in: CommandContext(app: app, targetURL: p.url))
                    }
                }
                .modifier(FavoriteRowModifier(enabled: isFavorites, url: p.url, app: app, dragging: $draggingFavorite,
                                              card: dragCard(p.name), onDragStart: watchDragEnd))
            }
            if !isCollapsed(title), let trailing { trailing }
        }
    }

    private func tagCircle(_ color: NSColor?) -> some View {
        Group {
            if let color {
                Circle().fill(Color(nsColor: color))
            } else {
                Circle().strokeBorder(Color.primary.opacity(0.45), lineWidth: 1.4)
            }
        }
        .frame(width: 10.5 * s, height: 10.5 * s)
    }

    private var searchesSection: some View {
        let store = SavedSearchStore.shared
        return VStack(alignment: .leading, spacing: 2 * s) {
            sectionHeader("Searches", addCommand: CommandCatalog["savedSearch"])
            if !isCollapsed("Searches") {
                ForEach(store.items) { search in
                    let on = app.active.savedSearchID == search.id
                    HStack(spacing: 8 * s) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12.5 * s))
                            .foregroundStyle(Color.crossbelt)
                            .frame(width: 20 * s)
                        Text(search.name)
                            .font(.system(size: 13 * s))
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5 * s)
                    .background(RoundedRectangle(cornerRadius: 7).fill(on ? Color.primary.opacity(0.09) : Color.clear))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        CommandCatalog["showSavedSearch"].perform(in: CommandContext(app: app, savedSearch: search))
                    }
                    .contextMenu {
                        let context = CommandContext(app: app, savedSearch: search)
                        ForEach(["editSavedSearch", "removeSavedSearch"], id: \.self) { id in
                            let command = CommandCatalog[id]
                            Button(command.title) { command.perform(in: context) }
                        }
                    }
                }
            }
        }
    }

    private var tagsSection: some View {
        let store = TagStore.shared
        return VStack(alignment: .leading, spacing: 2 * s) {
            sectionHeader("Tags")
            if !isCollapsed("Tags") {
                ForEach(store.all) { tag in
                    let on = app.active.tagFilter == tag.name && app.active.savedSearchID == nil
                    HStack(spacing: 8 * s) {
                        tagCircle(tag.color)
                            .frame(width: 20 * s)
                        Text(tag.name)
                            .font(.system(size: 13 * s))
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5 * s)
                    .background(RoundedRectangle(cornerRadius: 7).fill(on ? Color.primary.opacity(0.09) : Color.clear))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        CommandCatalog["browseTag"].perform(in: CommandContext(app: app, text: tag.name))
                    }
                    .contextMenu {
                        if tag.color == nil {
                            let command = CommandCatalog["removeSidebarTag"]
                            Button(command.title) { command.perform(in: CommandContext(app: app, text: tag.name)) }
                        }
                    }
                }
            }
        }
    }

    @State private var dropTargeted = false
    @State private var dropStackFocused = false

    private func dropStack(maximumListHeight: CGFloat) -> some View {
        let urls = app.dropStack
        let focused = dropStackFocused && appearsActive
        let list = DropStackList(
            urls: urls, scale: s, themedFolders: themedFolders, tint: FolderTint(folderColor),
            selectionColor: AccentStore.shared.customColor,
            maximumHeight: maximumListHeight, focusRequest: app.dropStackFocusRequest,
            selectAllRequest: app.dropStackSelectAllRequest,
            app: app, onFocusChange: { dropStackFocused = $0 }
        )

        return VStack(spacing: 8 * s) {
            ZStack {
                if urls.isEmpty {
                    VStack(spacing: 4 * s) {
                        Image(systemName: "square.3.layers.3d")
                            .font(.system(size: 16 * s, weight: .light))
                        Text(L10n.text("Drag files here to collect them"))
                            .font(.system(size: 13 * s))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(Color.primary.opacity(0.5))
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12 * s)
                } else {
                    Color.clear.frame(height: list.height)
                }
            }
            .overlay { list }
            .padding(.top, urls.isEmpty ? 0 : 6 * s)

            if !urls.isEmpty {
                dropStackFooter(count: urls.count)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6 * s)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(style: StrokeStyle(lineWidth: focused ? 2 : 1, dash: focused ? [] : [4, 3]))
                .foregroundStyle(focused || dropTargeted ? Color.crossbelt : Color.primary.opacity(0.3))
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            app.addToDropStack(urls)
            return true
        } isTargeted: { dropTargeted = $0 }
        .onDisappear { dropStackFocused = false }
    }

    private func dropStackFooter(count: Int) -> some View {
        let fileCount = Text(L10n.count("%lld files", count))
            .foregroundStyle(.secondary)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                fileCount
                Spacer(minLength: 0)
                dropStackActions
            }
            VStack(alignment: .leading, spacing: 4 * s) {
                fileCount
                dropStackActions.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .font(.system(size: 11.5 * s))
    }

    private var dropStackActions: some View {
        HStack(spacing: 6) {
            let select = CommandCatalog["selectAll"]
            Button(select.title) { select.perform(in: CommandContext(app: app, dropStack: app.dropStack)) }
            Button(L10n.text("Clear")) { CommandCatalog["clearDropStack"].perform(in: CommandContext(app: app)) }
        }
        .buttonStyle(.plain)
    }
}

private struct SidebarActionHover: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .foregroundStyle(hovered && isEnabled ? Color.primary : Color.secondary)
            .onHover { hovered = $0 }
    }
}

/// Drag to reorder (live, with animation), drop folders to add, right-click to remove (Favorites only).
struct FavoriteRowModifier<Card: View>: ViewModifier {
    let enabled: Bool
    let url: URL
    let app: AppModel
    @Binding var dragging: URL?
    let card: Card
    let onDragStart: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content
                .onDrag {
                    dragging = url
                    app.draggingFavorite = url
                    onDragStart()
                    // Plain text, like the Locations rows: a file URL made macOS treat the drag as a file drag,
                    // and it froze when the pointer crossed the window edge.
                    return NSItemProvider(object: ("crossbelt-favorite:" + url.absoluteString) as NSString)
                } preview: {
                    card
                }
                .onDrop(of: [.fileURL, .text], delegate: FavoriteRowDropDelegate(url: url, dragging: $dragging, app: app))
                .contextMenu {
                    let command = CommandCatalog["removeFavorite"]
                    Button(command.title) { command.perform(in: CommandContext(app: app, targetURL: url)) }
                }
        } else {
            content
        }
    }
}

/// Reads file URLs from a drop and hands each one over on the main actor.
@MainActor
func addDroppedURLs(_ info: DropInfo, to app: AppModel, before: URL?) {
    let providers = info.itemProviders(for: [.fileURL])
    let pane = app.active
    Task {
        var folders: [URL] = []
        for provider in providers {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
            }
            if let url, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                folders.append(url)
            }
        }
        app.addFavorites(folders, in: pane, before: before)
    }
}

/// Dropping on a Favorites row: a favorite being moved slides into place (move cursor, no plus);
/// folders from a file list are added before the row (plus cursor).
struct FavoriteRowDropDelegate: DropDelegate {
    let url: URL
    @Binding var dragging: URL?
    let app: AppModel

    func validateDrop(info: DropInfo) -> Bool { dragging != nil || info.hasItemsConforming(to: [.fileURL]) }

    func dropEntered(info: DropInfo) {
        guard let d = dragging, d != url else { return }
        withAnimation(.easeInOut(duration: 0.22)) { app.favorites.move(d, onto: url) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: dragging != nil ? .move : .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        if dragging != nil { dragging = nil; return true }
        addDroppedURLs(info, to: app, before: url)
        return true
    }
}

/// Dropping on a sidebar section: a dragged section slides into place (move cursor);
/// on Favorites, folders from a file list are added at the end.
struct SectionDropDelegate: DropDelegate {
    let title: String
    @Binding var dragging: String?
    let draggingFavorite: URL?
    let acceptsURLs: Bool
    let move: (String, String) -> Void
    let app: AppModel

    func validateDrop(info: DropInfo) -> Bool {
        dragging != nil || draggingFavorite != nil || (acceptsURLs && info.hasItemsConforming(to: [.fileURL]))
    }

    func dropEntered(info: DropInfo) {
        guard let d = dragging, d != title else { return }
        withAnimation(.easeInOut(duration: 0.22)) { move(d, title) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: (dragging != nil || draggingFavorite != nil) ? .move : .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        if dragging != nil { dragging = nil; return true }
        if draggingFavorite != nil { return true }
        guard acceptsURLs else { return false }
        addDroppedURLs(info, to: app, before: nil)
        return true
    }
}

/// Dropping on a Locations row: a row being moved slides into place; a dragged section is handed to the section order.
struct LocationRowDropDelegate: DropDelegate {
    let id: String
    @Binding var dragging: String?
    let move: (String, String) -> Void
    let draggingSection: String?
    let moveSection: (String) -> Void

    func validateDrop(info: DropInfo) -> Bool { dragging != nil || draggingSection != nil }

    func dropEntered(info: DropInfo) {
        if let d = dragging { if d != id { move(d, id) } }
        else if let s = draggingSection, s != "Locations" { moveSection(s) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}

/// Dropping a favorite anywhere outside the sidebar (on the panes or the toolbar) removes it from Favorites.
/// The drop is accepted so the dragged card does not slide back before it disappears.
struct RemoveFavoriteDropDelegate: DropDelegate {
    let app: AppModel

    func validateDrop(info: DropInfo) -> Bool { app.draggingFavorite != nil }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        guard let fav = app.draggingFavorite else { return false }
        app.removeDraggedFavorite(fav)
        return true
    }
}
