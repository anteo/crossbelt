import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    let app: AppModel
    @AppStorage("appearance") private var appearance = 2
    @AppStorage("showSidebar") private var showSidebar = true
    @AppStorage("textSize") private var textSize = 1

    /// Sets the appearance on the whole app. `preferredColorScheme(nil)` does not reset the window after Light or Dark was chosen.
    private static func applyAppearance(_ value: Int) {
        NSApp.appearance = value == 0 ? NSAppearance(named: .aqua) : (value == 1 ? NSAppearance(named: .darkAqua) : nil)
    }

    private var windowShortcutAliases: some View {
        let context = CommandContext(app: app)
        let commands = CommandCatalog.all + CommandCatalog.dynamicGroups(in: app).flatMap(\.commands)
        return ForEach(commands) { command in
            ForEach(command.extraWindowShortcuts, id: \.text) { binding in
                Button(command.title) { command.perform(in: command.shortcutContext(.focused(app))) }
                    .keyboardShortcut(binding.keyboardShortcut)
                    .disabled((app.showSettings && !command.worksInSettings)
                              || !command.canRun(in: command.shortcutContext(context)))
            }
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    var body: some View {
        @Bindable var model = app
        let pane = app.active

        NavigationSplitView(columnVisibility: $model.sidebarVisibility) {
            SidebarView(app: app)
                .navigationSplitViewColumnWidth(min: 160, ideal: 200 * UIScale.value(textSize), max: 420)
                .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 34) }
        } detail: {
            VStack(spacing: 0) {
                CustomToolbar(app: app)
                Divider()
                HStack(spacing: 0) {
                    DualPaneView(app: app)
                    if app.showInfo, PaneCommandRequirement.localDirectory.allows(app) {
                        Divider()
                        InfoPanel(app: app)
                    }
                }
            }
            .ignoresSafeArea(.container, edges: .top)
            .onDrop(of: [.text], delegate: RemoveFavoriteDropDelegate(app: app))
        }
        .overlay(alignment: .bottom) {
            if app.showShortcuts {
                ShortcutsPanel(app: app).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(app.showShortcuts ? .easeOut(duration: 0.16) : .easeIn(duration: 0.10), value: app.showShortcuts)
        .overlay(alignment: .bottom) {
            ActionsHint(app: app).padding(.bottom, 52)
        }
        .overlay(alignment: .bottom) {
            if let text = app.sortNotice {
                HStack(spacing: 12) {
                    Text(text)
                    if app.sortUndo != nil {
                        Button(L10n.text("Undo")) {
                            if let error = app.sortUndo?() { app.alert = error }
                            app.sortUndo = nil
                            withAnimation { app.sortNotice = nil }
                            app.refresh()
                        }
                        .buttonStyle(.plain)
                        .fontWeight(.semibold)
                    }
                    Button { withAnimation { app.sortNotice = nil } } label: { Text("✕") }
                        .buttonStyle(.plain)
                        .opacity(0.6)
                }
                .font(.system(size: 14 * UIScale.value(textSize)))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(height: 40 * UIScale.value(textSize))
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.11)))
                .shadow(color: .black.opacity(0.28), radius: 15, y: 10)
                .padding(.bottom, 52)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .overlay {
            ZStack {
                if app.showPalette { CommandPalette(app: app).transition(.opacity) }
                if app.showGoTo { GoToFolderPopup(app: app).id(app.goToSession).transition(.opacity) }
                if app.showQuickSelect { QuickSelectPopup(app: app, pane: pane).transition(.opacity) }
            }
            .animation(app.showPalette ? .easeOut(duration: 0.16) : .easeIn(duration: 0.10), value: app.showPalette)
            .animation(app.showGoTo ? .easeOut(duration: 0.16) : .easeIn(duration: 0.10), value: app.showGoTo)
            .animation(app.showQuickSelect ? .easeOut(duration: 0.16) : .easeIn(duration: 0.10), value: app.showQuickSelect)
        }
        .onAppear {
            Self.applyAppearance(appearance)
            FolderAccess.askOnFirstLaunch(app)
        }
        .onChange(of: appearance) { _, v in Self.applyAppearance(v) }
        .onChange(of: FileViewPreferences.shared.calculateAllFolderSizes) { _, _ in app.reloadPanes() }
        .onChange(of: app.renameRequest(in: pane)?.id) { _, _ in app.discardInactiveRename() }
        .onChange(of: app.transfers.detailJobs.isEmpty) { _, empty in if empty { app.closeAutomaticTransfers() } }
        .navigationTitle(pane.title)
        .toolbar(removing: .sidebarToggle)
        .background(NativeToolbarRemover(trigger: "\(app.sidebarVisibility)"))
        .background(DropStackWindowHost(app: app, isOpen: app.dropStackOpen))
        .background(TransfersWindowHost(app: app, isOpen: app.showTransfers))
        .background { windowShortcutAliases }
        .sheet(item: Binding<FileOperationPrompt?>(
            get: {
                if let prompt = app.transfers.archivePasswords.pending { return .archivePassword(prompt) }
                if let failure = app.undoFailure { return .history(failure.attemptID) }
                if let request = app.transfers.pending { return .transfer(request) }
                if let job = app.transfers.pendingFailureJobs.first { return .transferFailures(job.id) }
                return nil
            },
            set: { _ in }
        )) { prompt in
            switch prompt {
            case .archivePassword(let prompt):
                ArchivePasswordSheet(prompt: prompt, prompts: app.transfers.archivePasswords)
                    .id(prompt.id)
            case .transfer(let request): ConflictSheet(request: request, manager: app.transfers)
            case .transferFailures: TransferFailureSheet(manager: app.transfers)
            case .history: UndoFailureSheet(app: app)
            }
        }
        .sheet(item: $model.connectionSheet) { request in
            ConnectSheet(app: app, request: request)
        }
        .sheet(isPresented: $model.showWhatsNew) {
            WhatsNewView(version: UpdateChecker.installedVersionLabel)
        }
        .onDisappear {
            app.transfers.archivePasswords.cancel()
            app.releaseRemoteConnections()
        }
        .task { await app.restoreSession() }
        .task {
            app.downloadSorter.onMoved = { text, undo in
                app.sortUndo = undo
                withAnimation { app.sortNotice = text }
                Task {
                    try? await Task.sleep(for: .seconds(10))
                    if app.sortNotice == text { withAnimation { app.sortNotice = nil } }
                }
                app.refresh()
            }
            app.downloadSorter.onNote = { text in
                app.sortUndo = nil
                withAnimation { app.sortNotice = text }
                Task {
                    try? await Task.sleep(for: .seconds(10))
                    if app.sortNotice == text { withAnimation { app.sortNotice = nil } }
                }
            }
            app.downloadSorter.start()
        }
        .modifier(ToolPanels(app: app))
        .floatingPanel(isPresented: $model.showSettings, inset: 12) {
            SettingsSheet(app: app)
        }
        .floatingPanel(isPresented: $model.showFolderAccess) {
            FolderAccessPrompt()
        }
        .floatingPanel(isPresented: Binding(get: { model.duplicateSearch != nil }, set: { if !$0 { model.duplicateSearch = nil } })) {
            if let search = model.duplicateSearch { DuplicateSearchPanel(app: app, search: search) }
        }
        .floatingPanel(isPresented: Binding(get: { model.spacePreview != nil }, set: { if !$0 { model.spacePreview = nil } })) {
            if let url = model.spacePreview { SpacePreviewPanel(app: app, url: url).id(url) }
        }
        .floatingPanel(isPresented: Binding(get: { model.sync != nil }, set: { if !$0 { model.sync = nil } })) {
            SyncPanel(app: app)
        }
        .floatingPanel(isPresented: $model.showCustomize, inset: 12) {
            CustomizeSheet(app: app)
        }
        .modifier(AppDialogs(app: app))
        .onChange(of: showSidebar) { _, v in app.sidebarVisibility = v ? .all : .detailOnly }
        .onChange(of: app.sidebarVisibility) { _, v in showSidebar = (v != .detailOnly) }
        .onChange(of: app.isGalleryExpanded) { _, expanded in
            if !expanded { app.endInactiveGalleryExpansion() }
        }
    }
}

struct PaneContainer: View {
    let app: AppModel
    let index: Int
    let showsTabStrip: Bool

    var body: some View {
        let group = app.groups[index]
        let pane = group.current
        VStack(alignment: .leading, spacing: 0) {
            if showsTabStrip { TabStrip(app: app, group: group) }
            FileListView(
                pane: pane,
                app: app,
                isActive: app.dual && app.activeIndex == index,
                isBesideSidebar: (!app.dual || index == 0) && app.sidebarVisibility != .detailOnly
            )
            .id(pane.id)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { app.activate(pane) })
    }
}

struct TabStrip: View {
    let app: AppModel
    let group: PaneGroup
    @AppStorage("textSize") private var textSize = 1

    private var scale: CGFloat { UIScale.value(textSize) }

    var body: some View {
        let padding = 8 * scale
        let spacing = 4 * scale
        let buttonWidth = 28 * scale
        GeometryReader { geometry in
            let count = CGFloat(group.tabs.count)
            let gaps = (count - 1) * spacing
            let available = max(0, geometry.size.width - 2 * padding - spacing - buttonWidth)
            let width = min(max((available - gaps) / count, 108 * scale), 220 * scale)
            HStack(spacing: spacing) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: spacing) {
                            ForEach(group.tabs) { tab in
                                PaneTab(app: app, group: group, tab: tab, scale: scale)
                                    .frame(width: width)
                                    .id(tab.id)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: group.current.id, initial: true) { _, id in proxy.scrollTo(id) }
                }
                .frame(width: min(available, count * width + gaps))

                let newTab = CommandCatalog["newTab"]
                Button {
                    newTab.perform(in: CommandContext(app: app, sourcePane: group.current))
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12 * scale, weight: .medium))
                        .frame(width: buttonWidth, height: 27 * scale)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(newTab.title)
                .accessibilityLabel(newTab.title)
            }
            .padding(.horizontal, padding)
        }
        .frame(height: 27 * scale)
        .padding(.vertical, 4 * scale)
        .background(.bar)
    }
}

private nonisolated struct PaneTabDrag: Codable, Transferable {
    let id: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "com.anteo.crossbelt.pane-tab", conformingTo: .data))
            .visibility(.ownProcess)
    }
}

private struct PaneTab: View {
    let app: AppModel
    let group: PaneGroup
    let tab: PaneModel
    let scale: CGFloat
    @State private var hovered = false
    @State private var dropTargeted = false

    private var selected: Bool { group.current === tab }
    private var canClose: Bool { group.tabs.count > 1 }
    private var closeCommand: AppCommand { CommandCatalog["closeTab"] }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 5 * scale) }

    var body: some View {
        Button(action: select) {
            HStack(spacing: 6 * scale) {
                Image(systemName: tab.isFolderLocation ? "folder" : "globe")
                    .accessibilityHidden(true)
                Text(tab.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .fontWeight(selected ? .semibold : .regular)
            }
            .font(.system(size: 12 * scale))
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .padding(.leading, 8 * scale)
            .padding(.trailing, (canClose ? 28 : 8) * scale)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityActions {
            if canClose { Button(closeCommand.title, action: close) }
        }
        .background(selected ? Color.crossbelt.opacity(0.12) : Color.primary.opacity(hovered ? 0.09 : 0.05), in: shape)
        .overlay {
            shape.strokeBorder(Color.crossbelt.opacity(dropTargeted ? 1 : 0), lineWidth: 1.5)
                .allowsHitTesting(false)
        }
        .help(tab.title)
        .draggable(PaneTabDrag(id: tab.id))
        .overlay(alignment: .trailing) {
            if hovered && canClose {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9 * scale, weight: .semibold))
                        .frame(width: 22 * scale, height: 23 * scale)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(closeCommand.title)
                .accessibilityHidden(true)
                .padding(.trailing, 3 * scale)
            }
        }
        .onHover { hovered = $0 }
        .dropDestination(for: PaneTabDrag.self) { tabs, _ in
            guard let source = tabs.first else { return false }
            return withAnimation(.easeInOut(duration: 0.18)) { group.moveTab(source.id, onto: tab.id) }
        } isTargeted: {
            dropTargeted = $0
        }
    }

    private func select() {
        if CommandCatalog["selectTab"].perform(in: CommandContext(app: app, sourcePane: group.current, tab: tab)) {
            app.focusContent(of: tab)
        }
    }

    private func close() {
        closeCommand.perform(in: CommandContext(app: app, sourcePane: group.current, tab: tab))
    }
}

struct DualPaneView: View {
    let app: AppModel
    @State private var ratio: CGFloat = 0.5
    @State private var requestedInitialFocus = false

    private let handleWidth: CGFloat = 7
    private let minPaneWidth: CGFloat = 280
    private let centerSnapDistance: CGFloat = 50

    private var showsNetwork: Bool {
        app.visibleGroups.contains { $0.current.location is NetworkPane }
    }

    var body: some View {
        let showsTabStrip = app.visibleGroups.contains { $0.tabs.count > 1 }
        GeometryReader { geo in
            let dual = app.dual
            let dividerWidth = min(handleWidth, geo.size.width)
            let usableWidth = geo.size.width - dividerWidth
            let minRatio = minPaneWidth / max(usableWidth, 2 * minPaneWidth)
            let leftWidth = usableWidth * min(max(ratio, minRatio), 1 - minRatio)
            HStack(spacing: 0) {
                ForEach(app.visiblePaneIndices, id: \.self) { index in
                    let paneWidth = index == 0 ? leftWidth : usableWidth - leftWidth
                    PaneContainer(app: app, index: index, showsTabStrip: showsTabStrip)
                        .frame(width: dual ? paneWidth : geo.size.width)
                    if dual && index == 0 {
                        Rectangle()
                            .fill(Color.clear)
                            .frame(width: dividerWidth)
                            .overlay { Divider() }
                            .contentShape(Rectangle())
                            .onHover { inside in
                                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                            }
                            .gesture(
                                DragGesture(minimumDistance: 1, coordinateSpace: .named("dualSplit"))
                                    .onChanged { v in
                                        guard minRatio < 0.5 else { return }
                                        if abs(v.location.x - geo.size.width / 2) <= centerSnapDistance {
                                            ratio = 0.5
                                            return
                                        }
                                        let dragRatio = (v.location.x - dividerWidth / 2) / usableWidth
                                        ratio = min(max(dragRatio, minRatio), 1 - minRatio)
                                    }
                            )
                            .onTapGesture(count: 2) { ratio = 0.5 }
                    }
                }
            }
            .coordinateSpace(name: "dualSplit")
        }
        .onAppear {
            guard !requestedInitialFocus else { return }
            requestedInitialFocus = true
            DispatchQueue.main.async {
                _ = app.focusActivePane()
            }
        }
        .onChange(of: showsNetwork, initial: true) { _, visible in
            if visible { app.network.start() } else { app.network.stop() }
        }
        .onDisappear { app.network.stop() }
    }
}



/// Removes the native NSToolbar (we draw our own), which also kills the automatic sidebar toggle bubble.
struct NativeToolbarRemover: NSViewRepresentable {
    let trigger: String

    /// Removes the window's native toolbar and keeps removing it whenever SwiftUI or AppKit
    /// brings it back (popovers, palette, sheets, focus changes), so the sidebar button never shows.
    final class Watcher: NSView {
        nonisolated(unsafe) private var observer: NSObjectProtocol?
        nonisolated(unsafe) private var toolbarObservation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let o = observer { NotificationCenter.default.removeObserver(o); observer = nil }
            toolbarObservation = nil
            guard let window else { return }
            window.toolbar = nil
            window.tabbingMode = .disallowed
            // Remove a re-created toolbar immediately (same run loop pass), so the layout never shifts.
            toolbarObservation = window.observe(\.toolbar, options: [.new]) { w, _ in
                MainActor.assumeIsolated {
                    if w.toolbar != nil { w.toolbar = nil }
                }
            }
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: window, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated {
                    if window?.toolbar != nil { window?.toolbar = nil }
                }
            }
        }

        deinit {
            if let o = observer { NotificationCenter.default.removeObserver(o) }
        }
    }

    func makeNSView(context: Context) -> NSView { Watcher() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            view.window?.toolbar = nil
        }
    }
}

private enum FileOperationPrompt: Identifiable {
    case archivePassword(ArchivePasswordPrompts.Prompt)
    case transfer(ConflictRequest)
    case transferFailures(UUID)
    case history(UUID)

    var id: UUID {
        switch self {
        case .archivePassword(let prompt): prompt.id
        case .transfer(let request): request.id
        case .transferFailures(let id), .history(let id): id
        }
    }
}

struct FileDialogItemRow<Details: View>: View {
    let file: URL
    let isDirectory: Bool
    let iconURL: URL?
    var role: String? = nil
    @ViewBuilder let details: () -> Details

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let role {
                Text("\(role):")
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 10) {
                FileDialogIcon(file: file, isDirectory: isDirectory, iconURL: iconURL)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(file.lastPathComponent)
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(file.lastPathComponent)
                        FilePathText(url: file, lines: 1)
                    }
                    details()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct FileDialogIcon: View {
    let file: URL
    let isDirectory: Bool
    let iconURL: URL?
    var side: CGFloat = 28
    @State private var loaded: (url: URL, image: NSImage)?

    var body: some View {
        let type = isDirectory ? UTType.folder : (UTType(filenameExtension: file.pathExtension.lowercased()) ?? .data)
        let image = loaded.flatMap { $0.url == iconURL ? $0.image : nil } ?? NSWorkspace.shared.icon(for: type)
        Image(nsImage: image)
            .resizable()
            .scaledToFit()
            .frame(width: side, height: side)
            .accessibilityHidden(true)
            .task(id: iconURL) {
                guard let iconURL, let icon = await PanePathIcon.image(for: iconURL, side: side),
                      !Task.isCancelled else { return }
                loaded = (iconURL, icon)
            }
    }
}

private struct UndoFailureSheet: View {
    let app: AppModel

    var body: some View {
        if let failure = app.undoFailure {
            CrossbeltDialogLayout(title: failure.undoing ? L10n.text("Couldn't Undo") : L10n.text("Couldn't Redo"), width: 440) {
                if let item = failure.item {
                    FileDialogItemRow(file: item.url, isDirectory: item.isDirectory, iconURL: item.iconURL) {
                        if item.size != nil || item.modified != nil {
                            HStack(spacing: 12) {
                                if let size = item.size {
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                                }
                                if let modified = item.modified {
                                    Text(modified.formatted(date: .abbreviated, time: .shortened))
                                }
                            }
                        }
                    }
                    .foregroundStyle(.secondary)
                } else {
                    Text(failure.operation).fontWeight(.medium)
                }
                Text(failure.message)
                    .textSelection(.enabled)
                if failure.total > 1 {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.format("%@ of %@ items completed.", "\(failure.completed)", "\(failure.total)"))
                        if failure.skipped > 0 { Text(L10n.format("Skipped items: %@", "\(failure.skipped)")) }
                    }
                    .foregroundStyle(.secondary)
                }
            } actions: { scale in
                Group {
                    Button(L10n.text("Stop"), role: .cancel) { app.resolveUndoFailure(failure.id, choice: .stop) }
                        .buttonStyle(PathsButtonStyle(scale: scale))
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    if app.resolvingUndoFailure { ProgressView().controlSize(.small) }
                    Button(L10n.text("Skip")) { app.resolveUndoFailure(failure.id, choice: .skip) }
                        .buttonStyle(PathsButtonStyle(scale: scale))
                    if failure.canRetry {
                        Button(L10n.text("Retry")) { app.resolveUndoFailure(failure.id, choice: .retry) }
                            .buttonStyle(PathsButtonStyle(scale: scale, prominent: true))
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .disabled(app.resolvingUndoFailure)
            }
            .interactiveDismissDisabled()
        }
    }
}

private struct AppDialogs: ViewModifier {
    let app: AppModel

    func body(content: Content) -> some View {
        @Bindable var model = app
        content
            .floatingPanel(isPresented: Binding(get: { app.hasFileDialog }, set: {
                if !$0 { app.dismissFileDialog() }
            })) {
                if let message = app.alert {
                    CrossbeltDialog(title: L10n.text("Crossbelt"), confirmTitle: L10n.text("OK"), kind: .message, confirm: {
                        if app.alert == message { app.dismissFileDialog() }
                    }) {
                        ViewThatFits(in: .vertical) {
                            Text(message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            ScrollView {
                                Text(message).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .frame(maxHeight: 240)
                    }
                } else if let request = app.pendingDelete {
                    CrossbeltDialog(title: L10n.text("Delete Immediately?"), confirmTitle: L10n.text("Delete"),
                                  kind: .destructive, confirm: {
                        guard app.pendingDelete?.id == request.id else { return }
                        app.confirmDelete(request)
                        app.restoreFileDialogFocus()
                    }) {
                        Text(deletionMessage(for: request))
                    }
                    .id(request.id)
                } else if let request = app.modalRenameRequest {
                    CrossbeltDialog(title: L10n.text("Rename"), confirmTitle: L10n.text("Rename"),
                                  canConfirm: !app.renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                  confirm: {
                        app.commitRename(request, name: app.renameText)
                        app.restoreFileDialogFocus()
                    }) {
                        FilePathText(url: request.url)
                        CrossbeltDialogTextField(title: L10n.text("Name"), text: $model.renameText)
                    }
                    .id(request.id)
                } else if let request = app.newFolderRequest {
                    CrossbeltDialog(title: L10n.text("New Folder"), confirmTitle: L10n.text("Create"),
                                  canConfirm: app.canSubmitNewFolderName, confirm: { app.confirmNewFolder(request) }) {
                        CrossbeltDialogTextField(title: L10n.text("Folder name"), text: $model.newFolderName)
                    }
                }
            }
    }

    private func deletionMessage(for request: AppModel.DeleteRequest) -> String {
        let items = request.items
        let file = items.count == 1 ? items.first?.url : nil
        if let file, let container = app.fileSystems.containerPresentation(at: file),
           let backing = app.fileSystems.backingItem(for: file) {
            let entryPath = FileReference(file).path.drop(while: { $0 == "/" })
            return L10n.format(container.deleteEntryFormat, "\(entryPath)", backing.lastPathComponent)
        }
        let selection = file.map(deletionTarget) ?? L10n.count("%lld items", items.count)
        let folderObjects = items.compactMap(\.contentsCount).reduce(0, +)
        return folderObjects > 0
            ? L10n.format("%@ will be deleted right away, including %@ objects in the selected folders. You can't undo this.", selection, "\(folderObjects)")
            : L10n.format("%@ will be deleted right away. You can't undo this.", selection)
    }

    private func deletionTarget(_ file: URL) -> String {
        let parent = FileReference(file).parentDirectory
        let folder: String
        if let native = app.fileSystems.nativeURL(at: parent) {
            folder = (native.path as NSString).abbreviatingWithTildeInPath
        } else if let session = app.connectionSessions.active.values.first(where: { $0.root == FileReference(parent).root }) {
            folder = session.connection.title + (parent.path == "/" ? "" : parent.path)
        } else {
            folder = parent.path
        }
        return L10n.format("“%@” in “%@”", "\(file.lastPathComponent)", "\(folder)")
    }
}

/// Dialogs for image tools, batch rename and project folders, kept out of ContentView.body for the same reason.
private struct ToolPanels: ViewModifier {
    let app: AppModel

    func body(content: Content) -> some View {
        content
        .floatingPanel(isPresented: Binding(get: { app.projectDialog }, set: { app.projectDialog = $0 })) {
            ProjectFolderSheet(app: app)
        }
        .floatingPanel(isPresented: Binding(get: { app.savedSearchDialog != nil }, set: { if !$0 { app.savedSearchDialog = nil } })) {
            if let search = app.savedSearchDialog { SavedSearchSheet(app: app, initial: search) }
        }
        .floatingPanel(isPresented: Binding(get: { app.archiveFolder != nil }, set: { if !$0 { app.archiveFolder = nil } })) {
            if let folder = app.archiveFolder { ArchiveSheet(app: app, folder: folder) }
        }
        .floatingPanel(isPresented: Binding(get: { app.optimizeURLs != nil }, set: { if !$0 { app.optimizeURLs = nil } })) {
            if let urls = app.optimizeURLs { OptimizeSheet(app: app, urls: urls) }
        }
        .floatingPanel(isPresented: Binding(get: { app.batchRename != nil }, set: { if !$0 { app.batchRename = nil } }), inset: 20) {
            if let urls = app.batchRename { BatchRenameSheet(app: app, urls: urls) }
        }
        .floatingPanel(isPresented: Binding(get: { !app.externalToolOutputs.isEmpty }, set: {
            if !$0, !app.externalToolOutputs.isEmpty { app.externalToolOutputs.removeFirst() }
        })) {
            if let output = app.externalToolOutputs.first { ExternalToolOutputPanel(output: output) }
        }
    }
}
