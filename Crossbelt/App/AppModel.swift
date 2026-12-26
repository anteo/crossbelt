import AudioToolbox
import Darwin
import SwiftUI
import Observation
import UniformTypeIdentifiers

struct SyncBatchState {
    var remaining: Int
    var records: [TransferRecord] = []
    var trashed: [(original: URL, trashed: URL, identity: FileObjectIdentity?)] = []
}

struct UndoStep {
    struct DropStackRemoval {
        let entries: [(offset: Int, element: URL)]
        let selection: Set<URL>
    }

    struct DropStackMove {
        weak var stack: AppModel?
        let removal: DropStackRemoval
        let sources: [ObjectIdentifier: [URL]]

        func apply(_ actions: [FileUndoWork.Action], undoing: Bool) {
            guard let stack else { return }
            let affected = Set(actions.flatMap { sources[ObjectIdentifier($0)] ?? [] })
            let entries = removal.entries.filter { entry in
                affected.contains(entry.element) && (FileObjectIdentity(at: entry.element) != nil) == undoing
            }
            if undoing {
                stack.restoreDropStack(DropStackRemoval(entries: entries, selection: removal.selection))
            } else {
                _ = stack.takeDropStackEntries(Set(entries.map(\.element)))
            }
        }
    }

    enum Action {
        case files(FileUndoWork)
        case dropStack(DropStackRemoval)
    }

    let title: String
    let retryOnFailure: Bool
    let action: Action
    var dropStackMove: DropStackMove? = nil

    var work: FileUndoWork {
        if case .files(let work) = action { return work }
        return FileUndoWork(actions: [])
    }
}

enum UndoFailureChoice { case retry, skip, stop }

struct UndoFailure: Identifiable {
    let id = UUID()
    let attemptID: UUID
    let undoing: Bool
    let operation: String
    let item: FileErrorItem?
    let message: String
    let canRetry: Bool
    let completed: Int
    let skipped: Int
    let total: Int
}

private struct UndoAttempt {
    let id = UUID()
    let step: UndoStep
    let undoing: Bool
    // The next action is always last. Completed actions are kept in execution order.
    var remaining: [FileUndoWork.Action]
    var completed: [FileUndoWork.Action] = []
    var skipped = 0

    init(step: UndoStep, undoing: Bool) {
        self.step = step
        self.undoing = undoing
        remaining = undoing ? step.work.actions : Array(step.work.actions.reversed())
    }

    func historyStep(for actions: [FileUndoWork.Action]) -> UndoStep? {
        guard !actions.isEmpty else { return nil }
        return UndoStep(title: step.title, retryOnFailure: step.retryOnFailure, action: .files(FileUndoWork(actions: actions)),
                        dropStackMove: step.dropStackMove)
    }
}

struct PaneRenameRequest: Equatable {
    let id = UUID()
    let paneID: UUID
    let generation: Int
    let viewMode: Int
    let url: URL
    let defaultExtension: String?

    init(_ url: URL, in pane: PaneModel, defaultExtension: String? = nil) {
        paneID = pane.id
        generation = pane.navigationGeneration
        viewMode = pane.viewMode
        self.url = url
        self.defaultExtension = defaultExtension
    }

    func belongs(to pane: PaneModel) -> Bool {
        pane.id == paneID && pane.isCurrentFileView(generation, mode: viewMode)
    }
}

struct NewFolderRequest: Equatable {
    let paneID: UUID
    let generation: Int
    let directory: URL
}

@Observable
final class PaneGroup {
    var tabs: [PaneModel]

    init(fileSystems: FileSystems, opening request: FileWindowRequest? = nil) {
        tabs = [PaneModel(url: request?.folder, selecting: request?.selection, fileSystems: fileSystems)]
    }
    var selected = 0 {
        didSet { if selected != oldValue { tabSelectionRevision &+= 1 } }
    }
    private(set) var tabSelectionRevision = 0

    var current: PaneModel { tabs[min(selected, tabs.count - 1)] }

    func newTab(at url: URL? = nil, selecting child: URL? = nil) {
        tabs.append(PaneModel(url: url ?? current.currentURL, selecting: child, fileSystems: current.fileSystems))
        selected = tabs.count - 1
    }

    func close(at index: Int) {
        guard tabs.count > 1, tabs.indices.contains(index) else { return }
        tabs.remove(at: index)
        if index < selected { selected -= 1 }
        selected = min(selected, tabs.count - 1)
    }

    func moveTab(_ id: UUID, onto targetID: UUID) -> Bool {
        guard id != targetID,
              let source = tabs.firstIndex(where: { $0.id == id }),
              let destination = tabs.firstIndex(where: { $0.id == targetID }) else { return false }

        let selectedTab = current
        var reordered = tabs
        let tab = reordered.remove(at: source)
        reordered.insert(tab, at: destination)
        tabs = reordered
        selected = reordered.firstIndex { $0 === selectedTab } ?? destination
        return true
    }
}

@Observable
final class AppModel {
    private struct WindowReference {
        weak var model: AppModel?
    }
    private static var windows: [WindowReference] = []

    static func releaseRemoteConnectionsForTermination() {
        for window in windows.compactMap(\.model) { window.releaseRemoteConnections() }
    }

    let fileSystems: FileSystems
    let archiveBackend: any ArchiveBackend
    let syncHistory: SyncHistory
    let groups: [PaneGroup]
    @ObservationIgnored var openFileWindow: ((FileWindowRequest) -> Void)?
    var activeIndex = 0
    private var showsBothPanes = UserDefaults.standard.object(forKey: "startDual") as? Bool ?? true
    private var expandedGalleryTabID: UUID?
    var dual: Bool {
        get { showsBothPanes && !isGalleryExpanded }
        set {
            expandedGalleryTabID = nil
            showsBothPanes = newValue
            if !newValue, activeIndex != 0 {
                activeIndex = 0
                active.contentFocusRequest += 1
            }
        }
    }
    var visiblePaneIndices: Range<Int> { dual ? groups.indices : activeIndex..<(activeIndex + 1) }
    var visibleGroups: ArraySlice<PaneGroup> { groups[visiblePaneIndices] }
    let transfers: TransferManager
    let toolbarModel = ToolbarModel()
    var sidebarVisibility: NavigationSplitViewVisibility =
        (UserDefaults.standard.object(forKey: "showSidebar") as? Bool ?? true) ? .all : .detailOnly

    var showCustomize = false
    var showSettings = false
    var showWhatsNew = false
    var showQuickSelect = false
    /// Page to open when Settings is shown from somewhere else (nil = the last one).
    var settingsPage: SettingsPage?
    var showShortcuts = false
    var showSearchOptions = false
    var filterFocusRequest = 0

    func activateSearch() {
        guard let directory = active.fileDirectory, fileSystems.allows(.list, at: directory) else { return }
        showPalette = false
        showGoTo = false
        showQuickSelect = false
        showSearchOptions = false
        filterFocusRequest += 1
    }

    func toggleQuickSelect() {
        if showQuickSelect {
            dismissFileOverlay(\.showQuickSelect)
            return
        }
        showPalette = false
        showGoTo = false
        showSearchOptions = false
        showQuickSelect = true
    }

    var showGoTo = false {
        didSet { if showGoTo != oldValue { goToSession = UUID() } }
    }
    @ObservationIgnored private(set) var goToSession = UUID()
    /// The detailed list of running and failed transfers.
    var showTransfers = false
    var transfersPinned = false
    @ObservationIgnored private var transfersOpenedAutomatically = false
    @ObservationIgnored weak var transfersToolbarAnchor: NSView?
    private var prefersSidebarTransfers = UserDefaults.standard.bool(forKey: "transfersInSidebar")

    var showsSidebarTransfers: Bool {
        guard !showTransfers, sidebarVisibility != .detailOnly else { return false }
        let jobs = transfers.visibleJobs
        if prefersSidebarTransfers { return jobs.contains { !$0.isFinished || !$0.failedFiles.isEmpty } }
        // Trash, archives and other background actions report progress without opening the detailed window.
        return jobs.contains { $0.itemCount == 0 && !$0.isFinished }
    }

    func openTransfers(automatically: Bool = false) {
        guard !automatically || !showTransfers else { return }
        transfersOpenedAutomatically = automatically
        showTransfers = true
    }

    func closeAutomaticTransfers() {
        if transfersOpenedAutomatically { closeTransfers() }
    }

    func moveTransfersToSidebar() {
        guard !transfersPinned else { return }
        prefersSidebarTransfers = true
        UserDefaults.standard.set(true, forKey: "transfersInSidebar")
        sidebarVisibility = .all
        closeTransfers()
    }

    func closeTransfers(fromCloseButton: Bool = false) {
        guard fromCloseButton || !transfersPinned else { return }
        showTransfers = false
        transfersPinned = false
        transfersOpenedAutomatically = false
    }

    func expandSidebarTransfers() {
        prefersSidebarTransfers = false
        UserDefaults.standard.set(false, forKey: "transfersInSidebar")
        openTransfers()
    }

    func openGoTo() {
        showPalette = false
        showQuickSelect = false
        showSearchOptions = false
        goToPrefill = nil
        showGoTo = true
    }
    /// Text the Go to / Connect popup starts with (nil = the current folder).
    var goToPrefill: String?
    /// Opens Go to with an SMB address prefix.
    func openConnect() {
        showPalette = false
        showQuickSelect = false
        showSearchOptions = false
        goToPrefill = "smb://"
        showGoTo = true
    }
    var showPalette = false
    private(set) var paletteDropStackSelection: [URL]?

    func toggleCommandPalette(dropStackSelection: [URL]?) {
        if !showPalette { paletteDropStackSelection = dropStackSelection }
        showQuickSelect = false
        showSearchOptions = false
        showPalette.toggle()
    }
    var showConnect = false
    let favorites = FavoritesStore.shared
    let connections = ConnectionStore.shared
    let connectionSessions = ConnectionSessions()
    var connectionSheet: ConnectionSheetRequest?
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
    var updater: UpdateChecker { .shared }
    var dropStack: [URL] = [] {
        didSet {
            dropStackSelection.formIntersection(dropStack)
            if dropStack.isEmpty { dropStackScrollOffset = 0 }
        }
    }
    var dropStackSelection: Set<URL> = []
    @ObservationIgnored var dropStackScrollOffset: CGFloat = 0
    private(set) var dropStackOpen = false
    private(set) var dropStackPinned = false
    private(set) var dropStackOpenedForDrag = false
    private(set) var dropStackFocusRequest = 0
    private(set) var dropStackRevealRequest: UUID?
    @ObservationIgnored private var dropStackPresentation = 0
    @ObservationIgnored weak var dropStackToolbarAnchor: NSView?

    func selectAllInDropStack() {
        dropStackSelection = Set(dropStack)
        dropStackFocusRequest += 1
    }

    func removeFromDropStack(_ urls: Set<URL>, clearing: Bool = false) {
        guard let removal = takeDropStackEntries(urls) else { return }
        let title = clearing ? L10n.text("Clear Drop Stack") : L10n.text("Remove from Drop Stack")
        pushUndo(UndoStep(title: title, retryOnFailure: false, action: .dropStack(removal)))
    }

    fileprivate func takeDropStackEntries(_ urls: Set<URL>) -> UndoStep.DropStackRemoval? {
        let entries = dropStack.enumerated().filter { urls.contains($0.element) }
        guard !entries.isEmpty else { return nil }
        let removal = UndoStep.DropStackRemoval(entries: entries, selection: dropStackSelection.intersection(urls))
        dropStack.removeAll { urls.contains($0) }
        return removal
    }

    fileprivate func restoreDropStack(_ removal: UndoStep.DropStackRemoval) {
        guard !removal.entries.isEmpty else { return }
        var restored = dropStack
        var existing = Set(dropStack)
        for (offset, url) in removal.entries where existing.insert(url).inserted {
            restored.insert(url, at: min(offset, restored.count))
        }
        dropStack = restored
        dropStackSelection.formUnion(removal.selection.intersection(removal.entries.map(\.element)))
    }

    func showDropStack(forDrag: Bool = false) {
        if forDrag, dropStackOpen { return }
        if !dropStackOpen { dropStackPresentation += 1 }
        dropStackOpenedForDrag = forDrag
        dropStackOpen = true
    }

    func toggleDropStackPin() {
        dropStackPinned.toggle()
        if dropStackPinned { dropStackOpenedForDrag = false }
    }

    func closeDropStack(fromCloseButton: Bool = false) {
        guard fromCloseButton || !dropStackPinned else { return }
        dropStackPinned = false
        dropStackOpenedForDrag = false
        dropStackOpen = false
        dropStackRevealRequest = nil
    }

    func consumeDropStackReveal(_ request: UUID) -> Bool {
        guard dropStackRevealRequest == request else { return false }
        dropStackRevealRequest = nil
        return true
    }

    func finishDropStackDrag() {
        if dropStackOpenedForDrag { closeDropStack() }
    }

    /// The favorite being dragged out of the sidebar (set while the drag lasts).
    var draggingFavorite: URL?

    func removeDraggedFavorite(_ url: URL) {
        draggingFavorite = nil
        withAnimation(.easeInOut(duration: 0.22)) { favorites.remove(url) }
    }
    var alert: String?
    struct DeleteRequest {
        let id = UUID()
        let items: [FileMutationItem]
        var updateSelection: ((Set<URL>) -> Void)? = nil
    }
    var pendingDelete: DeleteRequest?
    @ObservationIgnored private var deletionPreparation: Task<Void, Never>?
    /// Images in the Optimize dialog.
    var optimizeURLs: [URL]?
    /// New Project Folder dialog.
    var projectDialog = false
    /// Saved search being created or edited; nil when the dialog is closed.
    var savedSearchDialog: SavedSearch?
    /// Folder being archived; nil when the dialog is closed.
    var archiveFolder: URL?
    var duplicateSearch: DuplicateSearch?
    var externalToolOutputs: [ExternalToolOutput] = []
    /// Space on a folder or archive: list of what is inside.
    var spacePreview: URL?
    var showFolderAccess = false
    var sync: SyncSession?
    private(set) var renameRequest: PaneRenameRequest?
    var renameText = ""
    private(set) var newFolderRequest: NewFolderRequest?
    var newFolderName = ""
    var canSubmitNewFolderName: Bool {
        FileSystems.validName(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    /// Steps that ⌘Z can undo, and steps that ⇧⌘Z can do again (newest last).
    private(set) var undoSteps: [UndoStep] = []
    private(set) var redoSteps: [UndoStep] = []
    /// Transfers that belong to one Synchronize run; they become a single undo step.
    @ObservationIgnored var syncBatches: [UUID: SyncBatchState] = [:]
    @ObservationIgnored private var undoAttempt: UndoAttempt?
    @ObservationIgnored private var pendingUndoSteps: [UndoStep] = []
    private(set) var undoFailure: UndoFailure?
    private(set) var resolvingUndoFailure = false
    var undoTitle: String? { undoSteps.last.map { L10n.format("Undo %@", $0.title) } }
    var redoTitle: String? { redoSteps.last.map { L10n.format("Redo %@", $0.title) } }

    func pushUndo(_ title: String, retryOnFailure: Bool = false, work: FileUndoWork,
                  dropStackMove: UndoStep.DropStackMove? = nil) {
        pushUndo(UndoStep(title: title, retryOnFailure: retryOnFailure, action: .files(work), dropStackMove: dropStackMove))
    }

    private func pushUndo(_ step: UndoStep) {
        if undoAttempt != nil { pendingUndoSteps.append(step) }
        else { appendUndoSteps([step]) }
    }

    private func appendUndoSteps(_ steps: [UndoStep]) {
        guard !steps.isEmpty else { return }
        undoSteps.append(contentsOf: steps)
        if undoSteps.count > 50 { undoSteps.removeFirst(undoSteps.count - 50) }
        redoSteps.removeAll()
    }

    private var textFieldHasFocus: Bool { NSApp.keyWindow?.firstResponder is NSTextView }

    /// ⌘Z takes back the last operation when focus is outside a text field.
    func undo() { requestHistoryStep(undoing: true) }
    func redo() { requestHistoryStep(undoing: false) }

    private func requestHistoryStep(undoing: Bool) {
        if textFieldHasFocus {
            NSApp.sendAction(Selector(undoing ? "undo:" : "redo:"), to: nil, from: nil)
            return
        }
        performHistoryStep(undoing: undoing)
    }

    func performHistoryStep(undoing: Bool) {
        guard undoAttempt == nil else { return }
        guard let step = undoing ? undoSteps.popLast() : redoSteps.popLast() else {
            NSSound.beep()
            return
        }
        if case .dropStack(let removal) = step.action {
            if undoing {
                restoreDropStack(removal)
                redoSteps.append(step)
            } else {
                let removed = Set(removal.entries.map(\.element))
                dropStack.removeAll { removed.contains($0) }
                undoSteps.append(step)
            }
            return
        }
        undoAttempt = UndoAttempt(step: step, undoing: undoing)
        runUndoAttempt()
    }

    func resolveUndoFailure(_ id: UUID, choice: UndoFailureChoice) {
        guard let failure = undoFailure, failure.id == id, !resolvingUndoFailure else { return }
        switch choice {
        case .retry:
            guard failure.canRetry else { return }
        case .skip:
            undoAttempt?.remaining.removeLast()
            undoAttempt?.skipped += 1
        case .stop:
            // An action that may have failed partway cannot be put back into the retryable history.
            if !failure.canRetry { undoAttempt?.remaining.removeLast() }
            finishUndoAttempt()
            return
        }
        resolvingUndoFailure = true
        runUndoAttempt()
    }

    private func runUndoAttempt() {
        guard let attempt = undoAttempt else { return }
        let actions = attempt.remaining
        let undoing = attempt.undoing
        let title = L10n.format(undoing ? "Undoing %@" : "Redoing %@", attempt.step.title)
        Task {
            let result = await transfers.trackOperation(title) {
                await Task.detached(priority: .userInitiated) { () -> (completed: Int, error: String?, item: FileErrorItem?) in
                    for (index, action) in actions.reversed().enumerated() {
                        if let error = action.perform(undoing: undoing) {
                            return (index, error, action.describe(undoing: undoing))
                        }
                    }
                    return (actions.count, nil, nil)
                }.value
            }
            guard var current = undoAttempt, current.id == attempt.id else { return }
            let completed = Array(current.remaining.suffix(result.completed).reversed())
            current.step.dropStackMove?.apply(completed, undoing: undoing)
            current.completed.append(contentsOf: completed)
            current.remaining.removeLast(result.completed)
            undoAttempt = current
            if let error = result.error {
                undoFailure = UndoFailure(attemptID: current.id, undoing: undoing, operation: current.step.title,
                                          item: result.item, message: error,
                                          canRetry: current.step.retryOnFailure, completed: current.completed.count,
                                          skipped: current.skipped, total: current.step.work.actions.count)
                resolvingUndoFailure = false
                refresh()
            } else {
                finishUndoAttempt()
            }
        }
    }

    private func finishUndoAttempt() {
        guard let attempt = undoAttempt else { return }
        undoAttempt = nil
        undoFailure = nil
        resolvingUndoFailure = false
        if attempt.undoing {
            if let pending = attempt.historyStep(for: attempt.remaining) { undoSteps.append(pending) }
            if let done = attempt.historyStep(for: Array(attempt.completed.reversed())) { redoSteps.append(done) }
        } else {
            if let pending = attempt.historyStep(for: Array(attempt.remaining.reversed())) { redoSteps.append(pending) }
            if let done = attempt.historyStep(for: attempt.completed) { undoSteps.append(done) }
        }
        appendUndoSteps(pendingUndoSteps)
        pendingUndoSteps.removeAll()
        refresh()
    }

    init(fileSystems: FileSystems = .shared, archiveBackend: any ArchiveBackend = ArchiveBackendRouter(),
         syncHistory: SyncHistory = .shared, opening request: FileWindowRequest? = nil) {
        self.fileSystems = fileSystems
        self.archiveBackend = archiveBackend
        self.syncHistory = syncHistory
        groups = [PaneGroup(fileSystems: fileSystems, opening: request), PaneGroup(fileSystems: fileSystems)]
        transfers = TransferManager(fileSystems: fileSystems)
        transfers.onShowDetails = { [weak self] in
            guard let self, !self.prefersSidebarTransfers else { return }
            self.openTransfers(automatically: true)
        }
        transfers.onFinished = { [weak self] folders in self?.refresh(in: folders) }
        transfers.onCompleted = { [weak self] move, records, batch in self?.recordTransferUndo(move: move, records: records, batch: batch) }
        Self.windows.removeAll { $0.model == nil }
        Self.windows.append(WindowReference(model: self))
        // Only the first window restores the saved folders; windows opened later start fresh.
        if Self.sessionOwner == nil {
            Self.sessionOwner = self
            if request == nil { sessionRestore = .pending }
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

    nonisolated struct RestoredFolderTab: Sendable {
        let index: Int
        let url: URL
        let columns: [URL]
        let activeColumn: Int?

        init?(index: Int, path: String, columnPaths: [String], activeColumn: Int?) {
            func folder(at path: String) -> URL? {
                var isDirectory: ObjCBool = false
                guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                      isDirectory.boolValue else { return nil }
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            guard let url = folder(at: path) else { return nil }
            self.index = index
            self.url = url
            var columns: [URL] = []
            for path in columnPaths {
                guard let child = folder(at: path) else { break }
                let parent = (columns.last ?? url).resolvingSymlinksInPath()
                let childParent = child.deletingLastPathComponent().resolvingSymlinksInPath()
                guard FileReference(parent).sameLocation(as: childParent) else { break }
                columns.append(child)
            }
            self.columns = columns
            let column = activeColumn ?? (columns.isEmpty ? -1 : columns.count)
            self.activeColumn = column >= 0 ? min(column, columns.count) : nil
        }
    }

    /// Saves the open folders and tabs of both panes (restored on next launch).
    func saveSession() {
        // With several windows, one of them owns the saved session (the first one, or whichever saves after it was closed).
        if Self.sessionOwner == nil { Self.sessionOwner = self }
        guard Self.sessionOwner === self, sessionRestore == .finished else { return }
        let columnViews = groups.map { group in
            group.tabs.map { pane -> (paths: [String], active: Int) in
                guard pane.currentURL.isFileURL, pane.isFolderLocation,
                      pane.fileContent == .folder, pane.viewMode == 2 else { return ([], -1) }
                return (pane.columns.chain.map(\.path), pane.columns.activeColumn)
            }
        }
        let data: [String: Any] = [
            "tabs": groups.map { $0.tabs.map { $0.currentURL.isFileURL ? $0.currentURL.path : NSHomeDirectory() } },
            "columns": columnViews.map { $0.map { $0.paths } },
            "activeColumns": columnViews.map { $0.map { $0.active } },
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
        let columns = data["columns"] as? [[[String]]] ?? []
        let activeColumns = data["activeColumns"] as? [[Int]] ?? []
        let initialActiveIndex = activeIndex
        let initialSessions = groups.map { group in
            (tabs: group.tabs.map(\.id), url: group.current.currentURL)
        }
        let restored = await Task.detached(priority: .userInitiated) {
            tabs.enumerated().map { groupIndex, paths in
                let chains = columns.indices.contains(groupIndex) ? columns[groupIndex] : []
                let active = activeColumns.indices.contains(groupIndex) ? activeColumns[groupIndex] : []
                return paths.enumerated().compactMap { index, path in
                    RestoredFolderTab(index: index, path: path,
                                      columnPaths: chains.indices.contains(index) ? chains[index] : [],
                                      activeColumn: active.indices.contains(index) ? active[index] : nil)
                }
            }
        }.value
        guard !Task.isCancelled else { return }

        for (i, tabs) in restored.enumerated() {
            let group = groups[i]
            let initial = initialSessions[i]
            guard !tabs.isEmpty, group.tabs.map(\.id) == initial.tabs,
                  group.current.currentURL == initial.url, group.current.isFolderLocation,
                  group.current.tagFilter == nil else { continue }
            group.tabs = tabs.map { tab in
                let pane = PaneModel(url: tab.url, fileSystems: fileSystems)
                if let column = tab.activeColumn { pane.restoreColumnView(folders: tab.columns, activeColumn: column) }
                return pane
            }
            let sel = i < selected.count ? selected[i] : 0
            group.selected = tabs.firstIndex { $0.index >= sel } ?? (tabs.count - 1)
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

    var isGalleryExpanded: Bool {
        guard let expandedGalleryTabID else { return false }
        let pane = active
        return pane.id == expandedGalleryTabID && pane.viewMode == PaneModel.galleryViewMode
            && !(pane.location is NetworkPane)
    }

    func setViewMode(_ mode: Int, in pane: PaneModel) {
        guard pane.viewMode != mode else { return }
        if pane === active {
            let expandsGallery = mode == PaneModel.galleryViewMode && dual && !(pane.location is NetworkPane)
            expandedGalleryTabID = expandsGallery ? pane.id : nil
        }
        pane.viewMode = mode
    }

    /// Also discard the expansion when navigation or a tab change takes the pane out of Gallery View.
    func endInactiveGalleryExpansion() {
        if !isGalleryExpanded { expandedGalleryTabID = nil }
    }

    var comparisonDirectories: (left: URL, right: URL)? {
        guard dual, let left = groups[0].current.fileDirectory,
              let right = groups[1].current.fileDirectory,
              fileSystems.allows(.listTree, at: left), fileSystems.allows(.listTree, at: right) else { return nil }
        return (left, right)
    }

    func transferDestination(from pane: PaneModel) -> URL? {
        otherPane(from: pane)?.fileWriteDirectory
    }

    func otherPane(from pane: PaneModel) -> PaneModel? {
        guard dual, let index = groups.firstIndex(where: { $0.current === pane }) else { return nil }
        return groups[1 - index].current
    }

    func openFolderInOtherPane(_ folder: URL, from pane: PaneModel) {
        guard let index = groups.firstIndex(where: { $0.current === pane }),
              fileSystems.allows(.list, at: folder) else { return }
        dual = true
        groups[1 - index].current.navigate(to: folder)
    }

    func focusOtherPane(from pane: PaneModel) -> Bool {
        guard dual, let index = groups.firstIndex(where: { $0.current === pane }) else { return false }
        activeIndex = index == 0 ? 1 : 0
        return focusActivePane()
    }

    func focusActivePane() -> Bool {
        guard canFocusContent(of: active) else { return false }
        if let panel = NSApp.keyWindow as? DropStackWindow, panel.app === self {
            panel.parent?.makeKeyAndOrderFront(nil)
        }
        active.contentFocusRequest += 1
        return true
    }

    func focusDropStack(from pane: PaneModel) -> Bool {
        guard active === pane else { return false }
        showDropStack()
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
        if let index = visiblePaneIndices.first(where: { groups[$0].current === pane }), activeIndex != index {
            activeIndex = index
        }
    }

    func focusContent(of pane: PaneModel) {
        if pane.quickFileFind != nil { pane.quickFileFind = nil }
        activate(pane)
        if canFocusContent(of: pane) { pane.contentFocusRequest += 1 }
    }

    func canFocusContent(of pane: PaneModel) -> Bool {
        active === pane && !showGoTo && !showPalette && (!showTransfers || transfersPinned) && !showSettings && !showQuickSelect
            && !hasFileDialog
    }

    var modalRenameRequest: PaneRenameRequest? {
        active.usesFileTable ? nil : renameRequest(in: active)
    }

    var hasFileDialog: Bool {
        alert != nil || pendingDelete != nil || modalRenameRequest != nil || newFolderRequest != nil
    }

    func dismissFileDialog() {
        if alert != nil { alert = nil }
        else if pendingDelete != nil { pendingDelete = nil }
        else if let request = modalRenameRequest { cancelRename(request) }
        else { cancelNewFolder(); return }
        restoreFileDialogFocus()
    }

    func restoreFileDialogFocus() {
        DispatchQueue.main.async {
            _ = self.focusActivePane()
        }
    }

    func handlePaneFocusShortcut(_ event: NSEvent, from pane: PaneModel, isEditing: Bool = false) -> Bool {
        guard canFocusContent(of: pane),
              let command = CommandCatalog.command(for: event, scope: .pane),
              command.isPaneFocusCommand else { return false }
        let context = CommandContext(app: self, sourcePane: pane)
        guard command.canRun(in: context) else { return false }
        if isEditing { return dual && command.id == "switchPane" && event.isUnmodifiedTab }
        return event.isARepeat || command.perform(in: context)
    }

    func newTab(in pane: PaneModel, at url: URL? = nil, selecting child: URL? = nil) {
        guard let group = groups.first(where: { $0.current === pane }) else { return }
        group.newTab(at: url, selecting: child)
        focusContent(of: group.current)
    }

    func reloadActivePane() {
        active.reloadCurrentLocation()
    }

    @discardableResult
    func openFileSystem(_ provider: any FileSystemProvider, backedBy item: URL? = nil, in pane: PaneModel) -> Bool {
        let root = provider.root
        guard groups.contains(where: { $0.tabs.contains { $0 === pane } }),
              provider.capabilities(at: FileReference(root)).contains(.list),
              fileSystems.register(provider, backedBy: item) else { return false }
        pane.navigate(to: root)
        return true
    }

    @discardableResult
    func closeFileSystem(at root: URL) -> Bool {
        let backingItem = fileSystems.backingItem(for: root)
        let provider = fileSystems.connectedProvider(at: root)
        guard fileSystems.unregister(root) else { return false }
        if let provider { Task { await provider.disconnect() } }
        RemoteFileCopies.shared.finish(at: root)
        Self.windows.removeAll { $0.model == nil }
        for window in Self.windows.compactMap(\.model) where window.fileSystems === fileSystems {
            window.fileSystemDidClose(at: root, backedBy: backingItem)
        }
        return true
    }

    private func fileSystemDidClose(at root: URL, backedBy backingItem: URL?) {
        transfers.archivePasswords.cancel(at: root)
        for job in transfers.jobs where !job.isFinished && job.items.contains(where: {
            FileReference($0.src).root == root || FileReference($0.dstDir).root == root
        }) {
            transfers.cancel(job)
        }
        for pane in groups.flatMap(\.tabs) {
            pane.fileSystemClosed(at: root, backedBy: backingItem)
        }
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
            case .mounted(let url, let address):
                self.connectionSessions.recordMount(url, requested: address, in: self.connections)
                pane.navigate(to: url)
            case .failed(let diagnostic): self.alert = diagnostic.report
            case .noMountPoint: break
            }
        }
    }

    func copyPath() {
        guard let directory = active.fileDirectory else { return }
        let sel = activeFileSelection
        let paths = (sel.isEmpty ? [directory] : Array(sel)).map {
            $0.isFileURL ? $0.path : $0.absoluteString
        }.sorted()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
    }

    // MARK: More actions

    func openSelection() { openFiles(activeFileSelection, in: active) }

    func openFiles(_ urls: Set<URL>, in pane: PaneModel) {
        pane.open(urls, openArchive: { openArchive($0, in: pane) }) { item in
            Task { [weak self] in
                guard let self else { return }
                do {
                    let copy = try await remoteCopy(for: item)
                    if !NSWorkspace.shared.open(copy.url) {
                        let chooser = NSOpenPanel()
                        chooser.allowedContentTypes = [.application]
                        chooser.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
                        chooser.prompt = L10n.text("Open")
                        if chooser.runModal() == .OK, let application = chooser.url {
                            open([FileItem(url: copy.url)], with: application)
                        }
                    }
                } catch {
                    if !(error is CancellationError) { alert = error.localizedDescription }
                }
            }
        }
    }

    func remoteCopy(for item: FileItem) async throws -> LocalFileWorkspace.ExportedCopy {
        func copy() async throws -> LocalFileWorkspace.ExportedCopy {
            try await RemoteFileCopies.shared.copy(for: item, using: fileSystems, transfers: transfers,
                                                   saved: { [weak self] url in self?.refreshParents(of: [url]) },
                                                   report: { [weak self] message in self?.alert = message })
        }
        if let title = fileSystems.stagedFilePresentation(at: item.url).prepareTitle {
            return try await transfers.trackOperation(title, operation: copy)
        }
        return try await copy()
    }

    func openProjectFolder() {
        guard let directory = active.fileWriteDirectory, fileSystems.nativeURL(at: directory) != nil,
              fileSystems.allows(.createDirectory, at: directory) else { return }
        projectDialog = true
    }

    func openNewSavedSearch() {
        guard active.searchScopeDirectory != nil else { return }
        savedSearchDialog = SavedSearch(usesCurrentFolder: true)
    }

    func newFile() { createItem(folder: false) }

    func newFolder() {
        let pane = active
        guard let directory = pane.fileWriteDirectory, fileSystems.allows(.createDirectory, at: directory) else { return }
        if !pane.isFlatView, fileSystems.canRenameNewFolder(in: directory) {
            createItem(folder: true)
        } else {
            newFolderName = ""
            newFolderRequest = NewFolderRequest(paneID: pane.id, generation: pane.navigationGeneration, directory: directory)
        }
    }

    func groupingDirectory(for items: [FileItem]) -> URL? {
        guard let directory = items.first?.url.deletingLastPathComponent(),
              fileSystems.nativeURL(at: directory) != nil,
              fileSystems.allows(.createDirectory, at: directory),
              items.allSatisfy({ item in
                  fileSystems.nativeURL(at: item.url) != nil &&
                      FileReference(directory).sameLocation(as: item.url.deletingLastPathComponent())
              }),
              fileSystems.allowsTransfer(items.map(\.url), to: nil, move: true) else { return nil }
        return directory
    }

    func newFolder(containing items: [FileItem], in pane: PaneModel) {
        guard let directory = groupingDirectory(for: items) else { return }
        let urls = Set(items.map(\.url))
        let generation = pane.navigationGeneration
        let title = L10n.text("New Folder with Selection")
        Task { [weak pane] in
            do {
                let folder = try await fileSystems.create(in: directory, folder: true)
                let creation = Self.createdSteps(folder, emptyFolderOnly: true)
                let sources = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                guard fileSystems.allowsTransfer(sources, to: folder.url, move: true) else {
                    pushUndo(title, retryOnFailure: true, work: creation)
                    refresh(in: [FileReference(directory)])
                    alert = L10n.text("The selected items could not be moved into the new folder.")
                    return
                }
                transfers.start(items: sources.map { (src: $0, dstDir: folder.url) }, move: true,
                                registerUndo: { [weak self, weak pane] records in
                    guard let self else { return }
                    self.pushUndo(title, retryOnFailure: true,
                                  work: FileUndoWork(actions: creation.actions + Self.transferUndoWork(records).actions))
                    guard records.count == sources.count, let pane, self.active === pane,
                          pane.navigationGeneration == generation, pane.selection.isSubset(of: urls),
                          let currentDirectory = pane.fileWriteDirectory,
                          FileReference(directory).sameLocation(as: currentDirectory) else { return }
                    if pane.isFlatView { pane.viewMode = 0 }
                    if !pane.filter.isEmpty, !folder.url.lastPathComponent.localizedCaseInsensitiveContains(pane.filter) {
                        pane.filter = ""
                    }
                    pane.addCreated(folder.url)
                    self.beginRename([folder.url], in: pane)
                })
            } catch {
                alert = error.localizedDescription
            }
        }
    }

    func cancelNewFolder() {
        guard newFolderRequest != nil else { return }
        newFolderRequest = nil
        restoreFileDialogFocus()
    }

    func confirmNewFolder(_ request: NewFolderRequest) {
        guard newFolderRequest == request, canSubmitNewFolderName else { return }
        cancelNewFolder()
        let pane = active
        guard pane.id == request.paneID, pane.navigationGeneration == request.generation,
              pane.fileWriteDirectory == request.directory else { return }
        createItem(folder: true, named: newFolderName.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func createItem(folder: Bool, named name: String? = nil) {
        let pane = active
        guard let directory = pane.fileWriteDirectory,
              fileSystems.allows(folder ? .createDirectory : .createFile, at: directory) else { return }
        let generation = pane.navigationGeneration
        Task { [weak self, weak pane, fileSystems] in
            do {
                let item = try await fileSystems.create(in: directory, folder: folder, named: name)
                guard let self else { return }
                if fileSystems.nativeURL(at: item.url) != nil {
                    self.pushUndo(folder ? L10n.text("New Folder") : L10n.text("New File"), retryOnFailure: true, work: Self.createdSteps(item))
                }
                self.refresh(in: [FileReference(directory)])
                guard let pane, pane.navigationGeneration == generation, pane.fileWriteDirectory == directory else { return }
                let isActive = self.active === pane
                if !folder, isActive, !pane.filter.isEmpty, !item.url.lastPathComponent.localizedCaseInsensitiveContains(pane.filter) {
                    pane.filter = ""
                }
                pane.addCreated(item.url)
                if isActive, name == nil {
                    self.beginRename([item.url], in: pane, defaultExtension: folder ? nil : item.url.pathExtension)
                }
            } catch let error as CocoaError where error.code == .fileWriteFileExists && name != nil {
                self?.alert = L10n.text("An item with this name already exists.")
            } catch {
                self?.alert = error.localizedDescription
            }
        }
    }

    func duplicate(_ urls: Set<URL>) {
        guard let directory = active.fileWriteDirectory else { return }
        dropTransfer(urls.sorted { $0.lastPathComponent < $1.lastPathComponent }, into: directory, move: false)
    }

    func linkDestination(from source: PaneModel, inOtherPane: Bool) -> PaneModel? {
        let destination = inOtherPane ? otherPane(from: source) : source
        guard let directory = destination?.fileWriteDirectory, fileSystems.allows(.createLink, at: directory) else { return nil }
        return destination
    }

    func makeLinks(_ urls: Set<URL>, kind: LocalLinkKind, from source: PaneModel, inOtherPane: Bool, title: String) {
        guard !urls.isEmpty, urls.allSatisfy({ fileSystems.nativeURL(at: $0) != nil }),
              let destination = linkDestination(from: source, inOtherPane: inOtherPane),
              let directory = destination.fileWriteDirectory else { return }
        let sourceFocus = source.contentFocusRequest
        let sourceLocation = source.navigationGeneration
        let sourceSelection = source.selection
        let select = transferSelection(to: directory, in: destination, didSelect: { [weak self, weak source, weak destination] in
            guard inOtherPane, let self, let source, let destination, self.active === source,
                  source.contentFocusRequest == sourceFocus, source.navigationGeneration == sourceLocation,
                  source.selection == sourceSelection else { return }
            self.focusContent(of: destination)
        })
        Task { [weak self, fileSystems] in
            var created: [FileMutationItem] = []
            do {
                for url in urls.sorted(by: { $0.path < $1.path }) {
                    created.append(try await fileSystems.makeLink(to: url, in: directory, kind: kind, useSuffix: !inOtherPane))
                }
            } catch {
                self?.alert = error.localizedDescription
            }
            guard let self, !created.isEmpty else { return }
            let work = FileUndoWork(actions: created.flatMap { Self.createdSteps($0).actions })
            self.pushUndo(title, retryOnFailure: true, work: work)
            select?(created.map(\.url))
            self.refresh(in: [FileReference(directory)])
        }
    }

    func toggleQuickLook() {
        let pane = active
        pane.previewCommands?.previewFromToolbar(in: pane)
    }

    func touch(_ urls: Set<URL>) {
        guard urls.allSatisfy({ fileSystems.allows(.write, at: $0) }),
              let native = fileSystems.nativeURLs(for: urls) else { return }
        for url in native {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        }
        refreshParents(of: urls)
    }

    func openTerminal(at url: URL? = nil) {
        guard let directory = (url ?? active.fileDirectory).flatMap({ fileSystems.nativeURL(at: $0) }) else { return }
        NSWorkspace.shared.open([directory],
                                withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    func airDrop(_ urls: Set<URL>) {
        guard !urls.isEmpty, let native = fileSystems.nativeURLs(for: urls) else { return }
        NSSharingService(named: .sendViaAirDrop)?.perform(withItems: native)
    }

    /// Opens Finder's Get Info window for the selection through the system "Show Info in Finder" service.
    func getInfo(_ urls: Set<URL>) {
        guard !urls.isEmpty, let native = fileSystems.nativeURLs(for: urls) else { return }
        let pb = NSPasteboard(name: NSPasteboard.Name("com.anteo.Crossbelt.getinfo"))
        pb.clearContents()
        pb.writeObjects(native.sorted { $0.path < $1.path } as [NSURL])
        if !NSPerformService("Finder/Show Info", pb) {
            alert = L10n.text("Could not open Get Info in Finder.")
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
        if let panel = NSApp.keyWindow as? ToolPanel, panel.app === self {
            if panel is DropStackWindow { closeDropStack() }
            else { closeTransfers() }
        } else if activeGroup.tabs.count > 1 {
            activeGroup.close(at: activeGroup.selected)
        } else {
            NSApp.keyWindow?.performClose(nil)
        }
    }

    // MARK: File operations

    /// Reloads every pane, for example after a setting that changes the listing.
    func reloadPanes() {
        for group in groups where group.current.isFolderLocation { group.current.reloadDisplayedContent() }
    }

    func refresh(in paths: Set<FileReference>? = nil) {
        for group in groups { group.current.refreshContent(in: paths) }
    }

    private func refreshParents(of urls: some Sequence<URL>) {
        let paths = Set(urls.map { FileReference($0.deletingLastPathComponent()) })
        if !paths.isEmpty { refresh(in: paths) }
    }

    /// Undo normally sends a created item to the Trash. An empty created folder can also be recreated.
    nonisolated static func createdSteps(_ url: URL, trash: @escaping (URL) throws -> URL? = AppModel.trashWithResult) -> FileUndoWork {
        createdSteps(FileMutationItem(url), trash: trash)
    }

    nonisolated static func trashWithResult(_ url: URL) throws -> URL? {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }

    nonisolated private static func createdSteps(_ item: FileMutationItem, emptyFolderOnly: Bool = false,
                                                 trash: @escaping (URL) throws -> URL? = AppModel.trashWithResult) -> FileUndoWork {
        let url = item.url
        var identity = item.identity
        var trashed: URL?
        var removedEmptyFolder = false
        let unverifiedItem = L10n.text("The created item could not be verified.")
        let undo: () -> String? = {
            do {
                try FileObjectIdentity.require(identity, at: url, message: unverifiedItem)
                if !emptyFolderOnly {
                    do {
                        trashed = try trash(url)
                        identity = trashed.flatMap { FileObjectIdentity(at: $0) }
                        return nil
                    } catch let error as CocoaError where error.code == .featureUnsupported && url.hasDirectoryPath {
                        try FileObjectIdentity.require(identity, at: url, message: unverifiedItem)
                    }
                }
                if url.path.withCString({ rmdir($0) }) != 0 {
                    let code = errno
                    if code == ENOTEMPTY || code == EEXIST {
                        return L10n.text(emptyFolderOnly ? "The folder contains files and was left in place."
                                                       : "This volume has no Trash. The folder contains files and was left in place.")
                    }
                    throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                }
                removedEmptyFolder = true
                return nil
            } catch { return error.localizedDescription }
        }
        let redo: () -> String? = {
            do {
                if removedEmptyFolder {
                    if url.path.withCString({ mkdir($0, 0o777) }) != 0 {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    removedEmptyFolder = false
                } else if let t = trashed {
                    try FileObjectIdentity.require(identity, at: t)
                    try FileManager.default.moveItem(at: t, to: url)
                } else {
                    return L10n.text("Nothing to redo.")
                }
                identity = FileObjectIdentity(at: url)
                return nil
            }
            catch { return error.localizedDescription }
        }
        return FileUndoWork(operations: [.init(describe: { undoing in
            FileErrorItem(url, reading: undoing ? url : trashed, expected: removedEmptyFolder ? nil : identity)
        }, undo: undo, redo: redo)])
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

    func trash(_ urls: Set<URL>, in pane: PaneModel? = nil) {
        guard !urls.isEmpty else { return }
        guard urls.allSatisfy({ fileSystems.allows(.trash, at: $0) }) else {
            if fileSystems.canDeleteWithoutTrash(urls) { deleteImmediately(urls, in: pane) }
            return
        }
        enqueueTrash(urls, in: pane)
    }

    func enqueueTrash(_ urls: Set<URL>, in pane: PaneModel? = nil,
                      verifiedItem: (@Sendable (URL) async throws -> FileMutationItem)? = nil,
                      completion: ((Set<URL>) -> Void)? = nil) {
        let updateSelection = pane?.selectionAfterRemoving(urls)
        // Off the main thread: on a network disk trashItem can take a while before it fails, which showed the spinning wheel.
        let job = TransferJob(title: L10n.text("Moving to Trash"))
        let control = job.control
        transfers.enqueue(job)
        Task {
            let r = await Task.detached(priority: .userInitiated) { [fileSystems] in
                await Self.trashAll(urls, using: fileSystems, control: control, verifiedItem: verifiedItem)
            }.value
            job.wasCancelled = control.cancelled
            job.isFinished = true
            finishTrash(failed: r.failed, noTrash: job.wasCancelled ? [] : r.noTrash, moved: r.moved,
                        removed: r.removed, updateSelection: updateSelection)
            completion?(r.removed)
            refreshParents(of: urls)
            if job.wasCancelled { try? await Task.sleep(for: .seconds(6)) }
            transfers.jobs.removeAll { $0.id == job.id }
        }
    }

    func trashSyncOrphans(_ orphans: [SyncOrphan], batch: UUID) {
        let byURL = Dictionary(orphans.map { ($0.item.url, $0) }, uniquingKeysWith: { first, _ in first })
        let urls = Set(byURL.keys)
        let job = TransferJob(title: L10n.text("Moving to Trash"))
        let control = job.control
        transfers.enqueue(job)
        Task {
            let result = await Task.detached(priority: .userInitiated) { [fileSystems] in
                await Self.trashAll(urls, using: fileSystems, control: control) { url in
                    guard let orphan = byURL[url] else { throw CocoaError(.fileReadNoSuchFile) }
                    try await orphan.verify(using: fileSystems)
                    return orphan.item
                }
            }.value
            job.wasCancelled = control.cancelled
            job.isFinished = true
            recordBatchPart(batch, trashed: result.moved)
            refreshParents(of: result.removed)
            if !result.failed.isEmpty { alert = result.failed.joined(separator: "\n") }
            if job.wasCancelled { try? await Task.sleep(for: .seconds(6)) }
            transfers.jobs.removeAll { $0.id == job.id }
        }
    }

    nonisolated private static func trashAll(_ urls: Set<URL>, using fileSystems: FileSystems, control: TransferControl,
                                             verifiedItem: (@Sendable (URL) async throws -> FileMutationItem)? = nil) async
        -> (failed: [String], noTrash: [FileMutationItem], moved: [(original: URL, trashed: URL, identity: FileObjectIdentity?)], removed: Set<URL>) {
        var failed: [String] = []
        var noTrash: [FileMutationItem] = []
        var moved: [(original: URL, trashed: URL, identity: FileObjectIdentity?)] = []
        var removed: Set<URL> = []
        for url in urls {
            guard !control.cancelled else { break }
            let original: FileMutationItem
            do {
                if let verifiedItem {
                    original = try await verifiedItem(url)
                } else {
                    original = try await fileSystems.snapshot(url, for: .trash)
                }
            } catch {
                failed.append("\(url.lastPathComponent): \(error.localizedDescription)")
                continue
            }
            guard !control.cancelled else { break }
            do {
                let result = try await fileSystems.trash(original)
                removed.insert(url)
                if let result, url.isFileURL, result.url.isFileURL {
                    moved.append((original: url, trashed: result.url, identity: result.identity))
                }
            } catch {
                // A local volume without Trash can offer permanent deletion after confirmation.
                if verifiedItem == nil, url.isFileURL, (error as? CocoaError)?.code == .featureUnsupported,
                   fileSystems.allows(.delete, at: url) { noTrash.append(original) }
                else { failed.append("\(url.lastPathComponent): \(error.localizedDescription)") }
            }
        }
        return (failed, noTrash, moved, removed)
    }

    private func finishTrash(failed: [String], noTrash: [FileMutationItem],
                             moved: [(original: URL, trashed: URL, identity: FileObjectIdentity?)],
                             removed: Set<URL>, updateSelection: ((Set<URL>) -> Void)?) {
        if noTrash.isEmpty {
            updateSelection?(removed)
        } else {
            deletionPreparation?.cancel()
            pendingDelete = DeleteRequest(items: noTrash.sorted { $0.url.path < $1.url.path },
                                          updateSelection: { updateSelection?(removed.union($0)) })
        }
        if !moved.isEmpty {
            let title = moved.count == 1 ? L10n.text("Move to Trash") : L10n.format("Move to Trash (%@ items)", "\(moved.count)")
            pushUndo(title, retryOnFailure: true, work: Self.trashUndoWork(moved))
            if failed.isEmpty, noTrash.isEmpty, let sound = Self.moveToTrashSound {
                AudioServicesPlaySystemSound(sound)
            }
        }
        if !failed.isEmpty { alert = failed.joined(separator: "\n") }
    }

    nonisolated static func trashUndoWork(_ items: [(original: URL, trashed: URL, identity: FileObjectIdentity?)]) -> FileUndoWork {
        FileUndoWork(operations: items.map { entry in
            var item = entry
            return FileUndoWork.Operation(describe: { undoing in
                FileErrorItem(item.original, reading: undoing ? item.trashed : item.original, expected: item.identity)
            }, undo: {
                if FileManager.default.fileExists(atPath: item.original.path) {
                    return L10n.format("\"%@\" already exists.", "\(item.original.lastPathComponent)")
                }
                do {
                    try FileObjectIdentity.require(item.identity, at: item.trashed)
                    try FileManager.default.moveItem(at: item.trashed, to: item.original)
                    item.identity = FileObjectIdentity(at: item.original)
                    return nil
                } catch { return error.localizedDescription }
            }, redo: {
                do {
                    try FileObjectIdentity.require(item.identity, at: item.original, message: L10n.text("The restored item could not be verified."))
                    var result: NSURL?
                    try FileManager.default.trashItem(at: item.original, resultingItemURL: &result)
                    if let result {
                        item.trashed = result as URL
                        item.identity = FileObjectIdentity(at: result as URL)
                    }
                    return nil
                } catch { return error.localizedDescription }
            })
        })
    }

    /// Asks first, then deletes without the Trash. This cannot be undone.
    func deleteImmediately(_ urls: Set<URL>, in pane: PaneModel? = nil) {
        guard !urls.isEmpty, urls.allSatisfy({ fileSystems.allows(.delete, at: $0) }) else { return }
        let updateSelection = pane?.selectionAfterRemoving(urls)
        deletionPreparation?.cancel()
        deletionPreparation = Task { [weak self, fileSystems] in
            do {
                var items: [FileMutationItem] = []
                for url in urls.sorted(by: { $0.path < $1.path }) {
                    try Task.checkCancellation()
                    items.append(try await fileSystems.snapshot(url, for: .delete))
                }
                guard !Task.isCancelled else { return }
                self?.pendingDelete = DeleteRequest(items: items, updateSelection: updateSelection)
            } catch {
                if !Task.isCancelled { self?.alert = error.localizedDescription }
            }
        }
    }

    func confirmDelete(_ confirmed: DeleteRequest? = nil) {
        guard let request = confirmed ?? pendingDelete, !request.items.isEmpty else { return }
        let items = request.items
        pendingDelete = nil
        // Runs in the background and reports progress like a copy.
        let title = items.count == 1 ? L10n.format("Deleting %@", "\(items[0].url.lastPathComponent)") : L10n.format("Deleting %@ items", "\(items.count)")
        let job = TransferJob(title: title, operationItemCount: items.count)
        let worker = Task {
            await transfers.withStageUpdates(for: job) {
                var failed: [String] = []
                var removed: Set<URL> = []
                var finished = 0
                let batchRoots = items.map { fileSystems.deletionBatchRoot(at: $0.url) }
                var batches: [URL: [FileMutationItem]] = [:]
                for (index, root) in batchRoots.enumerated() {
                    if let root { batches[root, default: []].append(items[index]) }
                }
                for (index, item) in items.enumerated() {
                    guard !job.control.cancelled else { break }
                    let group: [FileMutationItem]
                    let root = batchRoots[index]
                    if let root {
                        guard let batch = batches.removeValue(forKey: root) else { continue }
                        group = batch
                    } else {
                        group = [item]
                    }
                    job.currentName = item.url.lastPathComponent
                    do {
                        if root != nil {
                            let report = TransferStageProgress.report
                            try await TransferStageProgress.$report.withValue({ stage in
                                let grouped = stage.map {
                                    TransferStageProgress(title: $0.title, fraction: $0.fraction, itemCount: group.count)
                                }
                                report?(grouped)
                            }) {
                                try await fileSystems.deleteBatch(group)
                            }
                        } else {
                            try await fileSystems.delete(item)
                        }
                        removed.formUnion(group.map(\.url))
                    } catch {
                        if error is CancellationError || Task.isCancelled && !(error is PartialTransferError) { break }
                        failed.append(contentsOf: group.map { "\($0.url.lastPathComponent): \(error.localizedDescription)" })
                    }
                    finished += group.count
                    job.fraction = Double(finished) / Double(items.count)
                }
                request.updateSelection?(removed)
                return failed
            }
        }
        job.worker = worker
        transfers.enqueue(job)
        Task {
            let failed = await worker.value
            job.worker = nil
            job.wasCancelled = job.control.cancelled
            job.isFinished = true
            refreshParents(of: items.map(\.url))
            if !failed.isEmpty { alert = failed.joined(separator: "\n") }
            try? await Task.sleep(for: .seconds(job.wasCancelled ? 6 : 1))
            transfers.jobs.removeAll { $0.id == job.id }
        }
    }

    func beginRename(_ urls: Set<URL>, in source: PaneModel? = nil, defaultExtension: String? = nil) {
        let pane = source ?? active
        guard active === pane, pane.isFolderLocation,
              urls.count <= 1 || urls.allSatisfy({ fileSystems.allows(.renameBatch, at: $0) }),
              urls.allSatisfy({ fileSystems.allows(.rename, at: $0) }) else { return }
        if urls.count > 1 {
            renameRequest = nil
            batchRename = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            return
        }
        guard let url = urls.first else { return }
        renameText = url.lastPathComponent
        renameRequest = PaneRenameRequest(url, in: pane, defaultExtension: defaultExtension)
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

    @ObservationIgnored private var renameRunning = false

    func applyBatchRename(_ pairs: [(URL, String)], inlineRequest: PaneRenameRequest? = nil) {
        guard pairs.contains(where: { $0.0.lastPathComponent != $0.1 }) else { return }
        guard !renameRunning else { alert = L10n.text("A rename is already in progress."); return }
        let pane = active
        if let inlineRequest, let (_, name) = pairs.first {
            pane.trackRenameSelection(inlineRequest, newName: name)
        }
        renameRunning = true
        Task { [weak pane] in
            let succeeded: Bool
            do {
                if let undo = try await fileSystems.rename(pairs) {
                    pushUndo(L10n.text("Rename"), retryOnFailure: true, work: undo)
                }
                succeeded = true
            } catch {
                succeeded = false
                alert = L10n.format("Rename failed: %@", "\(error.localizedDescription)")
            }
            if let inlineRequest { pane?.finishRenameSelection(inlineRequest, succeeded: succeeded) }
            renameRunning = false
            if pairs.count == 1 { refreshParents(of: pairs.map(\.0)) }
            else { refresh() }
        }
    }

    func commitRename(_ request: PaneRenameRequest, name: String) {
        guard renameRequest(in: active) == request else { cancelRename(request); return }
        renameRequest = nil
        let url = request.url
        var proposed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let ext = request.defaultExtension, !proposed.isEmpty, (proposed as NSString).pathExtension.isEmpty {
            proposed += "." + ext
        }
        guard !proposed.isEmpty, proposed != url.lastPathComponent else { return }
        applyBatchRename([(url, proposed)], inlineRequest: request)
    }

    /// Moves every pane that is inside the volume to Home, then ejects it off the main thread.
    func eject(_ volume: URL) {
        guard connectionSessions.beginEjectingMount(at: volume) else { return }
        let root = volume.standardizedFileURL
        let home = URL(filePath: NSHomeDirectory())
        for g in groups {
            for t in g.tabs where t.currentURL.isFileURL && t.currentURL.standardizedFileURL.pathComponents.starts(with: root.pathComponents) {
                t.navigate(to: home)
            }
        }
        Task {
            defer { connectionSessions.finishEjectingMount(at: volume) }
            do {
                try await Task.detached {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: volume)
                }.value
            } catch {
                alert = error.localizedDescription
            }
        }
    }

    @discardableResult
    func addToDropStack(_ urls: some Sequence<URL>) -> Bool {
        let local = urls.filter(\.isFileURL)
        guard !local.isEmpty else { return false }
        var seen = Set(dropStack)
        let added = local.filter { seen.insert($0).inserted }
        if !added.isEmpty { dropStack.append(contentsOf: added) }
        dropStackSelection = Set(local)
        showDropStack()
        dropStackRevealRequest = UUID()
        return true
    }

    func dropTransfer(_ urls: [URL], into dir: URL, move: Bool, destinationPane: PaneModel? = nil,
                      sourceStack: AppModel? = nil) {
        let items = urls
            .filter { $0 != dir && !(move && $0.deletingLastPathComponent() == dir) }
            .map { (src: $0, dstDir: dir) }
        guard allowsTransfer(items.map(\.src), to: dir, move: move) else { return }
        let completion = sourceStack.map(dropStackTransferCompletion)
        transfers.start(items: items, move: move, selectResults: transferSelection(to: dir, in: destinationPane ?? active),
                        completion: completion)
    }

    private func dropStackTransferCompletion(_ stack: AppModel) -> TransferJob.Completion {
        let presentation = stack.dropStackPresentation
        return { [weak self, weak stack] job, records in
            let completed = job.files.filter { $0.state == .done && $0.destination != nil }
            // A merged folder can still contain items that were skipped.
            let moved = job.move ? Set(completed.map(\.source).filter { FileObjectIdentity(at: $0) == nil }) : []
            var removal: UndoStep.DropStackRemoval?
            if job.move, let stack {
                removal = stack.takeDropStackEntries(moved)
            }
            let stackChange = stack.flatMap { stack in removal.map { (stack, $0) } }
            self?.recordTransferUndo(move: job.move, records: records, stackChange: stackChange)
            if let stack, stack.dropStackPresentation == presentation, !job.wasCancelled,
               !completed.isEmpty, completed.count == job.itemCount, !job.move || moved.count == completed.count {
                stack.closeDropStack()
            }
        }
    }

    private func transferSelection(to directory: URL, in preferredPane: PaneModel, didSelect: (() -> Void)? = nil) -> (([URL]) -> Void)? {
        let destination = FileReference(directory)
        let showingDestination = visibleGroups.filter {
            $0.current.fileWriteDirectory.map { destination.sameLocation(as: $0) } ?? false
        }
        guard let group = showingDestination.first(where: { $0.current === preferredPane }) ?? showingDestination.first else { return nil }
        let pane = group.current
        let revision = group.tabSelectionRevision
        return pane.selectionAfterTransfer(to: directory, didSelect: didSelect) { [weak self, weak group, weak pane] in
            guard let self, let group, let pane, group.tabSelectionRevision == revision, group.current === pane else { return false }
            return self.visibleGroups.contains { $0 === group }
        }
    }

    func allowsTransfer(_ urls: [URL], to directory: URL?, move: Bool) -> Bool {
        if urls.allSatisfy({ url in
            directory.map { fileSystems.usesNativeTransfer(from: url, to: $0) } ?? (fileSystems.nativeURL(at: url) != nil)
        }) {
            return fileSystems.allowsTransfer(urls, to: directory, move: move)
        }
        let requested = Set(urls)
        let knownItems = groups.flatMap { group in
            group.current.visibleFiles(ordered: false).filter { requested.contains($0.url) }
        }
        return fileSystems.allowsTransfer(urls, to: directory, move: move, knownItems: knownItems)
    }

    func transferIntoActivePane(_ urls: [URL], move: Bool) {
        guard let dir = active.fileWriteDirectory else { return }
        dropTransfer(urls, into: dir, move: move, sourceStack: self)
    }

    func transfer(_ urls: Set<URL>, move: Bool, from source: PaneModel? = nil) {
        guard !urls.isEmpty else { return }
        guard dual else {
            alert = L10n.text("Open the second pane to copy or move between panes.")
            return
        }
        guard let destination = otherPane(from: source ?? active), let dst = destination.fileWriteDirectory else { return }
        dropTransfer(urls.sorted { $0.lastPathComponent < $1.lastPathComponent }, into: dst, move: move, destinationPane: destination)
    }
}

extension KeyEquivalent {
    static let f2 = KeyEquivalent(Character(UnicodeScalar(NSF2FunctionKey)!))
    static let f5 = KeyEquivalent(Character(UnicodeScalar(NSF5FunctionKey)!))
    static let f6 = KeyEquivalent(Character(UnicodeScalar(NSF6FunctionKey)!))
    static let f9 = KeyEquivalent(Character(UnicodeScalar(NSF9FunctionKey)!))
}
