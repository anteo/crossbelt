import AppKit
import QuickLookUI
import SwiftUI

enum PaneCommandRequirement {
    case none, fileDirectory, localDirectory, localSelection, comparisonDirectories
    case directory(FileOperation), destination(FileOperation, local: Bool = false), selection(FileOperation)
    case open, duplicate, archiveOutput(FileOperation), chooseTransfer(move: Bool), transfer(move: Bool)

    func allows(_ app: AppModel, in pane: PaneModel? = nil, items: [FileItem]? = nil) -> Bool {
        let pane = pane ?? app.active
        let directory = pane.fileDirectory
        let destination = pane.fileWriteDirectory
        var files: [FileItem] { items ?? pane.selectedFiles(ordered: false) }
        var urls: [URL] { files.map(\.url) }
        let systems = pane.fileSystems
        return switch self {
        case .none: true
        case .fileDirectory: directory != nil
        case .localDirectory: directory.flatMap { systems.nativeURL(at: $0) } != nil
        case .localSelection: !urls.isEmpty && urls.allSatisfy { systems.nativeURL(at: $0) != nil }
        case .comparisonDirectories: app.comparisonDirectories != nil
        case .directory(let operation):
            directory.map { systems.allows(operation, at: $0) } ?? false
        case .destination(let operation, let local):
            destination.map { (!local || systems.nativeURL(at: $0) != nil) && systems.allows(operation, at: $0) } ?? false
        case .selection(let operation):
            !urls.isEmpty && urls.allSatisfy { systems.allows(operation, at: $0) }
        case .open:
            !files.isEmpty && files.allSatisfy { systems.canOpen($0) }
        case .duplicate:
            destination.map { systems.allowsTransfer(urls, to: $0, move: false, knownItems: files) } ?? false
        case .archiveOutput(let operation):
            destination.map { systems.nativeURL(at: $0) != nil && systems.allows(operation, at: $0) } == true &&
                !urls.isEmpty && urls.allSatisfy { systems.nativeURL(at: $0) != nil && systems.allows(.read, at: $0) }
        case .chooseTransfer(let move):
            systems.allowsTransfer(urls, to: nil, move: move, knownItems: files)
        case .transfer(let move):
            app.transferDestination(from: pane).map { systems.allowsTransfer(urls, to: $0, move: move, knownItems: files) } ?? false
        }
    }
}

/// The context a file presentation must supply. The commands themselves are shared.
@MainActor protocol FilePaneCommandTarget {
    var app: AppModel { get }
    var pane: PaneModel { get }
    var keyboardItems: [FileItem] { get }
    func setFileSelection(_ urls: Set<URL>)
}

extension FilePaneCommandTarget {
    var keyboardItems: [FileItem] { pane.visibleFiles() }
}

struct QuickFileFind {
    let text: String
    let matches: [URL]
    let typedAt: TimeInterval

    init(text: String, items: [FileItem], typedAt: TimeInterval) {
        self.text = text
        self.typedAt = typedAt
        let prefixes = items.filter {
            $0.name.range(of: text, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
        }
        matches = (prefixes.isEmpty ? items.filter { SavedSearch.contains(text, in: $0.name) } : prefixes).map(\.url)
    }
}

@MainActor
final class FilePaneCommands: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    var target: (() -> (any FilePaneCommandTarget)?)?
    weak var responder: NSView?

    private var selectedFiles: [FileItem] {
        target?()?.pane.selectedFiles() ?? []
    }

    private var previewFiles: [FileItem] {
        guard let systems = target?()?.pane.fileSystems else { return [] }
        return selectedFiles.filter { systems.canPreview($0) }
    }

    private var previewURLs: [URL] {
        guard let systems = target?()?.pane.fileSystems else { return [] }
        return previewFiles.compactMap { systems.nativeURL(at: $0.url) ?? previewCopies[$0.url]?.url }
    }

    private var previewCopies: [URL: LocalFileWorkspace.ExportedCopy] = [:]
    private var previewDownload: Task<Void, Never>?
    private var previewDownloadURLs: [URL] = []
    private var previewPrefetch: Task<Void, Never>?
    private var previewPrefetchPlan: PhotoPreviewPrefetch.Plan?

    func registerPreview(for pane: PaneModel) {
        guard target?()?.pane === pane else { return }
        pane.previewCommands = self
    }

    func previewFromToolbar(in pane: PaneModel) {
        guard responder?.window != nil, let target = target?(), target.pane === pane else { return }
        togglePreview(target.app, focusResponder: true)
    }

    func selectFiles() {
        guard let target = target?() else { return }
        target.setFileSelection(Set(target.pane.visibleFiles(ordered: false).map(\.url)))
    }

    @discardableResult
    func perform(_ id: String) -> Bool {
        guard let target = target?(), target.pane.fileDirectory != nil,
              target.app.canFocusContent(of: target.pane) else { return false }
        let context = CommandContext(app: target.app, sourcePane: target.pane, responder: self)
        return CommandCatalog[id].perform(in: context)
    }

    func handleKey(_ event: NSEvent) -> Bool {
        if let target = target?(), target.app.canFocusContent(of: target.pane),
           handleQuickFindKey(event, target: target) { return true }
        guard let command = CommandCatalog.command(for: event, scope: .pane),
              !command.isPaneFocusCommand else { return false }
        if command.id == "trash", command.bareDeleteKeyCodesInPane.contains(event.keyCode),
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            guard let target = target?(),
                  PaneCommandRequirement.selection(.trash).allows(target.app, in: target.pane) else { return false }
        }
        return perform(command.id)
    }

    func clearQuickFind() {
        if let pane = target?()?.pane, pane.quickFileFind != nil { pane.quickFileFind = nil }
    }

    private func handleQuickFindKey(_ event: NSEvent, target: any FilePaneCommandTarget) -> Bool {
        let pane = target.pane
        guard pane.fileContent == .folder, pane.currentSearch.isEmpty, pane.searchText.isEmpty, !pane.isRenaming,
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
            clearQuickFind()
            return false
        }
        let current = pane.quickFileFind
        if let current, !event.modifierFlags.contains(.shift) {
            switch event.keyCode {
            case 53:
                pane.quickFileFind = nil
                return true
            case 36, 76:
                pane.quickFileFind = nil
                if pane.selection.contains(where: current.matches.contains) { perform("open") }
                return true
            case 51:
                let shortened = String(current.text.dropLast())
                updateQuickFind(shortened, typedAt: event.timestamp, target: target)
                return true
            case 125, 126:
                let index = current.matches.firstIndex(where: pane.selection.contains)
                let movement = PaneNavigationKey.Movement.offset(event.keyCode == 125 ? 1 : -1)
                if let next = movement.destination(from: index, count: current.matches.count) {
                    pane.revealKeyboardSelection(current.matches[next])
                    pane.quickFileFind = current
                }
                return true
            default:
                break
            }
        }

        // A pause starts a new prefix on the next typed character. The last match remains available to open.
        let prefix = current.flatMap { event.timestamp - $0.typedAt <= 1.2 ? $0.text : nil } ?? ""
        guard let characters = event.characters, !characters.isEmpty,
              !prefix.isEmpty || !characters.trimmingCharacters(in: .whitespaces).isEmpty,
              characters.unicodeScalars.allSatisfy({
                  !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .privateUse
              }) else {
            clearQuickFind()
            return false
        }
        updateQuickFind(prefix + characters, typedAt: event.timestamp, target: target)
        return true
    }

    private func updateQuickFind(_ text: String, typedAt: TimeInterval, target: any FilePaneCommandTarget) {
        let pane = target.pane
        guard !text.isEmpty else { pane.quickFileFind = nil; return }
        let result = QuickFileFind(text: text, items: target.keyboardItems, typedAt: typedAt)
        if let first = result.matches.first { pane.revealKeyboardSelection(first) }
        pane.quickFileFind = result
    }

    func canSendSelection(as type: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Bool {
        guard let target = target?(), returnType == nil, let type,
              [.fileURL, .URL, .string, NSPasteboard.PasteboardType("NSFilenamesPboardType")].contains(type) else { return false }
        return PaneCommandRequirement.localSelection.allows(target.app, in: target.pane, items: selectedFiles)
    }

    @discardableResult
    func writeSelection(to pasteboard: NSPasteboard) -> Bool {
        guard let target = target?() else { return false }
        let files = selectedFiles
        let urls = files.map(\.url)
        guard target.pane.fileSystems.allowsTransfer(urls, to: nil, move: false, knownItems: files) else { return false }
        return PaneFilePasteboard.write(urls, to: pasteboard)
    }

    var canPreview: Bool { target?() != nil }

    func beginPreview(in panel: QLPreviewPanel) {
        panel.dataSource = self
        panel.delegate = self
        updatePreviewPrefetch(previewFiles)
    }

    func endPreview(in panel: QLPreviewPanel) {
        if panel.dataSource === self { panel.dataSource = nil }
        if panel.delegate === self { panel.delegate = nil }
        clearPreviewCopies()
    }

    func reloadPreview() {
        let panel = QLPreviewPanel.sharedPreviewPanelExists() ? QLPreviewPanel.shared() : nil
        let isShowingPreview = panel?.isVisible == true && panel?.dataSource === self
        guard isShowingPreview || previewDownload != nil else { return }

        let files = previewFiles
        if previewDownload != nil, files.map(\.url) != previewDownloadURLs { cancelPreviewDownload() }
        guard isShowingPreview, let panel else { return }
        updatePreviewPrefetch(files)
        let retained = Set(files.map(\.url))
        let oldCopies = previewCopies
        previewCopies = previewCopies.filter { retained.contains($0.key) }
        panel.reloadData()
        withExtendedLifetime(oldCopies) {}
        loadPreviewCopies(files) { [weak panel] in panel?.reloadData() }
    }

    func togglePreview(_ app: AppModel, focusResponder: Bool) {
        if app.spacePreview != nil {
            app.spacePreview = nil
            return
        }
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
            clearPreviewCopies()
            return
        }
        if previewDownload != nil {
            cancelPreviewDownload()
            return
        }
        let files = previewFiles
        if files.count == 1, let file = files.first, let native = app.fileSystems.nativeURL(at: file.url),
           file.expandable || ArchiveKind.isArchive(file.url) {
            app.spacePreview = native
        } else if !files.isEmpty {
            loadPreviewCopies(files) { [weak self] in
                if focusResponder {
                    // Quick Look finds its data source through the file view's responder chain.
                    guard let responder = self?.responder, responder.window?.makeFirstResponder(responder) == true else { return }
                }
                QLPreviewPanel.shared().makeKeyAndOrderFront(nil)
            }
        }
    }

    private func loadPreviewCopies(_ files: [FileItem], ready: @escaping () -> Void) {
        let requested = files.map(\.url)
        guard !files.isEmpty else { return }
        guard previewDownload == nil || previewDownloadURLs != requested else { return }
        guard let target = target?() else { return }
        let pane = target.pane
        let missing = files.filter { pane.fileSystems.nativeURL(at: $0.url) == nil && previewCopies[$0.url] == nil }
        guard !missing.isEmpty else { ready(); return }
        let app = target.app
        cancelPreviewDownload()
        let generation = pane.navigationGeneration
        previewDownloadURLs = requested
        previewDownload = Task { [weak self, weak pane] in
            var copies: [URL: LocalFileWorkspace.ExportedCopy] = [:]
            var lastError: Error?
            for file in missing {
                do {
                    try Task.checkCancellation()
                    let copy = try await app.remoteCopy(for: file)
                    copies[file.url] = copy
                } catch is CancellationError {
                    break
                } catch {
                    if Task.isCancelled { return }
                    lastError = error
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.previewDownload = nil
            self.previewDownloadURLs = []
            guard pane?.navigationGeneration == generation, self.previewFiles.map(\.url) == requested else { return }
            self.previewCopies.merge(copies) { _, latest in latest }
            if !self.previewURLs.isEmpty { ready() }
            else if let lastError { self.target?()?.app.alert = lastError.localizedDescription }
        }
    }

    private func cancelPreviewDownload() {
        previewDownload?.cancel()
        previewDownload = nil
        previewDownloadURLs = []
    }

    private func clearPreviewCopies() {
        cancelPreviewDownload()
        updatePreviewPrefetch([])
        previewCopies.removeAll()
    }

    private func updatePreviewPrefetch(_ files: [FileItem]) {
        let plan = files.first.flatMap { current in
            target?().flatMap { PhotoPreviewPrefetch.Plan(current: current, in: $0.keyboardItems) }
        }
        guard plan != previewPrefetchPlan else { return }
        previewPrefetchPlan = plan
        previewPrefetch?.cancel()
        previewPrefetch = plan.map { plan in
            Task { await PhotoPreviewPrefetch.shared.prefetch(plan, for: .quickLook) }
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURLs.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        let urls = previewURLs
        return urls.indices.contains(index) ? urls[index] as NSURL : nil
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, let key = PaneNavigationKey(event), let responder else { return false }
        switch key {
        case .left, .right, .up, .down:
            responder.keyDown(with: event)
            return true
        default:
            return false
        }
    }
}

enum PaneFilePasteboard {
    private static let providerItem = NSPasteboard.PasteboardType("com.anteo.Crossbelt.provider-item")
    static let types: [NSPasteboard.PasteboardType] = [.fileURL, providerItem]

    @discardableResult
    static func write(_ urls: [URL], to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.writeObjects(urls.map { writer($0) })
    }

    static func writer(_ url: URL) -> any NSPasteboardWriting {
        if url.isFileURL { return url as NSURL }
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: providerItem)
        return item
    }

    static func read(from pasteboard: NSPasteboard) -> [URL] {
        let local = pasteboard.readObjects(forClasses: [NSURL.self],
                                           options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let provider = (pasteboard.pasteboardItems ?? []).compactMap { item in
            item.string(forType: providerItem).flatMap { URL(string: $0) }
        }
        return local + provider.filter { !$0.isFileURL }
    }
}

enum FilePaneDragAction: Int, CaseIterable {
    static let preferenceKey = "moveFilesOnDrop"

    case copy = 0, move = 1, likeFinder = 2

    var title: String {
        switch self {
        case .copy: L10n.text("Copy")
        case .move: L10n.text("Move")
        case .likeFinder: L10n.text("Like Finder")
        }
    }

    func operation(allowed: NSDragOperation, modifiers: NSEvent.ModifierFlags,
                   sameVolume: @autoclosure () -> Bool) -> NSDragOperation {
        if modifiers.contains(.option) { return .copy }
        let command = modifiers.contains(.command)
        return switch self {
        case .copy: command ? .move : .copy
        case .move: command ? .copy : .move
        case .likeFinder: allowed.contains(.move) && (command || sameVolume()) ? .move : .copy
        }
    }

    static func shareVolume(_ urls: [URL], with destination: URL, volumeAt: (URL) -> NSObject?) -> Bool {
        guard !urls.isEmpty, let target = volumeAt(destination) else { return false }
        return urls.allSatisfy { volumeAt($0)?.isEqual(target) == true }
    }
}

struct FilePaneDrop {
    let app: AppModel
    let pane: PaneModel
    let directory: URL
    let isCurrent: () -> Bool

    init?(app: AppModel, pane: PaneModel, item: FileItem? = nil, column: URL? = nil,
          isCurrent: @escaping () -> Bool = { true }) {
        let explicitDirectory = item.flatMap { $0.isDirectory ? $0.url : nil } ?? column
        guard let target = explicitDirectory ?? pane.fileWriteDirectory else { return nil }
        self.app = app
        self.pane = pane
        directory = target
        let generation = pane.navigationGeneration
        self.isCurrent = { [weak pane] in
            guard let pane, pane.navigationGeneration == generation, isCurrent() else { return false }
            return explicitDirectory != nil || pane.fileWriteDirectory == target
        }
    }

    func operation(for info: NSDraggingInfo, trackingCursorIn view: NSView? = nil) -> NSDragOperation {
        guard isCurrent() else { return [] }
        let urls = PaneFilePasteboard.read(from: info.draggingPasteboard)
        let allowed = info.draggingSourceOperationMask
        let fromFilePane = info.draggingSource is QLTableView || info.draggingSource is PaneItemInteraction.ItemView
        let preference = UserDefaults.standard.integer(forKey: FilePaneDragAction.preferenceKey)
        let mode = FilePaneDragAction(rawValue: preference) ?? .copy
        let operation: (NSEvent.ModifierFlags) -> NSDragOperation = { modifiers in
            guard isCurrent() else { return [] }
            let requested = fromFilePane
                ? mode.operation(allowed: allowed, modifiers: modifiers, sameVolume: sameVolume())
                : (modifiers.contains(.command) && allowed.contains(.move) ? .move : .copy)
            guard allowed.contains(requested) else { return [] }
            return app.allowsTransfer(urls, to: directory, move: requested == .move) ? requested : []
        }
        func sameVolume() -> Bool {
            FilePaneDragAction.shareVolume(urls, with: directory) { url in
                app.fileSystems.nativeURL(at: url).flatMap(FileTools.volumeIdentifier(at:))
            }
        }
        if let view, fromFilePane {
            FilePaneDragCursor.shared.track(in: view, operation: operation)
        }
        return operation(NSEvent.modifierFlags)
    }

    @discardableResult
    func receive(_ info: NSDraggingInfo, move: Bool) -> Bool {
        let urls = PaneFilePasteboard.read(from: info.draggingPasteboard)
        guard isCurrent() else { return false }
        let source = info.draggingSource as? DropStackList.StackTable
        let stack = (source?.window as? DropStackWindow)?.app
        let context = CommandContext(app: app, drop: .init(urls: urls, directory: directory, pane: pane, sourceStack: stack))
        return CommandCatalog[move ? "moveToPane" : "copyToPane"].perform(in: context)
    }
}

@MainActor
final class FilePaneDragCursor {
    static let shared = FilePaneDragCursor()

    private weak var view: NSView?
    private var operation: ((NSEvent.ModifierFlags) -> NSDragOperation)?
    private var lastModifiers: NSEvent.ModifierFlags = []
    private var timer: Timer?

    func track(in view: NSView, operation: @escaping (NSEvent.ModifierFlags) -> NSDragOperation) {
        self.operation = operation
        guard self.view !== view else { return }
        self.view = view
        lastModifiers = NSEvent.modifierFlags.intersection([.command, .option])
        guard timer == nil else { return }

        // AppKit can leave the cursor unchanged until the next mouse event when it ignores modifiers.
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop(in view: NSView) {
        if self.view === view { stop() }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        view = nil
        operation = nil
    }

    private func update() {
        guard view?.window != nil, NSEvent.pressedMouseButtons & 1 != 0, let operation else {
            stop()
            return
        }
        let modifiers = NSEvent.modifierFlags.intersection([.command, .option])
        guard modifiers != lastModifiers else { return }
        lastModifiers = modifiers
        switch operation(modifiers) {
        case .copy: NSCursor.dragCopy.set()
        case .move: NSCursor.arrow.set()
        default: NSCursor.operationNotAllowed.set()
        }
    }
}

struct PaneContentBackground: View {
    let fileDrop: FilePaneDrop?
    let pane: PaneModel?
    let onClick: () -> Void
    var marquee: ((PaneMarqueeDrag?) -> Void)? = nil
    var isCurrent: (() -> Bool)? = nil

    var body: some View {
        Color(nsColor: .textBackgroundColor)
            .overlay {
                if fileDrop != nil || marquee != nil {
                    let makeMenu: (() -> NSMenu)? = if let fileDrop, let pane {
                        {
                            onClick()
                            return FileContextMenu.make(app: fileDrop.app, pane: pane, items: [])
                        }
                    } else { nil }
                    PaneItemInteraction(select: { _ in onClick() }, open: onClick, fileDrop: fileDrop,
                                        isCurrent: isCurrent ?? fileDrop?.isCurrent ?? { true },
                                        makeMenu: makeMenu, marquee: marquee)
                } else {
                    Color.clear.contentShape(Rectangle()).onTapGesture(perform: onClick)
                }
            }
    }
}
