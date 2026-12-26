import AppKit
import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General", appearance = "Appearance", rows = "Rows", window = "Window"
    case shortcuts = "Shortcuts", contextMenu = "Context Menu", externalTools = "External Tools"
    case metadataSources = "Metadata Sources", sorting = "Sorting"
    case folderAccess = "Folder Access", ai = "AI Search", about = "About"
    var id: String { rawValue }
    var title: String { L10n.text(rawValue) }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .shortcuts: "command"
        case .contextMenu: "list.bullet.rectangle"
        case .externalTools: "wrench.and.screwdriver"
        case .metadataSources: "doc.text.magnifyingglass"
        case .appearance: "circle.lefthalf.filled"
        case .rows: "list.bullet"
        case .window: "sidebar.left"
        case .sorting: "tray.full"
        case .folderAccess: "folder"
        case .ai: "sparkles"
        case .about: "info.circle"
        }
    }
}

struct SettingsSheet: View {
    let app: AppModel
    @Environment(\.closePanel) private var dismiss

    @AppStorage("appearance") private var appearance = 2
    @AppStorage("textSize") private var textSize = 1
    @AppStorage("listIconSize") private var listIconSize = 17.0
    @AppStorage(ThemedFolderIcon.preferenceKey) private var themedFolders = ThemedFolderIcon.enabledByDefault
    @AppStorage("folderColor") private var folderColor = "multi"
    @AppStorage("striped") private var striped = true
    @AppStorage("statusBar") private var statusBar = true
    @AppStorage("startDual") private var startDual = true
    @AppStorage("showSidebar") private var showSidebar = true
    @AppStorage("hiddenSidebarSections") private var hiddenSections = ""
    @AppStorage(SidebarFolderTree.visibilityKey) private var showFolderTree = false
    @AppStorage("showHidden") private var showHidden = false
    @AppStorage(FilePaneDragAction.preferenceKey) private var dragAction = FilePaneDragAction.copy.rawValue
    @AppStorage("sortDownloads") private var sortDownloads = false
    @State private var sortFolders = DownloadsSorter.folders.map(\.path)
    @State private var sortRules = DownloadsSorter.rules
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var page: SettingsPage = .general
    @AppStorage("aiProvider") private var aiProvider = 0
    @AppStorage("aiOtherURL") private var aiOtherURL = ""
    @AppStorage("aiOtherModel") private var aiOtherModel = ""
    @AppStorage("aiLocalAddress") private var aiLocalAddress = AIStore.defaultLocalAddress
    @AppStorage("aiLocalModel") private var aiLocalModel = ""
    @State private var apiKeyText = ""
    @State private var otherStatus = ""
    @State private var localStatus = ""
    @State private var localModels: [String] = []
    @State private var testing = false

    static let defaultAccentIndex = 4 // Orange
    // Keep the palette order stable because the selected index is stored in preferences.
    static let accents: [(name: String, color: Color)] = [
        (L10n.text("Blue"), .blue), (L10n.text("Purple"), .purple), (L10n.text("Pink"), Color(red: 1.0, green: 0.16, blue: 0.67)),
        (L10n.text("Red"), .red), (L10n.text("Orange"), .orange), (L10n.text("Green"), .green), (L10n.text("Graphite"), .gray),
    ]
    private static let rainbowSwatch = AnyShapeStyle(
        AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .pink, .red], center: .center)
    )
    static let sizeNames = ["S", "M", "L", "XL"]
    static let scrollIndicatorSpace = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay) + 4

    private var s: CGFloat { UIScale.value(textSize) }

    // MARK: Building blocks

    private func group<Content: View>(_ title: String? = nil, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8 * s) {
            if let title {
                Text(title).font(.system(size: 13 * s, weight: .semibold)).padding(.leading, 4)
            }
            VStack(spacing: 0) { content() }
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.1)))
        }
    }

    private func row<Trailing: View>(_ title: String, _ subtitle: String? = nil, last: Bool = false,
                                     link: URL? = nil, @ViewBuilder trailing: () -> Trailing) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if let link {
                        Link(title, destination: link)
                    } else {
                        Text(title)
                    }
                    if let subtitle {
                        Text(subtitle).font(.system(size: 11 * s)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 12)
                trailing()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10 * s)
            if !last { Divider().padding(.horizontal, 14) }
        }
    }

    private func switchRow(_ title: String, subtitle: String? = nil, isOn: Binding<Bool>, last: Bool = false) -> some View {
        row(title, subtitle, last: last) {
            Toggle("", isOn: isOn).labelsHidden().toggleStyle(PillSwitchStyle(scale: s))
        }
    }

    private func viewOptionRow(_ id: String, last: Bool = false) -> some View {
        let command = CommandCatalog[id]
        let context = CommandContext(app: app)
        return switchRow(command.title, isOn: Binding(
            get: { command.state?(context) ?? false },
            set: { enabled in
                if command.state?(context) != enabled { command.perform(in: context) }
            }
        ), last: last)
    }

    // MARK: Sorting page

    private func sortSection<C: View>(_ label: String, last: Bool = false, @ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8 * s) {
                Text(label).font(.system(size: 11 * s)).foregroundStyle(.secondary)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12 * s)
            if !last { Divider() }
        }
    }

    private func saveSortFolders() {
        DownloadsSorter.folders = sortFolders.map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    private func chooseFolder() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.text("Choose")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url.path
    }

    @ViewBuilder private var sortingContent: some View {
        group {
            row(L10n.text("Sort files into folders automatically"), L10n.text("Sorts the files in the folders below, now and as new ones arrive.")) {
                Toggle("", isOn: Binding(
                    get: { sortDownloads },
                    set: { on in
                        sortDownloads = on
                        app.downloadSorter.setEnabled(on)
                    })).labelsHidden().toggleStyle(PillSwitchStyle(scale: s))
            }
            sortSection(L10n.text("Folders")) {
                VStack(spacing: 0) {
                    ForEach(sortFolders, id: \.self) { path in
                        HStack(spacing: 10) {
                            Image(systemName: "folder.fill").foregroundStyle(Color.crossbelt)
                            Text((path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 8)
                            Button {
                                sortFolders.removeAll { $0 == path }
                                saveSortFolders()
                            } label: { Image(systemName: "xmark").foregroundStyle(.secondary) }
                                .buttonStyle(.plain)
                                .help(L10n.text("Remove this folder"))
                        }
                        .padding(.vertical, 5 * s)
                    }
                }
                HStack(spacing: 12) {
                    Text(L10n.text("Folders on a disk that is not connected wait until it is back."))
                        .font(.system(size: 11 * s)).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(L10n.text("Add Folder…")) {
                        guard let path = chooseFolder(), !sortFolders.contains(path) else { return }
                        sortFolders.append(path)
                        saveSortFolders()
                        if sortDownloads { app.downloadSorter.rescan() }
                    }
                    .buttonStyle(PathsButtonStyle(scale: s))
                    .fixedSize()
                }
            }
            sortSection(L10n.text("Rules")) {
                if !sortRules.isEmpty {
                    HStack(spacing: 8) {
                        Text(L10n.text("Match")).frame(width: 124 * s, alignment: .leading)
                        Text(L10n.text("Value")).frame(width: 104 * s, alignment: .leading)
                        Text(L10n.text("Move to")).frame(maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(width: 14 * s, height: 1)
                    }
                    .font(.system(size: 11 * s))
                    .foregroundStyle(.secondary)
                }
                ForEach($sortRules) { $rule in
                    HStack(spacing: 8) {
                        Picker("", selection: $rule.kind) {
                            Text(L10n.text("Extension")).tag(SortRule.Kind.ext)
                            Text(L10n.text("Name contains")).tag(SortRule.Kind.name)
                        }
                        .neutralMenuStyle()
                        .labelsHidden()
                        .frame(width: 124 * s)
                        TextField(rule.kind == .ext ? L10n.text("psd, ai") : "invoice", text: $rule.value)
                            .textFieldStyle(PathsTextFieldStyle(scale: s))
                            .frame(width: 104 * s)
                        HStack(spacing: 6) {
                            TextField(L10n.text("Folder name or path"), text: $rule.folder)
                                .textFieldStyle(.plain)
                            Button {
                                if let path = chooseFolder() { rule.folder = (path as NSString).abbreviatingWithTildeInPath }
                            } label: { Image(systemName: "folder").foregroundStyle(.secondary) }
                                .buttonStyle(.plain)
                                .help(L10n.text("Choose a folder"))
                        }
                        .padding(.horizontal, 10 * s)
                        .padding(.vertical, 6 * s)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .textBackgroundColor)))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.18)))
                        Button {
                            let id = rule.id
                            sortRules.removeAll { $0.id == id }
                        } label: { Image(systemName: "xmark").foregroundStyle(.secondary) }
                            .buttonStyle(.plain)
                            .frame(width: 14 * s)
                            .help(L10n.text("Remove this rule"))
                    }
                }
                HStack(spacing: 12) {
                    Text(sortRules.isEmpty ? L10n.text("No rules yet. Files go into the folders by type.") : L10n.text("Checked first, top to bottom."))
                        .font(.system(size: 11 * s)).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(L10n.text("Add Rule")) { sortRules.append(SortRule()) }
                        .buttonStyle(PathsButtonStyle(scale: s))
                        .fixedSize()
                }
            }
            sortSection(L10n.text("Everything else goes by type"), last: true) {
                Text(DownloadsSorter.typeFolders.map(\.folder).joined(separator: ", "))
                    .font(.system(size: 11 * s)).foregroundStyle(.secondary)
            }
        }
        .onChange(of: sortRules) { _, new in DownloadsSorter.rules = new }
    }

    private func folderCard(_ title: String, _ subtitle: String, _ image: NSImage, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 44, height: 44)
                Text(title).font(.system(size: 12 * s, weight: .semibold))
                Text(subtitle).font(.system(size: 10 * s)).foregroundStyle(.secondary)
            }
            .frame(width: 140 * s)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.crossbelt : Color.primary.opacity(0.12), lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
    }

    /// Slider with Smaller and Bigger under its ends, like the icon size slider in Finder.
    private func iconSlider(value: Binding<Double>, range: ClosedRange<Double>, width: CGFloat) -> some View {
        VStack(spacing: -5 * s) {
            IconSlider(value: value, range: range, scale: s)
            HStack {
                Text(L10n.text("Smaller"))
                Spacer(minLength: 0)
                Text(L10n.text("Bigger"))
            }
            .font(.system(size: 10 * s))
            .foregroundStyle(.secondary)
        }
        .frame(width: width)
    }

    private var aboutLine: String {
        let copyright = L10n.text("NSHumanReadableCopyright", table: "InfoPlist")
        return "Crossbelt \(UpdateChecker.installedVersionLabel)" + (copyright.isEmpty ? "" : " · \(copyright)")
    }

    // MARK: Pages

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                Button { dismiss() } label: {
                    Circle().fill(Color(red: 0.93, green: 0.42, blue: 0.37)).frame(width: 14, height: 14)
                }
                .buttonStyle(.plain)
                .help(L10n.text("Close"))
                Circle().fill(Color.primary.opacity(0.14)).frame(width: 14, height: 14)
                Circle().fill(Color.primary.opacity(0.14)).frame(width: 14, height: 14)
            }
            .padding(.leading, 6)
            .padding(.top, 2)
            .padding(.bottom, 16)
            ForEach(SettingsPage.allCases) { p in
                let on = page == p
                Button { page = p } label: {
                    HStack(spacing: 10) {
                        Image(systemName: p.symbol)
                            .font(.system(size: 13 * s))
                            .foregroundStyle(on ? Color.white : Color.crossbelt)
                            .frame(width: 20)
                        Text(p == .shortcuts ? L10n.text("Shortcuts (settings sidebar)") : p.title)
                            .lineLimit(1)
                            .foregroundStyle(on ? Color.white : Color.primary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30 * s)
                    .background(RoundedRectangle(cornerRadius: 8).fill(on ? Color.crossbelt : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(p.title)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: 240 * s)
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.05))
    }

    private func colourDots(_ items: [(id: String, name: String, fill: AnyShapeStyle)], selected: String, size: CGFloat, pick: @escaping (String) -> Void) -> some View {
        HStack(spacing: 8) {
            ForEach(items, id: \.id) { item in
                colourDot(item.name, selected: selected == item.id, size: size, pick: { pick(item.id) }) {
                    Circle().fill(item.fill)
                }
            }
        }
    }

    private func colourDot<Swatch: View>(_ name: String, selected: Bool, size: CGFloat,
                                        pick: @escaping () -> Void, @ViewBuilder swatch: () -> Swatch) -> some View {
        Button(action: pick) {
            swatch()
                .frame(width: size, height: size)
                .padding(2)
                .overlay(Circle().stroke(Color.primary.opacity(selected ? 0.9 : 0), lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(name)
    }

    private var accentDots: some View {
        let accent = AccentStore.shared
        let size = 20 * s
        return HStack(spacing: 8) {
            colourDot(L10n.text("System accent colour"), selected: accent.index == AccentStore.system, size: size,
                      pick: { accent.select(AccentStore.system) }) {
                Circle().fill(Color.primary.opacity(0.1)).overlay {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12 * s, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(Self.accents.indices, id: \.self) { index in
                let preset = Self.accents[index]
                colourDot(preset.name, selected: accent.index == index, size: size, pick: { accent.select(index) }) {
                    Circle().fill(preset.color)
                }
            }
            colourDot(L10n.text("Custom"), selected: accent.index == AccentStore.custom, size: size,
                      pick: { accent.select(AccentStore.custom) }) {
                Circle().fill(Self.rainbowSwatch).overlay {
                    if let color = accent.savedCustomColor {
                        Circle().fill(color).padding(4 * s)
                    }
                }
            }
        }
    }

    private var dragActionHint: String {
        switch FilePaneDragAction(rawValue: dragAction) ?? .copy {
        case .copy: L10n.text("Copies files. Hold ⌘ to move.")
        case .move: L10n.text("Moves files. Hold ⌘ or ⌥ to copy.")
        case .likeFinder: L10n.text("Moves within a volume. Copies between volumes.")
        }
    }

    @ViewBuilder private var pageContent: some View {
        @Bindable var tb = app.toolbarModel
        @Bindable var am = app
        switch page {
        case .shortcuts, .contextMenu, .externalTools, .metadataSources:
            EmptyView()
        case .general:
            group {
                row(L10n.text("Language"), AppLanguage.current.title) {
                    if let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") {
                        Button(L10n.text("Change Language in macOS…")) { NSWorkspace.shared.open(settingsURL) }
                            .buttonStyle(PathsButtonStyle(scale: s))
                            .help(L10n.text("Choose the language for Crossbelt under Applications."))
                            .fixedSize()
                    }
                }
                switchRow(L10n.text("Launch at login"), isOn: Binding(
                    get: { launchAtLogin },
                    set: { on in
                        launchAtLogin = on
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }))
                switchRow(L10n.text("Open with two panes"), isOn: $startDual)
                switchRow(L10n.text("Show hidden files"), isOn: $showHidden)
                row(L10n.text("Drag and drop"), dragActionHint, last: true) {
                    SegmentedChoice(options: FilePaneDragAction.allCases.map(\.title), selection: $dragAction, scale: s)
                }
            }
            group(L10n.text("Updates")) {
                switchRow(L10n.text("Check for updates automatically"), isOn: Binding(
                    get: { app.updater.automaticallyChecksForUpdates },
                    set: { app.updater.setAutomaticChecks($0) }
                ))
                switchRow(L10n.text("Download and install updates automatically"), isOn: Binding(
                    get: { app.updater.automaticallyDownloadsUpdates },
                    set: { app.updater.setAutomaticDownloads($0) }
                ))
                .disabled(!app.updater.automaticallyChecksForUpdates)
                row(L10n.format("Installed: %@", UpdateChecker.installedVersionLabel), last: true) {
                    Button(L10n.text("Check for updates")) { app.updater.check() }
                        .buttonStyle(PathsButtonStyle(scale: s))
                        .disabled(!app.updater.canCheckForUpdates)
                }
            }
        case .appearance:
            group {
                row(L10n.text("Look")) { SegmentedChoice(options: [L10n.text("Light"), L10n.text("Dark"), L10n.text("Auto")], selection: $appearance, scale: s) }
                row(L10n.text("Accent colour")) { accentDots }
                row(L10n.text("Text size"), last: true) {
                    SegmentedChoice(options: Self.sizeNames, selection: Binding(
                        get: { UIScale.clampedIndex(textSize) },
                        set: { textSize = $0 }
                    ), scale: s)
                }
            }
            group(L10n.text("Folders")) {
                row(L10n.text("Style"), last: !themedFolders) {
                    HStack(spacing: 10) {
                        folderCard(L10n.text("Finder"), L10n.text("The Mac's own folder"), NSWorkspace.shared.icon(for: .folder), selected: !themedFolders) { themedFolders = false }
                        folderCard(L10n.text("Glass"), L10n.text("Crossbelt's themed folders"), ThemedFolderIcon.image(.plain, side: 44, glyph: false), selected: themedFolders) { themedFolders = true }
                    }
                }
                if themedFolders {
                    row(L10n.text("Folder colour"), last: true) {
                        colourDots(FolderTint.all.map { t in
                            (id: t.id, name: t.name, fill: t.id == "multi"
                                ? Self.rainbowSwatch
                                : AnyShapeStyle(Color(nsColor: t.light)))
                        }, selected: folderColor, size: 16 * s) { folderColor = $0 }
                    }
                }
            }
        case .rows:
            group {
                row(L10n.text("Row size")) { iconSlider(value: $listIconSize, range: 14...40, width: 220 * s) }
                switchRow(L10n.text("Alternating row colours"), isOn: $striped)
                viewOptionRow("foldersFirst")
                viewOptionRow("calculateAllFolderSizes")
                viewOptionRow("showExtensions")
                viewOptionRow("iconPreviews", last: true)
            }
            group(L10n.text("Dates")) {
                @Bindable var preferences = FileViewPreferences.shared
                let formats = FileListDateDisplay.DateFormat.allCases
                let example = preferences.dateFormat.string(for: Date())
                row(L10n.text("Date Format"), L10n.format("Example: %@", example)) {
                    SegmentedChoice(options: formats.map(\.title),
                                    selection: Binding(get: { preferences.dateFormat.rawValue },
                                                       set: { preferences.dateFormat = formats[$0] }),
                                    scale: s)
                }
                row(L10n.text("Time Format")) {
                    let formats = FileListDateDisplay.TimeFormat.allCases
                    SegmentedChoice(options: formats.map(\.title),
                                    selection: Binding(get: { preferences.timeFormat.rawValue },
                                                       set: { preferences.timeFormat = formats[$0] }),
                                    scale: s)
                }
                switchRow(L10n.text("Show time with every date"), isOn: $preferences.showTimeWithEveryDate)
                switchRow(L10n.text("Use Today and Yesterday"), isOn: $preferences.useRelativeDates, last: true)
            }
            group(L10n.text("File names")) {
                row(L10n.text("Shorten long names"), last: true) {
                    let preferences = FileViewPreferences.shared
                    SegmentedChoice(options: [L10n.text("At the end"), L10n.text("In the middle")],
                                    selection: Binding(get: { preferences.truncateNamesInMiddle ? 1 : 0 },
                                                       set: { preferences.truncateNamesInMiddle = $0 == 1 }),
                                    scale: s)
                }
            }
        case .window:
            group {
                switchRow(L10n.text("Show item count and free space"), isOn: $statusBar)
                switchRow(L10n.text("Show sidebar"), isOn: $showSidebar)
                switchRow(L10n.text("Show info panel"), isOn: $am.showInfo, last: true)
            }
            group(L10n.text("Sidebar sections")) {
                let items: [(id: String, title: String)] = [
                    ("Favorites", L10n.text("Favorites")), ("Folders", L10n.text("Folders")),
                    ("Cloud", L10n.text("Cloud Storage")), ("Disks", L10n.text("Disks")),
                    ("Network", L10n.text("Network")), ("Connections", L10n.text("Connections")), ("Searches", L10n.text("Searches")), ("Tags", L10n.text("Tags"))]
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    switchRow(item.title, isOn: item.id == "Folders" ? $showFolderTree : Binding(
                        get: { !hiddenSections.split(separator: ",").map(String.init).contains(item.id) },
                        set: { on in
                            var set = Set(hiddenSections.split(separator: ",").map(String.init))
                            if on { set.remove(item.id) } else { set.insert(item.id) }
                            hiddenSections = set.sorted().joined(separator: ",")
                        }), last: index == items.count - 1)
                }
            }
            group(L10n.text("Toolbar")) {
                row(L10n.text("Customize toolbar")) {
                    let command = CommandCatalog["customizeToolbar"]
                    Button(command.title) {
                        dismiss()
                        DispatchQueue.main.async { command.perform(in: CommandContext(app: app)) }
                    }
                    .buttonStyle(PathsButtonStyle(scale: s))
                }
                switchRow(L10n.text("Show labels"), isOn: $tb.showLabels, last: true)
            }
        case .sorting:
            sortingContent
        case .folderAccess:
            FolderAccessBox(scale: s)
        case .ai:
            group {
                row(L10n.text("Provider"), last: true) {
                    // Shown as Off, Local, Other. Stored as 0, 2, 1.
                    SegmentedChoice(options: [L10n.text("Off"), L10n.text("Local"), L10n.text("Other")],
                                    selection: Binding(
                                        get: { [0: 0, 2: 1, 1: 2][aiProvider] ?? 0 },
                                        set: { aiProvider = [0, 2, 1][$0] }),
                                    scale: s)
                }
            }
            group(L10n.text("Local")) {
                row(L10n.text("Address")) {
                    TextField(L10n.text("Address"), text: $aiLocalAddress)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220 * s)
                }
                row(L10n.text("Model")) {
                    if localModels.isEmpty {
                        TextField(L10n.text("Model"), text: $aiLocalModel)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 220 * s)
                    } else {
                        Picker("", selection: $aiLocalModel) {
                            ForEach(localModels, id: \.self) { Text($0).tag($0) }
                        }
                        .neutralMenuStyle()
                        .labelsHidden()
                        .fixedSize()
                        .frame(width: 220 * s, alignment: .trailing)
                    }
                }
                row(localStatus.isEmpty ? L10n.text("Look for installed models") : localStatus, last: true) {
                    Button(L10n.text("Find models")) {
                        Task {
                            let result = await AIStore.localModels(address: aiLocalAddress)
                            localModels = result.models
                            localStatus = result.message
                            if aiLocalModel.isEmpty || !result.models.contains(aiLocalModel) { aiLocalModel = result.models.first ?? aiLocalModel }
                        }
                    }
                    .buttonStyle(PathsButtonStyle(scale: s))
                }
            }
            .opacity(aiProvider == AIProvider.other.rawValue ? 0.55 : 1)
            group(L10n.text("Other")) {
                row(L10n.text("Address"), L10n.text("OpenAI, Gemini, Mistral, Groq, OpenRouter or any OpenAI-compatible service")) {
                    TextField("https://api.openai.com/v1", text: $aiOtherURL)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220 * s)
                }
                row(L10n.text("API key"), L10n.text("Stored in the Keychain on this Mac")) {
                    SecureField(L10n.text("Key"), text: $apiKeyText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220 * s)
                        .onSubmit { AIStore.setAPIKey(apiKeyText) }
                }
                row(L10n.text("Model")) {
                    TextField(L10n.text("Model"), text: $aiOtherModel)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220 * s)
                }
                row(otherStatus.isEmpty ? L10n.text("Check the address, key and model") : otherStatus, last: true) {
                    HStack(spacing: 8) {
                        if testing { ProgressView().controlSize(.small) }
                        Button(L10n.text("Test connection")) {
                            AIStore.setAPIKey(apiKeyText)
                            testing = true
                            Task {
                                otherStatus = await AIStore.testOther(base: aiOtherURL, model: aiOtherModel)
                                testing = false
                            }
                        }
                        .buttonStyle(PathsButtonStyle(scale: s))
                        .disabled(testing)
                    }
                }
            }
            .opacity(aiProvider == AIProvider.local.rawValue ? 0.55 : 1)
            group(L10n.text("Privacy")) {
                row(L10n.text("What the model receives"),
                    L10n.text("The model receives your search query and the current date. Crossbelt applies the returned filters to your files."), last: true) {
                    EmptyView()
                }
            }
        case .about:
            group {
                row(aboutLine) { EmptyView() }
                row(CrossbeltApp.upstreamCredit, link: CrossbeltApp.upstreamRepository) { EmptyView() }
                row("anteo.github.io/crossbelt") {
                    Link(L10n.text("Open"), destination: URL(string: "https://anteo.github.io/crossbelt/")!)
                }
                row("github.com/\(UpdateChecker.repo)") {
                    Link(L10n.text("Open"), destination: URL(string: "https://github.com/\(UpdateChecker.repo)")!)
                }
                row(L10n.text("Release notes"), last: true) {
                    Link(L10n.text("Open"), destination: URL(string: "https://github.com/\(UpdateChecker.repo)/releases")!)
                }
            }
        }
    }

    var body: some View {
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        let visibleHeight = screen?.visibleFrame.height ?? 800
        let preferredHeight = min(max(500, visibleHeight * 0.75), 720) * s
        let maxHeight = min(preferredHeight, visibleHeight - 90)
        HStack(spacing: 0) {
            sidebar
            VStack(alignment: .leading, spacing: 16 * s) {
                Text(page.title).font(.system(size: 22 * s, weight: .semibold))
                if page == .shortcuts {
                    ShortcutEditor(app: app)
                } else if page == .contextMenu {
                    ContextMenuSettings(store: app.active.externalTools, scale: s)
                } else if page == .externalTools {
                    ExternalToolsSettings(toolbar: app.toolbarModel, scale: s)
                } else if page == .metadataSources {
                    MetadataSourcesSettings(scale: s, directory: app.active.fileDirectory.flatMap {
                        app.active.fileSystems.nativeURL(at: $0)
                    })
                } else {
                    SettingsPageScrollView {
                        VStack(alignment: .leading, spacing: 22 * s) { pageContent }
                    }
                }
            }
            .padding(26)
            .frame(width: 544 * s)
        }
        .frame(maxHeight: maxHeight)
        .font(.system(size: 13 * s))
        .background {
            if page != .externalTools && page != .metadataSources {
                Button("") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0)
            }
        }
        .onAppear { apiKeyText = AIStore.apiKey() }
        .onChange(of: app.settingsPage, initial: true) { _, requested in
            guard let requested else { return }
            page = requested
            app.settingsPage = nil
        }
        .onChange(of: showHidden) { _, v in app.setHidden(v) }
        .onChange(of: app.toolbarModel.showLabels) { _, _ in app.toolbarModel.save() }
    }
}

struct SettingsPageScrollView<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView(.vertical) {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 4)
        }
        .settingsPageScrollMargins()
    }
}

extension View {
    func settingsPageScrollMargins() -> some View {
        // Put the scroller in the panel's existing trailing padding.
        contentMargins(.trailing, SettingsSheet.scrollIndicatorSpace, for: .scrollContent)
            .padding(.trailing, -SettingsSheet.scrollIndicatorSpace)
    }
}

/// Slider in the Finder look: grey track, accent colour left of the knob, round white knob, no tick marks.
struct IconSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let scale: CGFloat
    var step: Double = 1
    var trackThickness: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            let knob = 18 * scale
            let travel = max(geo.size.width - knob, 1)
            let fraction = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            let x = CGFloat(min(max(fraction, 0), 1)) * travel
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12)).frame(height: trackThickness * scale)
                Capsule().fill(Color.crossbelt).frame(width: x + knob / 2, height: trackThickness * scale)
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .frame(width: knob, height: knob)
                    .offset(x: x)
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { g in
                    let f = min(max((g.location.x - knob / 2) / travel, 0), 1)
                    let offset = Double(f) * (range.upperBound - range.lowerBound)
                    value = min(range.upperBound, range.lowerBound + (offset / step).rounded() * step)
                }
            )
        }
        .frame(height: 22 * scale)
        .accessibilityElement()
        .accessibilityValue("\(Int(value.rounded()))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(value + max(2, step), range.upperBound)
            case .decrement: value = max(value - max(2, step), range.lowerBound)
            @unknown default: break
            }
        }
    }
}

/// Round switch from the mockup: a pill track and a plain white knob.
private struct PillSwitchStyle: ToggleStyle {
    let scale: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule().fill(configuration.isOn ? Color.crossbelt : Color.primary.opacity(0.15))
                Circle()
                    .fill(Color.white)
                    .frame(width: 16 * scale, height: 16 * scale)
                    .shadow(color: .black.opacity(0.3), radius: 1, y: 0.5)
                    .padding(2 * scale)
            }
            .frame(width: 36 * scale, height: 20 * scale)
            .animation(.easeInOut(duration: 0.15), value: configuration.isOn)
        }
        .buttonStyle(.plain)
    }
}
