import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General", shortcuts = "Shortcuts", appearance = "Appearance", rows = "Rows", window = "Window", sorting = "Sorting", folderAccess = "Folder Access", ai = "AI Search", about = "About"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .shortcuts: "command"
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

    @AppStorage("appearance") private var appearance = 0
    @AppStorage("textSize") private var textSize = 1
    @AppStorage("listIconSize") private var listIconSize = 17.0
    @AppStorage("themedFolders") private var themedFolders = false
    @AppStorage("folderColor") private var folderColor = "multi"
    @AppStorage("striped") private var striped = true
    @AppStorage("statusBar") private var statusBar = true
    @AppStorage("startDual") private var startDual = true
    @AppStorage("showSidebar") private var showSidebar = true
    @AppStorage("hiddenSidebarSections") private var hiddenSections = ""
    @AppStorage("showHidden") private var showHidden = false
    @AppStorage("autoUpdate") private var autoUpdate = true
    @AppStorage("networkSearch") private var networkSearch = true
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
    @AppStorage("aiSendContents") private var aiSendContents = false
    @State private var apiKeyText = ""
    @State private var otherStatus = ""
    @State private var localStatus = ""
    @State private var localModels: [String] = []
    @State private var testing = false

    static let accents: [(name: String, color: Color)] = [
        ("Blue", .blue), ("Purple", .purple), ("Pink", Color(red: 1.0, green: 0.16, blue: 0.67)),
        ("Red", .red), ("Orange", .orange), ("Green", .green), ("Graphite", .gray),
    ]
    private static let rainbowSwatch = AnyShapeStyle(
        AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .pink, .red], center: .center)
    )
    static let sizeNames = ["S", "M", "L", "XL", "Turbo"]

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

    private func row<Trailing: View>(_ title: String, _ subtitle: String? = nil, last: Bool = false, @ViewBuilder trailing: () -> Trailing) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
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
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url.path
    }

    @ViewBuilder private var sortingContent: some View {
        group {
            row("Sort files into folders automatically", "Sorts the files in the folders below, now and as new ones arrive.") {
                Toggle("", isOn: Binding(
                    get: { sortDownloads },
                    set: { on in
                        sortDownloads = on
                        app.downloadSorter.setEnabled(on)
                    })).labelsHidden().toggleStyle(PillSwitchStyle(scale: s))
            }
            sortSection("Folders") {
                VStack(spacing: 0) {
                    ForEach(sortFolders, id: \.self) { path in
                        HStack(spacing: 10) {
                            Image(systemName: "folder.fill").foregroundStyle(Color.filetor)
                            Text((path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 8)
                            Button {
                                sortFolders.removeAll { $0 == path }
                                saveSortFolders()
                            } label: { Image(systemName: "xmark").foregroundStyle(.secondary) }
                                .buttonStyle(.plain)
                                .help("Remove this folder")
                        }
                        .padding(.vertical, 5 * s)
                    }
                }
                HStack(spacing: 12) {
                    Text("Folders on a disk that is not connected wait until it is back.")
                        .font(.system(size: 11 * s)).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Add Folder…") {
                        guard let path = chooseFolder(), !sortFolders.contains(path) else { return }
                        sortFolders.append(path)
                        saveSortFolders()
                        if sortDownloads { app.downloadSorter.rescan() }
                    }
                    .buttonStyle(PathsButtonStyle(scale: s))
                    .fixedSize()
                }
            }
            sortSection("Rules") {
                if !sortRules.isEmpty {
                    HStack(spacing: 8) {
                        Text("Match").frame(width: 124 * s, alignment: .leading)
                        Text("Value").frame(width: 104 * s, alignment: .leading)
                        Text("Move to").frame(maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(width: 14 * s, height: 1)
                    }
                    .font(.system(size: 11 * s))
                    .foregroundStyle(.secondary)
                }
                ForEach($sortRules) { $rule in
                    HStack(spacing: 8) {
                        Picker("", selection: $rule.kind) {
                            Text("Extension").tag(SortRule.Kind.ext)
                            Text("Name contains").tag(SortRule.Kind.name)
                        }
                        .labelsHidden()
                        .frame(width: 124 * s)
                        TextField(rule.kind == .ext ? "psd, ai" : "invoice", text: $rule.value)
                            .textFieldStyle(PathsTextFieldStyle(scale: s))
                            .frame(width: 104 * s)
                        HStack(spacing: 6) {
                            TextField("Folder name or path", text: $rule.folder)
                                .textFieldStyle(.plain)
                            Button {
                                if let path = chooseFolder() { rule.folder = (path as NSString).abbreviatingWithTildeInPath }
                            } label: { Image(systemName: "folder").foregroundStyle(.secondary) }
                                .buttonStyle(.plain)
                                .help("Choose a folder")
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
                            .help("Remove this rule")
                    }
                }
                HStack(spacing: 12) {
                    Text(sortRules.isEmpty ? "No rules yet. Files go into the folders by type." : "Checked first, top to bottom.")
                        .font(.system(size: 11 * s)).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Add Rule") { sortRules.append(SortRule()) }
                        .buttonStyle(PathsButtonStyle(scale: s))
                        .fixedSize()
                }
            }
            sortSection("Everything else goes by type", last: true) {
                Text("Images, Documents, Archives, Installers, Video, Audio, 3D Models, Fonts, Design, Scripts")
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
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
    }

    /// Slider with Smaller and Bigger under its ends, like the icon size slider in Finder.
    private func iconSlider(value: Binding<Double>, range: ClosedRange<Double>, width: CGFloat) -> some View {
        VStack(spacing: -5 * s) {
            IconSlider(value: value, range: range, scale: s)
            HStack {
                Text("Smaller")
                Spacer(minLength: 0)
                Text("Bigger")
            }
            .font(.system(size: 10 * s))
            .foregroundStyle(.secondary)
        }
        .frame(width: width)
    }

    private var aboutLine: String {
        let copyright = Bundle.main.infoDictionary?["NSHumanReadableCopyright"] as? String ?? ""
        return "Filetor+ \(app.updater.installed)" + (copyright.isEmpty ? "" : " · \(copyright)")
    }

    // MARK: Pages

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                Button { dismiss() } label: {
                    Circle().fill(Color(red: 0.93, green: 0.42, blue: 0.37)).frame(width: 14, height: 14)
                }
                .buttonStyle(.plain)
                .help("Close")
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
                            .foregroundStyle(on ? Color.white : Color.filetor)
                            .frame(width: 20)
                        Text(p.rawValue).foregroundStyle(on ? Color.white : Color.primary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30 * s)
                    .background(RoundedRectangle(cornerRadius: 8).fill(on ? Color.filetor : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: 200 * s)
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.05))
    }

    private func colourDots(_ items: [(id: String, name: String, fill: AnyShapeStyle)], selected: String, size: CGFloat, pick: @escaping (String) -> Void) -> some View {
        HStack(spacing: 8) {
            ForEach(items, id: \.id) { item in
                Button { pick(item.id) } label: {
                    Circle().fill(item.fill)
                        .frame(width: size, height: size)
                        .padding(2)
                        .overlay(Circle().stroke(Color.primary.opacity(selected == item.id ? 0.9 : 0), lineWidth: 2))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.name)
                .help(item.name)
            }
        }
    }

    @ViewBuilder private var pageContent: some View {
        @Bindable var tb = app.toolbarModel
        @Bindable var am = app
        switch page {
        case .shortcuts:
            EmptyView()
        case .general:
            group {
                switchRow("Launch at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { on in
                        launchAtLogin = on
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }))
                switchRow("Open with two panes", isOn: $startDual)
                switchRow("Show hidden files", isOn: $showHidden, last: true)
            }
            group("Updates") {
                switchRow("Check for updates automatically", isOn: $autoUpdate)
                row(app.updater.checking ? "Checking…" : app.updater.message, "Installed: \(app.updater.installed)", last: true) {
                    HStack(spacing: 8) {
                        if app.updater.checking { ProgressView().controlSize(.small) }
                        Button("Check for updates") { Task { await app.updater.check() } }
                            .buttonStyle(PathsButtonStyle(scale: s))
                            .disabled(app.updater.checking)
                        if case .available(_, let url) = app.updater.state {
                            Button("Download") { NSWorkspace.shared.open(url) }
                                .buttonStyle(PathsButtonStyle(scale: s, prominent: true))
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
            group("Network") {
                switchRow("Search the local network for servers",
                          subtitle: "Lists file servers in your network under Shared and in Network. Nothing is sent out of your network.",
                          isOn: Binding(
                            get: { networkSearch },
                            set: { on in
                                networkSearch = on
                                app.network.setEnabled(on)
                            }),
                          last: true)
            }
        case .appearance:
            group {
                row("Look") { SegmentedChoice(options: ["Light", "Dark", "Auto"], selection: $appearance, scale: s) }
                row("Accent colour") {
                    let accent = AccentStore.shared
                    let colors = Self.accents.enumerated().map { index, color in
                        (id: String(index), name: color.name, fill: AnyShapeStyle(color.color))
                    }
                    colourDots([(String(AccentStore.system), "System accent colour", Self.rainbowSwatch)] + colors,
                               selected: String(accent.index), size: 20 * s) { id in
                        if let i = Int(id) { accent.index = i }
                    }
                }
                row("Text size", last: true) { SegmentedChoice(options: Self.sizeNames, selection: $textSize, scale: s) }
            }
            group("Folders") {
                row("Style", last: !themedFolders) {
                    HStack(spacing: 10) {
                        folderCard("Finder", "The Mac's own folder", NSWorkspace.shared.icon(for: .folder), selected: !themedFolders) { themedFolders = false }
                        folderCard("Glass", "Filetor+'s themed folders", ThemedFolderIcon.image(.plain, side: 44, glyph: false), selected: themedFolders) { themedFolders = true }
                    }
                }
                if themedFolders {
                    row("Folder colour", last: true) {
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
                row("Row size") { iconSlider(value: $listIconSize, range: 14...40, width: 220 * s) }
                switchRow("Alternating row colours", isOn: $striped)
                viewOptionRow("foldersFirst")
                viewOptionRow("calculateAllFolderSizes")
                viewOptionRow("showExtensions")
                viewOptionRow("iconPreviews", last: true)
            }
        case .window:
            group {
                switchRow("Show item count and free space", isOn: $statusBar)
                switchRow("Show sidebar", isOn: $showSidebar)
                switchRow("Show info panel", isOn: $am.showInfo, last: true)
            }
            group("Sidebar sections") {
                let items: [(id: String, title: String)] = [
                    ("Favorites", "Favorites"), ("Cloud", "Cloud Storage"), ("Disks", "Disks"),
                    ("Network", "Network"), ("Connections", "Connections"), ("Searches", "Searches"), ("Tags", "Tags")]
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    switchRow(item.title, isOn: Binding(
                        get: { !hiddenSections.split(separator: ",").map(String.init).contains(item.id) },
                        set: { on in
                            var set = Set(hiddenSections.split(separator: ",").map(String.init))
                            if on { set.remove(item.id) } else { set.insert(item.id) }
                            hiddenSections = set.sorted().joined(separator: ",")
                        }), last: index == items.count - 1)
                }
            }
            group("Toolbar") {
                row("Customize toolbar") {
                    let command = CommandCatalog["customizeToolbar"]
                    Button(command.title) {
                        dismiss()
                        DispatchQueue.main.async { command.perform(in: CommandContext(app: app)) }
                    }
                    .buttonStyle(PathsButtonStyle(scale: s))
                }
                switchRow("Show labels", isOn: $tb.showLabels, last: true)
            }
        case .sorting:
            sortingContent
        case .folderAccess:
            FolderAccessBox(scale: s)
        case .ai:
            group {
                row("Provider", last: true) {
                    // Shown as Off, Local, Other. Stored as 0, 2, 1.
                    SegmentedChoice(options: ["Off", "Local", "Other"],
                                    selection: Binding(
                                        get: { [0: 0, 2: 1, 1: 2][aiProvider] ?? 0 },
                                        set: { aiProvider = [0, 2, 1][$0] }),
                                    scale: s)
                }
            }
            group("Local") {
                row("Address") {
                    TextField("Address", text: $aiLocalAddress)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220 * s)
                }
                row("Model") {
                    if localModels.isEmpty {
                        TextField("Model", text: $aiLocalModel)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 220 * s)
                    } else {
                        Picker("", selection: $aiLocalModel) {
                            ForEach(localModels, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .frame(width: 220 * s, alignment: .trailing)
                    }
                }
                row(localStatus.isEmpty ? "Look for installed models" : localStatus, last: true) {
                    Button("Find models") {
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
            group("Other") {
                row("Address", "OpenAI, Gemini, Mistral, Groq, OpenRouter or any OpenAI-compatible service") {
                    TextField("https://api.openai.com/v1", text: $aiOtherURL)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220 * s)
                }
                row("API key", "Stored in the Keychain on this Mac") {
                    SecureField("Key", text: $apiKeyText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220 * s)
                        .onSubmit { AIStore.setAPIKey(apiKeyText) }
                }
                row("Model") {
                    TextField("Model", text: $aiOtherModel)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220 * s)
                }
                row(otherStatus.isEmpty ? "Check the address, key and model" : otherStatus, last: true) {
                    HStack(spacing: 8) {
                        if testing { ProgressView().controlSize(.small) }
                        Button("Test connection") {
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
            group("Privacy") {
                switchRow("Send file contents", subtitle: "Off: only names, dates, sizes and kinds are sent", isOn: $aiSendContents, last: true)
            }
            Text("Nothing is changed without your confirmation. With Local, nothing leaves this Mac.")
                .font(.system(size: 12 * s))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
        case .about:
            group {
                row(aboutLine) { EmptyView() }
                row(FiletorApp.forkCredit) { EmptyView() }
                row("github.com/\(UpdateChecker.repo)") {
                    Link("Open", destination: URL(string: "https://github.com/\(UpdateChecker.repo)")!)
                }
                row("Release notes", last: true) {
                    Link("Open", destination: URL(string: "https://github.com/\(UpdateChecker.repo)/releases")!)
                }
            }
        }
    }

    var body: some View {
        let maxHeight = (NSScreen.main?.visibleFrame.height ?? 800) - 90
        HStack(spacing: 0) {
            sidebar
            VStack(alignment: .leading, spacing: 16 * s) {
                Text(page.rawValue).font(.system(size: 22 * s, weight: .semibold))
                if page == .shortcuts {
                    ShortcutEditor(app: app)
                } else {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 22 * s) { pageContent }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 4)
                    }
                }
            }
            .padding(26)
            .frame(width: 520 * s)
        }
        .frame(height: min(500 * s, maxHeight))
        .font(.system(size: 13 * s))
        .background { Button("") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0) }
        .onAppear {
            apiKeyText = AIStore.apiKey()
            if let requested = app.settingsPage {
                page = requested
                app.settingsPage = nil
            }
        }
        .onChange(of: showHidden) { _, v in app.setHidden(v) }
        .onChange(of: app.toolbarModel.showLabels) { _, _ in app.toolbarModel.save() }
    }
}

/// Slider in the Finder look: grey track, accent colour left of the knob, round white knob, no tick marks.
private struct IconSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let scale: CGFloat

    var body: some View {
        GeometryReader { geo in
            let knob = 18 * scale
            let travel = max(geo.size.width - knob, 1)
            let fraction = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            let x = CGFloat(min(max(fraction, 0), 1)) * travel
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12)).frame(height: 4 * scale)
                Capsule().fill(Color.filetor).frame(width: x + knob / 2, height: 4 * scale)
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
                    value = (range.lowerBound + Double(f) * (range.upperBound - range.lowerBound)).rounded()
                }
            )
        }
        .frame(height: 22 * scale)
        .accessibilityElement()
        .accessibilityValue("\(Int(value.rounded()))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(value + 2, range.upperBound)
            case .decrement: value = max(value - 2, range.lowerBound)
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
                Capsule().fill(configuration.isOn ? Color.filetor : Color.primary.opacity(0.15))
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
