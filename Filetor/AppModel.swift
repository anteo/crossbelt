import AudioToolbox
import SwiftUI
import Observation

/// One thing ⌘Z can take back and ⇧⌘Z can do again. The closures return an error message, or nil when it worked.
struct SyncBatchState {
    var remaining: Int
    var parts: [(undo: () -> String?, redo: () -> String?, count: Int)] = []
}

struct UndoStep {
    let title: String
    let retryOnFailure: Bool
    let undo: () -> String?
    let redo: () -> String?
}

struct PaneRenameRequest: Equatable {
    let id = UUID()
    let paneID: UUID
    let generation: Int
    let viewMode: Int
    let url: URL

    init(_ url: URL, in pane: PaneModel) {
        paneID = pane.id
        generation = pane.navigationGeneration
        viewMode = pane.viewMode
        self.url = url
    }

    func belongs(to pane: PaneModel) -> Bool {
        pane.id == paneID && pane.isCurrentFileView(generation, mode: viewMode)
    }
}

@Observable
final class PaneGroup {
    var tabs: [PaneModel] = [PaneModel()]
    var selected = 0

    var current: PaneModel { tabs[min(selected, tabs.count - 1)] }

    func newTab() {
        tabs.append(PaneModel(url: current.currentURL))
        selected = tabs.count - 1
    }

    func newTab(at url: URL) {
        tabs.append(PaneModel(url: url))
        selected = tabs.count - 1
    }

    func close(at index: Int) {
        guard tabs.count > 1, tabs.indices.contains(index) else { return }
        tabs.remove(at: index)
        if index < selected { selected -= 1 }
        selected = min(selected, tabs.count - 1)
    }
}

@Observable
final class AppModel {
    static let dropStackSection = "Drop Stack"

    let groups = [PaneGroup(), PaneGroup()]
    var activeIndex = 0
    var dual = UserDefaults.standard.object(forKey: "startDual") as? Bool ?? true
    let transfers = TransferManager()
    let toolbarModel = ToolbarModel()
    var sidebarVisibility: NavigationSplitViewVisibility =
        (UserDefaults.standard.object(forKey: "showSidebar") as? Bool ?? true) ? .all : .detailOnly

    func isDropStackVisible(hiddenSections: String = UserDefaults.standard.string(forKey: "hiddenSidebarSections") ?? "") -> Bool {
        sidebarVisibility != .detailOnly && !hiddenSections.split(separator: ",").contains(Substring(Self.dropStackSection))
    }

    var showCustomize = false
    var showSettings = false
    /// Page to open when Settings is shown from somewhere else (nil = the last one).
    var settingsPage: SettingsPage?
    var showShortcuts = false
    /// True while the toolbar Search field is on screen.
    var searchFieldVisible = false
    /// Fallback filter bar under the breadcrumbs (used when the toolbar has no Search field).
    var showFilterBar = false
    var filterBarFocus = 0

    func activateSearch() {
        guard active.fileDirectory != nil else { return }
        showPalette = false
        showGoTo = false
        showSearchPopup = true
    }
    var showSearchPopup = false
    var showGoTo = false {
        didSet { if showGoTo != oldValue { goToSession = UUID() } }
    }
    @ObservationIgnored private(set) var goToSession = UUID()
    /// The list of running and failed transfers, opened from the toolbar indicator.
    var showTransfers = false
    func openGoTo() {
        showPalette = false
        showSearchPopup = false
        goToPrefill = nil
        showGoTo = true
    }
    /// Text the Go to / Connect popup starts with (nil = the current folder).
    var goToPrefill: String?
    /// Connect to Server: the same popup as Go to Folder, starting with "smb://".
    func openConnect() {
        showPalette = false
        showSearchPopup = false
        goToPrefill = "smb://"
        showGoTo = true
    }
    var showPalette = false
    var showConnect = false
    let favorites = FavoritesStore()
    let network = NetworkBrowser()
    let downloadSorter = DownloadsSorter()
    /// Notice after Downloads files were sorted, with the closure that moves them back.
    var sortNotice: String?
    @ObservationIgnored var sortUndo: (() -> String?)?
    /// Files being renamed together in the batch rename dialog.
    var batchRename: [URL]?
    /// Info panel on the right (Get Info). Persisted.
    var showInfo = UserDefaults.standard.bool(forKey: "showInfoPanel") {
        didSet { UserDefaults.standard.set(showInfo, forKey: "showInfoPanel") }
    }
    let updater = UpdateChecker()
    /// Files collected in the sidebar Drop Stack.
    var dropStack: [URL] = []
    private(set) var dropStackFocusRequest = 0
    /// The favorite being dragged out of the sidebar (set while the drag lasts).
    var draggingFavorite: URL?

    /// Removes a favorite with the macOS "poof" at the mouse position, like dragging an item off the Dock or a Finder sidebar.
    func removeFavoriteWithPoof(_ url: URL) {
        draggingFavorite = nil
        NSAnimationEffect.poof.show(centeredAt: NSEvent.mouseLocation, size: .zero)
        withAnimation(.easeInOut(duration: 0.22)) { favorites.remove(url) }
    }
    var alert: String?
    /// Items waiting for the "Delete Immediately?" confirmation.
    var pendingDelete: [FileMutationItem]?
    @ObservationIgnored private var deletionPreparation: Task<Void, Never>?
    /// Images in the Optimize dialog.
    var optimizeURLs: [URL]?
    /// New Project Folder dialog.
    var projectDialog = false
    /// Saved search being created or edited; nil when the dialog is closed.
    var savedSearchDialog: SavedSearch?
    /// Folder being archived; nil when the dialog is closed.
    var archiveFolder: URL?
    /// Images in the Convert dialog.
    var convertURLs: Set<URL>?
    /// Result of Find Duplicates or Compare Folders.
    var report: Report?
    /// Large Files panel.
    var largeFiles: LargeFiles?
    /// Space on a folder or archive: list of what is inside.
    var spacePreview: URL?
    var showFolderAccess = false
    var sync: SyncSession?
    private(set) var renameRequest: PaneRenameRequest?
    var renameText = ""
    /// Steps that ⌘Z can undo, and steps that ⇧⌘Z can do again (newest last).
    private(set) var undoSteps: [UndoStep] = []
    private(set) var redoSteps: [UndoStep] = []
    /// Transfers that belong to one Synchronize run; they become a single undo step.
    @ObservationIgnored var syncBatches: [UUID: SyncBatchState] = [:]
    var undoTitle: String? { undoSteps.last.map { "Undo " + $0.title } }
    var redoTitle: String? { redoSteps.last.map { "Redo " + $0.title } }

    func pushUndo(_ title: String, retryOnFailure: Bool = false,
                  undo: @escaping () -> String?, redo: @escaping () -> String?) {
        undoSteps.append(UndoStep(title: title, retryOnFailure: retryOnFailure, undo: undo, redo: redo))
        if undoSteps.count > 50 { undoSteps.removeFirst() }
        redoSteps.removeAll()
    }

    private var textFieldHasFocus: Bool { NSApp.keyWindow?.firstResponder is NSTextView }

    /// ⌘Z. In a text field it undoes the typing; otherwise it takes back the last file operation.
    func undo() {
        if textFieldHasFocus {
            NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
            return
        }
        guard let step = undoSteps.popLast() else { NSSound.beep(); return }
        if let error = step.undo() {
            if step.retryOnFailure { undoSteps.append(step) }
            alert = error
        } else { redoSteps.append(step) }
        refresh()
    }

    /// ⇧⌘Z.
    func redo() {
        if textFieldHasFocus {
            NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
            return
        }
        guard let step = redoSteps.popLast() else { NSSound.beep(); return }
        if let error = step.redo() {
            if step.retryOnFailure { redoSteps.append(step) }
            alert = error
        } else { undoSteps.append(step) }
        refresh()
    }

    init() {
        transfers.onFinished = { [weak self] folders in self?.refresh(in: folders) }
        transfers.onError = { [weak self] message in self?.alert = message }
        transfers.onCompleted = { [weak self] move, records, batch in self?.recordTransferUndo(move: move, records: records, batch: batch) }
        // Only the first window restores the saved folders; windows opened later start fresh.
        if Self.sessionOwner == nil {
            Self.sessionOwner = self
            sessionRestore = .pending
        }
        for name in [NSApplication.willTerminateNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.saveSession() }
            }
        }
    }

    // MARK: Session restore

    private enum SessionRestore { case pending, loading, finished }
    private static weak var sessionOwner: AppModel?
    @ObservationIgnored private var sessionRestore = SessionRestore.finished

    /// Saves the open folders and tabs of both panes (restored on next launch).
    func saveSession() {
        // With several windows, one of them owns the saved session (the first one, or whichever saves after it was closed).
        if Self.sessionOwner == nil { Self.sessionOwner = self }
        guard Self.sessionOwner === self, sessionRestore == .finished else { return }
        let data: [String: Any] = [
            "tabs": groups.map { $0.tabs.map { $0.currentURL.path } },
            "selected": groups.map(\.selected),
            "active": activeIndex
        ]
        UserDefaults.standard.set(data, forKey: "session")
    }

    func restoreSession() async {
        guard sessionRestore == .pending else { return }
        sessionRestore = .loading
        defer { sessionRestore = Task.isCancelled ? .pending : .finished }

        guard UserDefaults.standard.object(forKey: "restoreSession") as? Bool ?? true,
              let data = UserDefaults.standard.dictionary(forKey: "session"),
              let tabs = data["tabs"] as? [[String]],
              tabs.count == groups.count else { return }
        let selected = data["selected"] as? [Int] ?? []
        let initialActiveIndex = activeIndex
        let initialSessions = groups.map { group in
            (tabs: group.tabs.map(\.id), url: group.current.currentURL)
        }
        let restored = await Task.detached(priority: .userInitiated) {
            tabs.map { paths in
                paths.compactMap { path -> URL? in
                    var isDirectory: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                          isDirectory.boolValue else { return nil }
                    return URL(fileURLWithPath: path, isDirectory: true)
                }
            }
        }.value
        guard !Task.isCancelled else { return }

        for (i, urls) in restored.enumerated() {
            let group = groups[i]
            let initial = initialSessions[i]
            guard !urls.isEmpty, group.tabs.map(\.id) == initial.tabs,
                  group.current.currentURL == initial.url, group.current.isFolderLocation,
                  group.current.tagFilter == nil else { continue }
            group.tabs = urls.map { PaneModel(url: $0) }
            let sel = i < selected.count ? selected[i] : 0
            group.selected = min(max(sel, 0), urls.count - 1)
        }
        if dual, activeIndex == initialActiveIndex, let a = data["active"] as? Int,
           groups.indices.contains(a), a != activeIndex {
            activeIndex = a
            // Follow the restored pane if this window's pane content still has focus.
            if let responder = NSApp.keyWindow?.firstResponder as? any PaneContentResponder, responder.paneFocus.app === self {
                _ = focusActivePane()
            }
        }
    }

    var activeGroup: PaneGroup { groups[activeIndex] }
    var active: PaneModel { activeGroup.current }
    var activeFileSelection: Set<URL> { Set(active.selectedFiles(ordered: false).map(\.url)) }

    var filePaneDirectories: (left: URL, right: URL)? {
        guard dual, let left = groups[0].current.fileDirectory,
              let right = groups[1].current.fileDirectory else { return nil }
        return (left, right)
    }

    func focusOtherPane(from pane: PaneModel) -> Bool {
        guard dual, let index = groups.firstIndex(where: { $0.current === pane }) else { return false }
        activeIndex = index == 0 ? 1 : 0
        return focusActivePane()
    }

    func focusActivePane() -> Bool {
        guard canFocusContent(of: active) else { return false }
        active.contentFocusRequest += 1
        return true
    }

    func focusDropStack(from pane: PaneModel) -> Bool {
        guard active === pane, isDropStackVisible() else { return false }
        dropStackFocusRequest += 1
        return true
    }

    func dismissFileOverlay(_ isPresented: ReferenceWritableKeyPath<AppModel, Bool>) {
        self[keyPath: isPresented] = false
        DispatchQueue.main.async {
            _ = self.focusActivePane()
        }
    }

    func activate(_ pane: PaneModel) {
        if let index = groups.firstIndex(where: { $0.current === pane }), activeIndex != index {
            activeIndex = index
        }
    }

    func focusContent(of pane: PaneModel) {
        activate(pane)
        if canFocusContent(of: pane) { pane.contentFocusRequest += 1 }
    }

    func canFocusContent(of pane: PaneModel) -> Bool {
        active === pane && !showGoTo && !showSearchPopup && !showPalette && !showTransfers
    }

    func handlePaneTab(_ event: NSEvent, from pane: PaneModel, isEditing: Bool = false) -> Bool {
        guard canFocusContent(of: pane) else { return false }
        if event.isShiftTab { return !isEditing && focusDropStack(from: pane) }
        guard event.isPlainTab, dual else { return false }
        if isEditing || event.isARepeat { return true }
        return focusOtherPane(from: pane)
    }

    func newTab() { activeGroup.newTab() }

    func reloadActivePane() {
        active.reloadCurrentLocation()
    }

    @discardableResult
    func connect(_ destination: NetworkBrowser.Destination, in pane: PaneModel, fromGoTo: Bool = false) -> Bool {
        guard !fromGoTo || showGoTo else { return false }
        let session = fromGoTo ? goToSession : nil
        let generation = pane.navigationGeneration
        let directory = pane.fileDirectory
        return network.connect(destination) { [weak self, weak pane] result in
            guard let self else { return }
            if let session {
                guard self.showGoTo, self.goToSession == session else { return }
                self.dismissFileOverlay(\.showGoTo)
            }
            // macOS may still mount a share after the initiating panel has gone away.
            guard let pane, pane.navigationGeneration == generation, pane.fileDirectory == directory,
                  self.groups.contains(where: { $0.tabs.contains { $0 === pane } }),
                  !fromGoTo || self.active === pane else { return }
            switch result {
            case .mounted(let url): pane.navigate(to: url)
            case .failed(let message): self.alert = message
            case .noMountPoint: break
            }
        }
    }

    func copyPath() {
        guard let directory = active.fileDirectory else { return }
        let sel = activeFileSelection
        let paths = sel.isEmpty
            ? [directory.path]
            : sel.map(\.path).sorted()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
    }

    // MARK: More actions

    func openSelection() { active.open(activeFileSelection) }

    func openProjectFolder() {
        guard active.fileDirectory != nil else { return }
        projectDialog = true
    }

    func openNewSavedSearch() {
        guard let directory = active.fileDirectory else { return }
        savedSearchDialog = SavedSearch(folder: directory.path)
    }

    func newFile() {
        let pane = active
        guard let directory = pane.fileDirectory else { return }
        let url = FileTools.unique(directory.appending(path: "untitled"))
        if FileManager.default.createFile(atPath: url.path, contents: nil) {
            let steps = Self.createdSteps(url)
            pushUndo("New File", retryOnFailure: true, undo: steps.undo, redo: steps.redo)
            pane.addCreated(url)
            beginRename([url], in: pane)
            refresh(in: [directory.standardizedFileURL.path])
        } else {
            alert = "Could not create the file."
        }
    }

    func duplicate(_ urls: Set<URL>) {
        guard let dir = active.fileDirectory else { return }
        let items = urls.sorted { $0.lastPathComponent < $1.lastPathComponent }.map { (src: $0, dstDir: dir) }
        transfers.start(items: items, move: false)
    }

    func quickLook(_ urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
        p.arguments = ["-p"] + urls.map(\.path).sorted()
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    func touch(_ urls: Set<URL>) {
        for url in urls {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        }
        refreshParents(of: urls)
    }

    func openTerminal() {
        guard let directory = active.fileDirectory else { return }
        NSWorkspace.shared.open([directory],
                                withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    func airDrop(_ urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        NSSharingService(named: .sendViaAirDrop)?.perform(withItems: Array(urls))
    }

    func compress(_ urls: Set<URL>) {
        guard let dir = active.fileDirectory else { return }
        let list = urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
        Task {
            let err = await Task.detached { FileTools.compress(list, in: dir) }.value
            refresh(in: [dir.standardizedFileURL.path])
            if let err { alert = err }
        }
    }

    func decompress(_ urls: Set<URL>) {
        guard let dir = active.fileDirectory else { return }
        let list = urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
        Task {
            let err = await Task.detached { FileTools.decompress(list, in: dir) }.value
            refresh(in: [dir.standardizedFileURL.path])
            if let err { alert = err }
        }
    }

    /// Opens Finder's Get Info window for the selection through the system "Show Info in Finder" service.
    func getInfo(_ urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        let pb = NSPasteboard(name: NSPasteboard.Name("com.davidpraznik.Filetor.getinfo"))
        pb.clearContents()
        pb.writeObjects(urls.sorted { $0.path < $1.path } as [NSURL])
        if !NSPerformService("Finder/Show Info", pb) {
            alert = "Could not open Get Info in Finder."
        }
    }

    func rotateImages(_ urls: Set<URL>, degrees: Int) {
        let list = urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
        Task {
            let err = await Task.detached { FileTools.rotate(list, degrees: degrees) }.value
            refresh()
            if let err { alert = err }
        }
    }

    func stripMetadata(_ urls: Set<URL>) {
        let list = urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
        Task {
            let err = await Task.detached { FileTools.stripMetadata(list) }.value
            refresh()
            if let err { alert = err }
        }
    }

    func convertImages(_ urls: Set<URL>, format: String, ext: String) {
        let list = urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
        Task {
            let err = await Task.detached { FileTools.convert(list, format: format, ext: ext) }.value
            refresh()
            if let err { alert = err }
        }
    }

    func setHidden(_ value: Bool) {
        for g in groups {
            for t in g.tabs {
                t.showHidden = value
                t.load()
            }
        }
    }

    func swapPanes() {
        guard dual else { return }
        let a = groups[0], b = groups[1]
        let tabs = a.tabs, sel = a.selected
        a.tabs = b.tabs; a.selected = b.selected
        b.tabs = tabs; b.selected = sel
    }

    func closeTab() {
        if activeGroup.tabs.count > 1 {
            activeGroup.close(at: activeGroup.selected)
        } else {
            NSApp.keyWindow?.performClose(nil)
        }
    }

    // MARK: File operations (first version, runs on the main thread)

    /// Reloads every pane, for example after a setting that changes the listing.
    func reloadPanes() {
        for group in groups where group.current.isFolderLocation { group.current.reloadDisplayedContent() }
    }

    func refresh(in paths: Set<String>? = nil) {
        for group in groups { group.current.refreshContent(in: paths) }
    }

    private func refreshParents(of urls: some Sequence<URL>) {
        let paths = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL.path })
        if !paths.isEmpty { refresh(in: paths) }
    }

    func newFolder() {
        let pane = active
        guard let dir = pane.fileDirectory else { return }
        let generation = pane.navigationGeneration
        // The disk work runs off the main thread: an external disk that is waking up can take seconds,
        // and the window must stay usable meanwhile.
        Task { [weak self, weak pane] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<URL, Error> in
                let fm = FileManager.default
                var name = "Untitled Folder"
                var n = 2
                while fm.fileExists(atPath: dir.appending(path: name).path) {
                    name = "Untitled Folder \(n)"
                    n += 1
                }
                let url = dir.appending(path: name, directoryHint: .isDirectory)
                do {
                    try fm.createDirectory(at: url, withIntermediateDirectories: false)
                    return .success(url)
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self, let pane else { return }
            switch result {
            case .failure(let error):
                self.alert = error.localizedDescription
            case .success(let url):
                let steps = Self.createdSteps(url)
                self.pushUndo("New Folder", retryOnFailure: true, undo: steps.undo, redo: steps.redo)
                self.refresh(in: [dir.standardizedFileURL.path])
                guard pane.navigationGeneration == generation, pane.fileDirectory == dir else { return }
                pane.addCreated(url)
                if self.active === pane { self.beginRename([url], in: pane) }
            }
        }
    }

    /// Undo of a created item sends it to the Trash; redo takes it back out.
    static func createdSteps(_ url: URL) -> (undo: () -> String?, redo: () -> String?) {
        var identity = FileObjectIdentity(at: url)
        var trashed: URL?
        let undo: () -> String? = {
            do {
                try FileObjectIdentity.require(identity, at: url)
                var result: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &result)
                trashed = result as URL?
                identity = trashed.flatMap { FileObjectIdentity(at: $0) }
                return nil
            } catch { return error.localizedDescription }
        }
        let redo: () -> String? = {
            guard let t = trashed else { return "Nothing to redo." }
            do {
                try FileObjectIdentity.require(identity, at: t)
                try FileManager.default.moveItem(at: t, to: url)
                identity = FileObjectIdentity(at: url)
                return nil
            }
            catch { return error.localizedDescription }
        }
        return (undo, redo)
    }

    private static let moveToTrashSound: SystemSoundID? = {
        let soundURL = URL(
            fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/dock/drag to trash.aif"
        )
        var soundID: SystemSoundID = 0
        guard AudioServicesCreateSystemSoundID(soundURL as CFURL, &soundID) == kAudioServicesNoError else { return nil }

        // Let macOS honor its “Play user interface sound effects” setting.
        var isUISound: UInt32 = 1
        let status = AudioServicesSetProperty(
            kAudioServicesPropertyIsUISound,
            UInt32(MemoryLayout<SystemSoundID>.size), &soundID,
            UInt32(MemoryLayout<UInt32>.size), &isUISound
        )
        guard status == kAudioServicesNoError else {
            AudioServicesDisposeSystemSoundID(soundID)
            return nil
        }
        return soundID
    }()

    func trash(_ urls: Set<URL>) {
        // Off the main thread: on a network disk trashItem can take a while before it fails, which showed the spinning wheel.
        // The toolbar progress ring only shows up when it takes longer than a moment, so quick trashing causes no flicker.
        let job = TransferJob(title: "Moving to Trash")
        Task {
            let shower = Task {
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled { transfers.jobs.append(job) }
            }
            let r = await Task.detached(priority: .userInitiated) { Self.trashAll(urls) }.value
            shower.cancel()
            transfers.jobs.removeAll { $0.id == job.id }
            finishTrash(failed: r.failed, noTrash: r.noTrash, moved: r.moved)
        }
    }

    nonisolated private static func trashAll(_ urls: Set<URL>) -> (failed: [String], noTrash: [FileMutationItem], moved: [(original: URL, trashed: URL, identity: FileObjectIdentity?)]) {
        var failed: [String] = []
        var noTrash: [FileMutationItem] = []
        var moved: [(original: URL, trashed: URL, identity: FileObjectIdentity?)] = []
        for url in urls {
            let original = FileMutationItem(url)
            do {
                try original.verify()
                var result: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &result)
                if let result { moved.append((original: url, trashed: result as URL, identity: FileObjectIdentity(at: result as URL))) }
            } catch {
                // Network and some external volumes have no Trash; Finder offers to delete right away.
                if (error as? CocoaError)?.code == .featureUnsupported { noTrash.append(original) }
                else { failed.append("\(url.lastPathComponent): \(error.localizedDescription)") }
            }
        }
        return (failed, noTrash, moved)
    }

    private func finishTrash(failed: [String], noTrash: [FileMutationItem], moved movedItems: [(original: URL, trashed: URL, identity: FileObjectIdentity?)]) {
        var moved = movedItems
        if !noTrash.isEmpty {
            deletionPreparation?.cancel()
            pendingDelete = noTrash.sorted { $0.url.path < $1.url.path }
        }
        if !moved.isEmpty {
            var applied = moved.count
            pushUndo(moved.count == 1 ? "Move to Trash" : "Move to Trash (\(moved.count) items)", retryOnFailure: true, undo: {
                while applied > 0 {
                    let index = applied - 1
                    let m = moved[index]
                    if FileManager.default.fileExists(atPath: m.original.path) {
                        return "\"\(m.original.lastPathComponent)\" already exists."
                    }
                    do {
                        try FileObjectIdentity.require(m.identity, at: m.trashed)
                        try FileManager.default.moveItem(at: m.trashed, to: m.original)
                        moved[index].identity = FileObjectIdentity(at: m.original)
                        applied = index
                    }
                    catch { return "\(m.original.lastPathComponent): \(error.localizedDescription)" }
                }
                return nil
            }, redo: {
                while applied < moved.count {
                    let i = applied
                    do {
                        try FileObjectIdentity.require(moved[i].identity, at: moved[i].original)
                        var result: NSURL?
                        try FileManager.default.trashItem(at: moved[i].original, resultingItemURL: &result)
                        if let result {
                            moved[i].trashed = result as URL
                            moved[i].identity = FileObjectIdentity(at: result as URL)
                        }
                        applied += 1
                    } catch { return "\(moved[i].original.lastPathComponent): \(error.localizedDescription)" }
                }
                return nil
            })
            if failed.isEmpty, noTrash.isEmpty, let sound = Self.moveToTrashSound {
                AudioServicesPlaySystemSound(sound)
            }
        }
        refreshParents(of: moved.map(\.original))
        if !failed.isEmpty { alert = failed.joined(separator: "\n") }
    }

    /// Asks first, then deletes without the Trash. This cannot be undone.
    func deleteImmediately(_ urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        deletionPreparation?.cancel()
        deletionPreparation = Task { [weak self] in
            let items = await Task.detached(priority: .userInitiated) {
                urls.sorted { $0.path < $1.path }.map(FileMutationItem.init)
            }.value
            guard !Task.isCancelled else { return }
            self?.pendingDelete = items
        }
    }

    func confirmDelete() {
        guard let items = pendingDelete else { return }
        pendingDelete = nil
        // Runs in the background and shows in the toolbar progress ring like a copy.
        let job = TransferJob(title: items.count == 1 ? "Deleting \(items[0].url.lastPathComponent)" : "Deleting \(items.count) items")
        transfers.jobs.append(job)
        Task {
            var failed: [String] = []
            for (i, item) in items.enumerated() {
                job.currentName = item.url.lastPathComponent
                if let error = await Task.detached(priority: .userInitiated, operation: { Self.remove(item) }).value { failed.append(error) }
                job.fraction = Double(i + 1) / Double(items.count)
            }
            job.isFinished = true
            refreshParents(of: items.map(\.url))
            if !failed.isEmpty { alert = failed.joined(separator: "\n") }
            try? await Task.sleep(for: .seconds(1))
            transfers.jobs.removeAll { $0.id == job.id }
        }
    }

    nonisolated private static func remove(_ item: FileMutationItem) -> String? {
        let fm = FileManager.default
        let staged = item.url.deletingLastPathComponent().appending(path: ".filetor-\(UUID().uuidString)", directoryHint: .notDirectory)
        do {
            try item.verify()
            try fm.moveItem(at: item.url, to: staged)
        } catch { return "\(item.url.lastPathComponent): \(error.localizedDescription)" }
        do {
            try item.verify(at: staged)
            try fm.removeItem(at: staged)
            return nil
        } catch {
            let removalError = error.localizedDescription
            do { try fm.moveItem(at: staged, to: item.url) }
            catch { return "\(removalError)\nCould not restore \(item.url.path) from \(staged.path): \(error.localizedDescription)" }
            return removalError
        }
    }

    func beginRename(_ urls: Set<URL>, in source: PaneModel? = nil) {
        let pane = source ?? active
        guard active === pane, pane.isFolderLocation else { return }
        if urls.count > 1 {
            renameRequest = nil
            batchRename = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            return
        }
        guard let url = urls.first else { return }
        renameText = url.lastPathComponent
        renameRequest = PaneRenameRequest(url, in: pane)
    }

    func renameRequest(in pane: PaneModel) -> PaneRenameRequest? {
        guard active === pane, let renameRequest, renameRequest.belongs(to: pane) else { return nil }
        return renameRequest
    }

    func cancelRename(_ request: PaneRenameRequest) {
        if renameRequest == request { renameRequest = nil }
    }

    func discardInactiveRename() {
        if let renameRequest, !renameRequest.belongs(to: active) { self.renameRequest = nil }
    }

    @ObservationIgnored private var batchRenameRunning = false

    func applyBatchRename(_ pairs: [(URL, String)]) {
        guard pairs.contains(where: { $0.0.lastPathComponent != $0.1 }) else { return }
        guard !batchRenameRunning else { alert = "A batch rename is already in progress."; return }
        batchRenameRunning = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> (plan: BatchRenamePlan?, error: String?) in
                do {
                    let plan = try BatchRenamePlan(pairs)
                    if let error = plan.perform() { return (nil, error) }
                    return (plan, nil)
                } catch {
                    return (nil, error.localizedDescription)
                }
            }.value
            batchRenameRunning = false
            if let plan = result.plan {
                pushUndo("Rename", retryOnFailure: true, undo: { plan.perform(undo: true) }, redo: { plan.perform() })
            }
            if let error = result.error { alert = "Rename failed: \(error)" }
            refresh()
        }
    }

    func commitRename(_ request: PaneRenameRequest, name: String) {
        guard renameRequest(in: active) == request else { cancelRename(request); return }
        renameRequest = nil
        let url = request.url
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != url.lastPathComponent else { return }
        guard !name.contains("/") else { alert = "A name cannot contain \"/\"."; return }
        let dest = url.deletingLastPathComponent().appending(path: name)
        if FileManager.default.fileExists(atPath: dest.path) {
            alert = "\"\(name)\" already exists."
            return
        }
        do {
            let identity = FileObjectIdentity(at: url)
            try FileObjectIdentity.require(identity, at: url)
            try FileManager.default.moveItem(at: url, to: dest)
            pushUndo("Rename", retryOnFailure: true, undo: {
                if FileManager.default.fileExists(atPath: url.path) { return "\"\(url.lastPathComponent)\" already exists." }
                do {
                    try FileObjectIdentity.require(identity, at: dest)
                    try FileManager.default.moveItem(at: dest, to: url)
                    return nil
                }
                catch { return error.localizedDescription }
            }, redo: {
                if FileManager.default.fileExists(atPath: dest.path) { return "\"\(dest.lastPathComponent)\" already exists." }
                do {
                    try FileObjectIdentity.require(identity, at: url)
                    try FileManager.default.moveItem(at: url, to: dest)
                    return nil
                }
                catch { return error.localizedDescription }
            })
            refreshParents(of: [url])
        } catch {
            alert = error.localizedDescription
        }
    }

    /// Files dropped onto a pane or folder (from the other pane, Drop Stack, Finder).
    /// Moves every pane that is inside the volume to Home, then ejects it off the main thread.
    func eject(_ volume: URL) {
        let prefix = volume.standardizedFileURL.path
        let home = URL(filePath: NSHomeDirectory())
        for g in groups {
            for t in g.tabs where t.currentURL.standardizedFileURL.path.hasPrefix(prefix) {
                t.navigate(to: home)
            }
        }
        DispatchQueue.global().async {
            try? NSWorkspace.shared.unmountAndEjectDevice(at: volume)
        }
    }

    func addToDropStack(_ urls: some Sequence<URL>) {
        guard isDropStackVisible() else { return }
        var seen = Set(dropStack)
        let added = urls.filter { seen.insert($0).inserted }
        if !added.isEmpty { dropStack.append(contentsOf: added) }
    }

    func dropTransfer(_ urls: [URL], into dir: URL, move: Bool) {
        let items = urls
            .filter { $0 != dir && !(move && $0.deletingLastPathComponent() == dir) }
            .map { (src: $0, dstDir: dir) }
        transfers.start(items: items, move: move)
    }

    func transferIntoActivePane(_ urls: [URL], move: Bool) {
        guard let dir = active.fileDirectory else { return }
        dropTransfer(urls, into: dir, move: move)
    }

    func transfer(_ urls: Set<URL>, move: Bool) {
        guard !urls.isEmpty else { return }
        guard dual else {
            alert = "Open the second pane to copy or move between panes."
            return
        }
        guard let directories = filePaneDirectories else { return }
        let dst = activeIndex == 0 ? directories.right : directories.left
        dropTransfer(urls.sorted { $0.lastPathComponent < $1.lastPathComponent }, into: dst, move: move)
    }
}

extension KeyEquivalent {
    static let f2 = KeyEquivalent(Character(UnicodeScalar(NSF2FunctionKey)!))
    static let f5 = KeyEquivalent(Character(UnicodeScalar(NSF5FunctionKey)!))
    static let f6 = KeyEquivalent(Character(UnicodeScalar(NSF6FunctionKey)!))
    static let f9 = KeyEquivalent(Character(UnicodeScalar(NSF9FunctionKey)!))
}
