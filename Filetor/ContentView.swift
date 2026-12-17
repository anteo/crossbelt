import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    let app: AppModel
    @AppStorage("appearance") private var appearance = 0
    @AppStorage("showSidebar") private var showSidebar = true
    @AppStorage("textSize") private var textSize = 1

    /// Sets the appearance on the whole app. `preferredColorScheme(nil)` does not reset the window after Light or Dark was chosen.
    private static func applyAppearance(_ value: Int) {
        NSApp.appearance = value == 0 ? NSAppearance(named: .aqua) : (value == 1 ? NSAppearance(named: .darkAqua) : nil)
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
                    .alert("Filetor", isPresented: Binding(
                        get: { app.alert != nil },
                        set: { if !$0 { app.alert = nil } }
                    )) {
                        Button("OK") {}
                    } message: {
                        Text(app.alert ?? "")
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
                        Button("Undo") {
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
                if app.showTransfers { TransfersOverlay(app: app).transition(.opacity) }
                if app.showPalette { CommandPalette(app: app).transition(.opacity) }
                if app.showSearchPopup { SearchPopup(app: app).transition(.opacity) }
                if app.showGoTo { GoToFolderPopup(app: app).id(app.goToSession).transition(.opacity) }
            }
            .animation(app.showPalette ? .easeOut(duration: 0.16) : .easeIn(duration: 0.10), value: app.showPalette)
            .animation(app.showSearchPopup ? .easeOut(duration: 0.16) : .easeIn(duration: 0.10), value: app.showSearchPopup)
            .animation(app.showGoTo ? .easeOut(duration: 0.16) : .easeIn(duration: 0.10), value: app.showGoTo)
        }
        .onAppear {
            Self.applyAppearance(appearance)
            FolderAccess.askOnFirstLaunch(app)
        }
        .onChange(of: appearance) { _, v in Self.applyAppearance(v) }
        .onChange(of: app.renameRequest(in: pane)?.id) { _, _ in app.discardInactiveRename() }
        .onChange(of: app.transfers.jobs.isEmpty) { _, empty in if empty { app.showTransfers = false } }
        .tint(Color.filetor)
        .navigationTitle(pane.title)
        .toolbar(removing: .sidebarToggle)
        .background(NativeToolbarRemover(trigger: "\(app.sidebarVisibility)"))
        .background {
            // Keyboard shortcuts (the toolbar buttons are drawn by CustomToolbar).
            Group {
                Button("Back") { app.active.goBack() }.keyboardShortcut(.leftArrow, modifiers: .command)
                Button("Forward") { app.active.goForward() }.keyboardShortcut(.rightArrow, modifiers: .command)
                Button("Back ") { app.active.goBack() }.keyboardShortcut("[", modifiers: .command)
                Button("Forward ") { app.active.goForward() }.keyboardShortcut("]", modifiers: .command)
                Button("Enclosing") { app.active.goUp() }.keyboardShortcut(.upArrow, modifiers: .command)
                Button("Hidden") { app.active.toggleHidden() }
                    .keyboardShortcut(".", modifiers: [.command, .shift])
                    .disabled(!PaneCommandRequirement.directory(.list).allows(app))
                Button("Reload") { app.reloadActivePane() }.keyboardShortcut("r", modifiers: [.command, .option])
                if app.showTransfers {
                    Button("Close Transfers") { app.showTransfers = false }.keyboardShortcut(.escape, modifiers: [])
                } else if app.showPalette {
                    Button("Close Palette") { app.dismissFileOverlay(\.showPalette) }.keyboardShortcut(.escape, modifiers: [])
                } else if app.showGoTo {
                    Button("Close Go to Folder") { app.dismissFileOverlay(\.showGoTo) }.keyboardShortcut(.escape, modifiers: [])
                } else if app.showSearchPopup {
                    Button("Close Search") { app.dismissFileOverlay(\.showSearchPopup) }.keyboardShortcut(.escape, modifiers: [])
                } else if app.showShortcuts {
                    Button("Close Shortcuts") { app.showShortcuts = false }.keyboardShortcut(.escape, modifiers: [])
                }
            }
            .opacity(0)
            .allowsHitTesting(false)
        }
        .sheet(item: Binding<FileOperationPrompt?>(
            get: {
                if let failure = app.undoFailure { return .history(failure.attemptID) }
                if let request = app.transfers.pending { return .transfer(request) }
                return nil
            },
            set: { _ in }
        )) { prompt in
            switch prompt {
            case .transfer(let request): ConflictSheet(request: request, manager: app.transfers)
            case .history: UndoFailureSheet(app: app)
            }
        }
        .modifier(AppAlerts(app: app))
        .task { await app.restoreSession() }
        .task {
            app.network.start()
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
        .task {
            // At launch and then every 6 hours while the app stays open.
            while !Task.isCancelled {
                if UserDefaults.standard.object(forKey: "autoUpdate") as? Bool ?? true {
                    await app.updater.check(automatic: true)
                }
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
        .modifier(ToolPanels(app: app))
        .floatingPanel(isPresented: $model.showSettings) {
            SettingsSheet(app: app)
        }
        .floatingPanel(isPresented: $model.showFolderAccess) {
            FolderAccessPrompt()
        }
        .floatingPanel(isPresented: Binding(get: { model.report != nil }, set: { if !$0 { model.report = nil } })) {
            ReportPanel(app: app)
        }
        .floatingPanel(isPresented: Binding(get: { model.spacePreview != nil }, set: { if !$0 { model.spacePreview = nil } })) {
            if let url = model.spacePreview { SpacePreviewPanel(app: app, url: url).id(url) }
        }
        .floatingPanel(isPresented: Binding(get: { model.largeFiles != nil }, set: { if !$0 { model.largeFiles = nil } })) {
            LargeFilesPanel(app: app)
        }
        .floatingPanel(isPresented: Binding(get: { model.sync != nil }, set: { if !$0 { model.sync = nil } })) {
            SyncPanel(app: app)
        }
        .floatingPanel(isPresented: $model.showCustomize, inset: 12) {
            CustomizeSheet(app: app)
        }
        .onChange(of: showSidebar) { _, v in app.sidebarVisibility = v ? .all : .detailOnly }
        .onChange(of: app.sidebarVisibility) { _, v in showSidebar = (v != .detailOnly) }
        .onChange(of: app.dual) { _, dual in
            if !dual { app.activeIndex = 0 }
        }
    }
}

struct PaneContainer: View {
    let app: AppModel
    let index: Int

    var body: some View {
        let group = app.groups[index]
        let pane = group.current
        VStack(alignment: .leading, spacing: 0) {
            if group.tabs.count > 1 { TabStrip(group: group) }
            FileListView(
                pane: pane,
                app: app,
                isActive: app.dual && app.activeIndex == index,
                isBesideSidebar: index == 0 && app.sidebarVisibility != .detailOnly,
                onNewTab: { group.newTab() }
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
    let group: PaneGroup
    @AppStorage("textSize") private var textSize = 1

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(group.tabs.enumerated()), id: \.element.id) { i, tab in
                let name = tab.title
                HStack(spacing: 6) {
                    Text(name).lineLimit(1)
                    if group.tabs.count > 1 {
                        Button { group.close(at: i) } label: {
                            Image(systemName: "xmark").font(.caption2)
                        }
                        .buttonStyle(.plain)
                        .help("Close Tab")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .frame(maxWidth: 170)
                .background(i == group.selected ? Color.primary.opacity(0.12) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
                .onTapGesture { group.selected = i }
            }
            Button { group.newTab() } label: { Image(systemName: "plus") }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .padding(.horizontal, 6)
                .help("New Tab")
            Spacer()
        }
        .font(.system(size: 12 * UIScale.value(textSize)))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.bar)
    }
}

struct DualPaneView: View {
    let app: AppModel
    @State private var ratio: CGFloat = 0.5
    @State private var requestedInitialFocus = false

    private let handleWidth: CGFloat = 7
    private let minPaneWidth: CGFloat = 280
    private let centerSnapDistance: CGFloat = 50

    var body: some View {
        GeometryReader { geo in
            if app.dual {
                let dividerWidth = min(handleWidth, geo.size.width)
                let usableWidth = geo.size.width - dividerWidth
                let minRatio = minPaneWidth / max(usableWidth, 2 * minPaneWidth)
                let leftWidth = usableWidth * min(max(ratio, minRatio), 1 - minRatio)
                HStack(spacing: 0) {
                    PaneContainer(app: app, index: 0)
                        .frame(width: leftWidth)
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
                    PaneContainer(app: app, index: 1)
                        .frame(width: usableWidth - leftWidth)
                }
                .coordinateSpace(name: "dualSplit")
            } else {
                PaneContainer(app: app, index: 0)
            }
        }
        .onAppear {
            guard !requestedInitialFocus else { return }
            requestedInitialFocus = true
            DispatchQueue.main.async {
                _ = app.focusActivePane()
            }
        }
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
    case transfer(ConflictRequest)
    case history(UUID)

    var id: UUID {
        switch self {
        case .transfer(let request): request.id
        case .history(let id): id
        }
    }
}

struct FileDialogIcon: View {
    let file: URL
    let isDirectory: Bool
    let iconURL: URL?
    @State private var loaded: (url: URL, image: NSImage)?
    private let side: CGFloat = 28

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
            VStack(alignment: .leading, spacing: 12) {
                Text(failure.undoing ? "Couldn't Undo" : "Couldn't Redo")
                    .font(.headline)
                if let item = failure.item {
                    HStack(alignment: .top, spacing: 10) {
                        FileDialogIcon(file: item.url, isDirectory: item.isDirectory, iconURL: item.iconURL)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.url.lastPathComponent).fontWeight(.medium).foregroundStyle(.primary)
                            Text(item.url.isFileURL ? item.url.path : item.url.absoluteString)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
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
                    }
                    .foregroundStyle(.secondary)
                } else {
                    Text(failure.operation).fontWeight(.medium)
                }
                Text(failure.message)
                    .textSelection(.enabled)
                if failure.total > 1 {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(failure.completed) of \(failure.total) items completed.")
                        if failure.skipped > 0 { Text("Skipped items: \(failure.skipped)") }
                    }
                    .foregroundStyle(.secondary)
                }
                HStack {
                    Button("Stop", role: .cancel) { app.resolveUndoFailure(failure.id, choice: .stop) }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    if app.resolvingUndoFailure { ProgressView().controlSize(.small) }
                    Button("Skip") { app.resolveUndoFailure(failure.id, choice: .skip) }
                    if failure.canRetry {
                        Button("Retry") { app.resolveUndoFailure(failure.id, choice: .retry) }
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .disabled(app.resolvingUndoFailure)
            }
            .padding(20)
            .frame(width: 440)
            .interactiveDismissDisabled()
        }
    }
}

/// The alerts live in their own modifier so the main view body stays quick to type-check.
private struct AppAlerts: ViewModifier {
    let app: AppModel

    func body(content: Content) -> some View {
        content
            .alert("Delete Immediately?", isPresented: Binding(
            get: { app.pendingDelete != nil },
            set: { if !$0 { app.pendingDelete = nil } }
        )) {
            Button("Delete", role: .destructive) { app.confirmDelete() }
            Button("Cancel", role: .cancel) { app.pendingDelete = nil }
        } message: {
            let urls = (app.pendingDelete ?? []).map(\.url)
            Text(urls.count == 1
                 ? "\"\(urls[0].lastPathComponent)\" will be deleted right away. You can't undo this."
                 : "\(urls.count) items will be deleted right away. You can't undo this.")
        }
        .alert("Filetor \(app.updater.promptVersion ?? "") is available", isPresented: Binding(
            get: { app.updater.promptVersion != nil },
            set: { if !$0 { app.updater.promptVersion = nil } }
        )) {
            Button("Download") {
                if case .available(_, let url) = app.updater.state { NSWorkspace.shared.open(url) }
                app.updater.promptVersion = nil
            }
            Button("Later", role: .cancel) { app.updater.promptVersion = nil }
        } message: {
            Text("You have version \(app.updater.installed). The update is also shown in Settings.")
        }
    }
}

/// Dialogs for image tools, batch rename and project folders, kept out of ContentView.body for the same reason.
private struct ToolPanels: ViewModifier {
    let app: AppModel

    func body(content: Content) -> some View {
        content
        .floatingPanel(isPresented: Binding(get: { app.convertURLs != nil }, set: { if !$0 { app.convertURLs = nil } })) {
            if let urls = app.convertURLs { ConvertSheet(app: app, urls: urls) }
        }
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
        .floatingPanel(isPresented: Binding(get: { app.batchRename != nil }, set: { if !$0 { app.batchRename = nil } })) {
            if let urls = app.batchRename { BatchRenameSheet(app: app, urls: urls) }
        }
    }
}
