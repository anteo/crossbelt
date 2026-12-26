import AppKit
import SwiftUI

enum CommandSection: String, CaseIterable {
    case navigation = "Navigation", files = "Files", tools = "Tools", view = "View", window = "Window"
    var title: String { L10n.text(rawValue) }
}

enum CommandMenuLocation: Equatable {
    case file, close, history, edit, view, go, tools, settings
}

enum CommandMenuPresentation: Equatable {
    case button, toggle, stateTitle
}

struct CommandShortcut {
    enum Scope: String, Codable { case menu, window, pane, dropStack, network, system }

    let key: KeyEquivalent
    let modifiers: EventModifiers
    let scope: Scope
    let keyCodes: [UInt16]
    let nonLatinKeyCode: UInt16?
    let showsInMenu: Bool

    init(_ key: KeyEquivalent, _ modifiers: EventModifiers = .command, scope: Scope = .menu,
         keyCodes: [UInt16] = [], nonLatinKeyCode: UInt16? = nil, showsInMenu: Bool = false) {
        self.key = key
        self.modifiers = modifiers
        self.scope = scope
        self.keyCodes = keyCodes
        self.nonLatinKeyCode = nonLatinKeyCode
        self.showsInMenu = showsInMenu || scope == .menu
    }

    var keyboardShortcut: KeyboardShortcut { KeyboardShortcut(key, modifiers: modifiers) }
    var keyString: String { String(key.character) }

    private static let modifierPairs: [(EventModifiers, NSEvent.ModifierFlags)] = [
        (.command, .command), (.option, .option), (.control, .control), (.shift, .shift)
    ]

    var menuModifiers: NSEvent.ModifierFlags {
        Self.modifierPairs.reduce(into: []) { flags, pair in
            if modifiers.contains(pair.0) { flags.insert(pair.1) }
        }
    }

    var text: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("⌃") }
        if modifiers.contains(.option) { parts.append("⌥") }
        if modifiers.contains(.shift) { parts.append("⇧") }
        if modifiers.contains(.command) { parts.append("⌘") }
        let names: [(KeyEquivalent, String)] = [
            (.leftArrow, "←"), (.rightArrow, "→"), (.upArrow, "↑"), (.downArrow, "↓"),
            (.delete, "⌫"), (.deleteForward, "⌦"), (.return, L10n.text("Return")), (.space, L10n.text("Space")), (.tab, L10n.text("Tab")),
            (.escape, L10n.text("Esc")), (.f2, "F2"), (.f5, "F5"), (.f6, "F6"), (.f9, "F9")
        ]
        let value = keyString.unicodeScalars.first?.value ?? 0
        let function = (0xF704...0xF726).contains(value) ? "F\(value - 0xF703)" : nil
        parts.append(names.first { $0.0.character == key.character }?.1 ?? function ?? keyString.uppercased())
        return parts.joined(separator: " ")
    }

    func matches(_ event: NSEvent) -> Bool {
        guard Self.modifierPairs.allSatisfy({ modifiers.contains($0.0) == event.modifierFlags.contains($0.1) }) else { return false }
        if keyCodes.contains(event.keyCode) { return true }
        let characters = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if characters == keyString.lowercased() { return true }
        return event.keyCode == nonLatinKeyCode && characters.unicodeScalars.contains { !$0.isASCII }
    }
}

struct CommandToolbar {
    let kind: String
    let symbol: String
    var title: String? = nil
    var tip: String? = nil

    init(_ kind: String, _ symbol: String, title: String? = nil, tip: String? = nil) {
        self.kind = kind
        self.symbol = symbol
        self.title = title
        self.tip = tip
    }
}

struct CommandContext {
    struct Drop {
        let urls: [URL]
        let directory: URL
        let pane: PaneModel
        var sourceStack: AppModel? = nil
    }

    let app: AppModel
    var sourcePane: PaneModel? = nil
    var selection: [FileItem]? = nil
    var targetURL: URL? = nil
    var text: String? = nil
    var dropStack: [URL]? = nil
    var responder: FilePaneCommands? = nil
    var server: NetworkServer? = nil
    var savedSearch: SavedSearch? = nil
    var flag: Bool? = nil
    var drop: Drop? = nil
    var tab: PaneModel? = nil
    var searchSuggestion: SearchHistory.Suggestion? = nil
    var opensInChosenApplication = false

    var pane: PaneModel { sourcePane ?? app.active }
    var items: [FileItem] { selection?.filter { $0.folderReadError == nil } ?? pane.selectedFiles(ordered: false) }
    var urls: Set<URL> { Set(items.map(\.url)) }

    var containingFolderSelection: URL? {
        guard pane.searchActive || pane.tagFilter != nil else { return nil }
        let selected = items
        guard selected.count == 1, let url = selected.first?.url,
              pane.fileSystems.allows(.list, at: url.deletingLastPathComponent()) else { return nil }
        return url
    }

    static func focused(_ app: AppModel) -> Self {
        if let window = NSApp.keyWindow as? DropStackWindow, window.app === app {
            return window.commandContext(for: app)
        }
        return Self(app: app)
    }

    var transferDirectory: URL? {
        if let drop { return drop.directory }
        if dropStack != nil { return app.active.fileWriteDirectory }
        return app.transferDestination(from: pane)
    }

    func canTransfer(move: Bool) -> Bool {
        guard let directory = transferDirectory else { return false }
        if let drop { return app.allowsTransfer(drop.urls, to: directory, move: move) }
        if let dropStack { return app.allowsTransfer(dropStack, to: directory, move: move) }
        return pane.fileSystems.allowsTransfer(Array(urls), to: directory, move: move, knownItems: items)
    }

    func transfer(move: Bool) {
        if let drop {
            app.dropTransfer(drop.urls, into: drop.directory, move: move, destinationPane: drop.pane, sourceStack: drop.sourceStack)
        }
        else if let dropStack { app.transferIntoActivePane(dropStack, move: move) }
        else { app.transfer(urls, move: move, from: pane) }
    }
}

struct AppCommand: Identifiable {
    let id: String
    let title: String
    let section: CommandSection
    var shortcuts: [CommandShortcut] = []
    var menu: CommandMenuLocation? = nil
    var group = 0
    var inPalette = true
    var inShortcuts = true
    var worksInSettings = false
    var toolbar: CommandToolbar? = nil
    var bareDeleteKeyCodesInPane: Set<UInt16> = []
    var menuPresentation: CommandMenuPresentation = .button
    var requirement: PaneCommandRequirement = .none
    var isEnabled: (CommandContext) -> Bool = { _ in true }
    var state: ((CommandContext) -> Bool)? = nil
    var displayTitle: ((CommandContext) -> String)? = nil
    var shortcutDetail: String? = nil
    var shortcutOpensInApplication = false
    var run: ((CommandContext) -> Void)? = nil

    var canEditShortcuts: Bool {
        inShortcuts && run != nil && !["selectAll", "copyToClipboard", "paste", "openWith", "share"].contains(id)
    }

    var isPaneFocusCommand: Bool { id == "switchPane" || id == "focusDropStack" }

    var activeShortcuts: [CommandShortcut] { ShortcutPreferences.shared.bindings(for: self) }
    var usesMenuShortcut: Bool { menu != nil && !shortcutOpensInApplication }
    var extraWindowShortcuts: [CommandShortcut] {
        let menu = usesMenuShortcut ? menuBinding.map { ShortcutAssignment($0) } : nil
        return activeShortcuts.filter {
            [.window, .menu].contains($0.scope) && ShortcutAssignment($0) != menu
        }
    }
    var keys: String { activeShortcuts.map(\.text).joined(separator: " / ") }
    var menuBinding: CommandShortcut? {
        let bindings = activeShortcuts
        return bindings.first(where: \.showsInMenu) ?? bindings.first { $0.scope == .window }
    }
    var menuShortcut: KeyboardShortcut? { usesMenuShortcut ? menuBinding?.keyboardShortcut : nil }

    func shortcutContext(_ context: CommandContext) -> CommandContext {
        var shortcut = context
        shortcut.opensInChosenApplication = shortcutOpensInApplication
        return shortcut
    }

    func title(in context: CommandContext) -> String { displayTitle?(context) ?? title }

    func canRun(in context: CommandContext) -> Bool {
        guard !context.app.hasFileDialog || id == "closeOverlay" else { return false }
        return requirement.allows(context.app, in: context.pane, items: context.selection) && isEnabled(context)
    }

    @discardableResult
    func perform(in context: CommandContext) -> Bool {
        guard let run, canRun(in: context) else { return false }
        if let pane = context.sourcePane { context.app.activate(pane) }
        run(context)
        return true
    }
}

@MainActor enum CommandCatalog {
    private static let image: (CommandContext) -> Bool = { $0.urls.contains(where: FileTools.isImage) }

    static let all = fileCommands + editCommands + viewCommands + navigationCommands + toolCommands + contextualCommands
        + settingsPageCommands

    private static let fileCommands: [AppCommand] = [
        .init(id: "newWindow", title: L10n.text("New Window"), section: .window,
              shortcuts: [.init("n", scope: .system)], inPalette: false),
        .init(id: "newFolder", title: L10n.text("New Folder"), section: .files, shortcuts: [.init("n", [.command, .shift])],
              menu: .file, toolbar: .init("newFolder", "folder.badge.plus"), requirement: .destination(.createDirectory), run: { $0.app.newFolder() }),
        .init(id: "newFile", title: L10n.text("New File"), section: .files, shortcuts: [.init("n", [.command, .shift, .option])],
              menu: .file, toolbar: .init("newFile", "doc.badge.plus"), requirement: .destination(.createFile), run: { $0.app.newFile() }),
        .init(id: "projectFolder", title: L10n.text("New Project Folder…"), section: .files, menu: .file,
              toolbar: .init("projectFolder", "folder.badge.gearshape", title: L10n.text("Project Folder")),
              requirement: .destination(.createDirectory, local: true), run: { $0.app.openProjectFolder() }),
        .init(id: "newTab", title: L10n.text("New Tab"), section: .window, shortcuts: [.init("t")], menu: .file,
              toolbar: .init("newTab", "plus"), run: { $0.app.newTab(in: $0.pane) }),
        .init(id: "closeTab", title: L10n.text("Close Tab"), section: .window, shortcuts: [.init("w")], menu: .close, run: { c in
            if let tab = c.tab {
                if let group = c.app.groups.first(where: { $0.tabs.contains { $0 === tab } }),
                   let index = group.tabs.firstIndex(where: { $0 === tab }) { group.close(at: index) }
            } else { c.app.closeTab() }
        }),
        .init(id: "selectTab", title: L10n.text("Select Tab"), section: .window, inPalette: false, inShortcuts: false,
              isEnabled: { $0.tab != nil }, run: { c in
            if let tab = c.tab, let group = c.app.groups.first(where: { $0.tabs.contains { $0 === tab } }),
               let index = group.tabs.firstIndex(where: { $0 === tab }) { group.selected = index }
        }),

        .init(id: "open", title: L10n.text("Open"), section: .files,
              shortcuts: [.init(.downArrow, scope: .pane, keyCodes: [125], showsInMenu: true)],
              menu: .file, group: 1, toolbar: .init("open", "folder"),
              isEnabled: { c in c.targetURL.map { c.pane.fileSystems.allows(.list, at: $0) } ?? PaneCommandRequirement.open.allows(c.app, in: c.pane, items: c.items) }, run: {
            if let url = $0.targetURL { $0.pane.navigate(to: url) }
            else { $0.app.openFiles($0.urls, in: $0.pane) }
        }),
        .init(id: "openWith", title: L10n.text("Open With"), section: .files, menu: .file, group: 1, inPalette: false,
              isEnabled: { $0.pane.fileSystems.canOpenInApplication($0.items) }, run: { c in
            if let url = c.targetURL { c.app.open(c.items, with: url) }
        }),
        .init(id: "editWithTool", title: L10n.text("Edit File"), section: .files, shortcuts: [.init("e")], menu: .file, group: 1,
              isEnabled: { ExternalToolStore.shared.editor(in: $0) != nil },
              run: { context in ExternalToolStore.shared.editor(in: context)?.run(in: context) }),
        .init(id: "quickLook", title: L10n.text("Quick Look"), section: .files, shortcuts: [.init(.space, [], scope: .pane, keyCodes: [49])],
              menu: .file, group: 1, toolbar: .init("quickLook", "eye"),
              isEnabled: { c in c.items.contains { c.pane.fileSystems.canPreview($0) } }, run: { c in
            if let responder = c.responder { responder.togglePreview(c.app, focusResponder: false) }
            else { c.app.toggleQuickLook() }
        }),
        .init(id: "getInfo", title: L10n.text("Get Info"), section: .files, shortcuts: [.init("i")], menu: .file, group: 2,
              requirement: .localSelection, run: { $0.app.getInfo($0.urls) }),
        .init(id: "calculateFolderSizes", title: L10n.text("Calculate Folder Sizes"), section: .tools, shortcuts: [.init("s", [.command, .shift])],
              menu: .file, group: 2, isEnabled: { c in c.items.contains { c.pane.canCalculateFolderSize($0) } }, run: { c in
            c.pane.calculateFolderSizes(for: c.items) { [weak app = c.app] message in app?.alert = message }
        }),
        .init(id: "copyPath", title: L10n.text("Copy Path"), section: .files, menu: .file, group: 2,
              toolbar: .init("copyPath", "link"), isEnabled: { $0.targetURL != nil || $0.pane.fileDirectory != nil }, run: { c in
            if let target = c.targetURL {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(target.isFileURL ? target.path : target.absoluteString, forType: .string)
            } else if c.selection != nil {
                let paths = c.urls.map { $0.isFileURL ? $0.path : $0.absoluteString }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(paths.sorted().joined(separator: "\n"), forType: .string)
            } else { c.app.copyPath() }
        }),
        .init(id: "terminal", title: L10n.text("Open in Terminal"), section: .files, menu: .file, group: 2,
              toolbar: .init("terminal", "apple.terminal", title: L10n.text("Terminal")),
              isEnabled: { c in
                  let url = c.targetURL ?? (c.selection != nil ? c.items.first?.url : c.pane.fileDirectory)
                  return url.flatMap { c.pane.fileSystems.nativeURL(at: $0) } != nil
              }, run: { c in
            if let url = c.targetURL { c.app.openTerminal(at: url) }
            else if c.selection != nil, let first = c.items.sorted(by: { $0.url.path < $1.url.path }).first {
                c.app.openTerminal(at: first.isDirectory ? first.url : first.url.deletingLastPathComponent())
            } else { c.app.openTerminal() }
        }),
        .init(id: "revealInFinder", title: L10n.text("Reveal in Finder"), section: .files, menu: .file, group: 2,
              requirement: .localSelection, run: { c in
            NSWorkspace.shared.activateFileViewerSelecting(c.urls.compactMap { c.pane.fileSystems.nativeURL(at: $0) })
        }),
    ]

    private static let editCommands: [AppCommand] = [
        .init(id: "undo", title: L10n.text("Undo"), section: .files, shortcuts: [.init("z")], menu: .history,
              displayTitle: { $0.app.undoTitle ?? L10n.text("Undo") }, run: { $0.app.undo() }),
        .init(id: "redo", title: L10n.text("Redo"), section: .files, shortcuts: [.init("z", [.command, .shift])], menu: .history,
              displayTitle: { $0.app.redoTitle ?? L10n.text("Redo") }, run: { $0.app.redo() }),
        .init(id: "selectAll", title: L10n.text("Select All"), section: .files,
              shortcuts: [.init("a", scope: .pane, nonLatinKeyCode: 0)],
              isEnabled: { $0.dropStack != nil || $0.pane.fileDirectory != nil }, run: { c in
            if c.dropStack != nil { c.app.selectAllInDropStack() }
            else if let responder = c.responder ?? c.pane.previewCommands { responder.selectFiles() }
            else { c.pane.selection = Set(c.pane.visibleFiles(ordered: false).map(\.url)) }
        }),
        .init(id: "quickSelect", title: L10n.text("Quick Select…"), section: .files,
              shortcuts: [.init("s", nonLatinKeyCode: 1)], menu: .edit, requirement: .fileDirectory,
              run: { $0.app.toggleQuickSelect() }),
        .init(id: "selectFiles", title: L10n.text("Select Files"), section: .files, requirement: .fileDirectory,
              run: { $0.pane.applyQuickSelection(.replace, to: $0.pane.visibleFiles(ordered: false).filter { !$0.expandable }) }),
        .init(id: "selectFolders", title: L10n.text("Select Folders"), section: .files, requirement: .fileDirectory,
              run: { $0.pane.applyQuickSelection(.replace, to: $0.pane.visibleFiles(ordered: false).filter(\.expandable)) }),
        .init(id: "invertSelection", title: L10n.text("Invert Selection"), section: .files, requirement: .fileDirectory,
              run: { $0.pane.applyQuickSelection(.invert, to: $0.pane.visibleFiles(ordered: false)) }),
        .init(id: "copyToClipboard", title: L10n.text("Copy"), section: .files,
              shortcuts: [.init("c", scope: .pane, nonLatinKeyCode: 8)],
              isEnabled: { $0.pane.fileSystems.allowsTransfer(Array($0.urls), to: nil, move: false, knownItems: $0.items) }, run: {
            _ = $0.responder?.writeSelection(to: .general) ?? PaneFilePasteboard.write($0.items.map(\.url), to: .general)
        }),
        .init(id: "paste", title: L10n.text("Paste"), section: .files, shortcuts: [.init("v", scope: .pane, nonLatinKeyCode: 9)],
              requirement: .destination(.write), run: { c in
            if let directory = c.pane.fileWriteDirectory {
                c.app.dropTransfer(PaneFilePasteboard.read(from: .general), into: directory, move: false, destinationPane: c.pane)
            }
        }),
        .init(id: "search", title: L10n.text("Find Files…"), section: .navigation, shortcuts: [.init("f")], menu: .edit,
              requirement: .directory(.list), run: { $0.app.activateSearch() }),
        .init(id: "stopSearch", title: L10n.text("Stop Search"), section: .navigation,
              shortcuts: [.init(.escape, [], scope: .pane, keyCodes: [53])], menu: .edit,
              isEnabled: { $0.pane.canStopSearch && !$0.app.showShortcuts && !$0.app.showSearchOptions },
              run: { $0.pane.stopSearch() }),
        .init(id: "clearSearch", title: L10n.text("Clear Search"), section: .navigation, menu: .edit,
              isEnabled: { $0.pane.canClearSearch }, run: { $0.pane.clearSearch() }),
        .init(id: "rename", title: L10n.text("Rename…"), section: .files,
              shortcuts: [.init(.f2, []), .init(.return, [], scope: .pane, keyCodes: [36, 76])], menu: .edit, group: 1,
              toolbar: .init("rename", "pencil", title: L10n.text("Rename")), requirement: .selection(.rename),
              isEnabled: { c in c.urls.count == 1 || c.urls.allSatisfy { c.pane.fileSystems.allows(.renameBatch, at: $0) } }, run: {
            $0.app.beginRename($0.urls, in: $0.pane)
        }),
        .init(id: "duplicate", title: L10n.text("Duplicate"), section: .files, shortcuts: [.init("d")], menu: .edit, group: 1,
              toolbar: .init("duplicate", "plus.square.on.square"), requirement: .duplicate, run: { $0.app.duplicate($0.urls) }),
        .init(id: "trash", title: L10n.text("Move to Trash"), section: .files, shortcuts: [.init(.delete)], menu: .edit, group: 2,
              toolbar: .init("trash", "trash", title: L10n.text("Trash")), bareDeleteKeyCodesInPane: [51, 117],
              isEnabled: { c in
            PaneCommandRequirement.selection(.trash).allows(c.app, in: c.pane, items: c.selection) ||
                c.pane.fileSystems.canDeleteWithoutTrash(c.urls)
        }, displayTitle: { c in
            c.pane.fileSystems.canDeleteWithoutTrash(c.urls) ? L10n.text("Delete Immediately…") : L10n.text("Move to Trash")
        }, run: { $0.app.trash($0.urls, in: $0.pane) }),
        .init(id: "deleteNow", title: L10n.text("Delete Immediately…"), section: .files, shortcuts: [.init(.delete, [.command, .option])],
              menu: .edit, group: 2, requirement: .selection(.delete), run: { $0.app.deleteImmediately($0.urls, in: $0.pane) }),
    ]

    private static let viewCommands: [AppCommand] = [
        viewMode("asIcons", L10n.text("As Icons"), 1, "square.grid.2x2"),
        viewMode("asList", L10n.text("As List"), 0, "list.bullet"),
        viewMode("asColumns", L10n.text("As Columns"), 2, "rectangle.split.3x1"),
        viewMode("asFlat", L10n.text("Flat View"), PaneModel.flatViewMode, "list.bullet.indent"),
        viewMode("asGallery", L10n.text("Gallery View"), PaneModel.galleryViewMode, "squares.below.rectangle"),
        .init(id: "dual", title: L10n.text("Dual Browser"), section: .view, menu: .view, group: 1,
              toolbar: .init("dual", "rectangle.split.2x1"), state: { $0.app.dual },
              displayTitle: { $0.app.dual ? L10n.text("Show One Pane") : L10n.text("Show Two Panes") }, run: { $0.app.dual.toggle() }),
        .init(id: "toggleDropStack", title: L10n.text("Drop Stack"), section: .view, menu: .view, group: 1,
              state: { $0.app.dropStackOpen }, run: { context in
            if context.app.dropStackOpen { context.app.closeDropStack() }
            else { context.app.showDropStack() }
        }),
        .init(id: "swap", title: L10n.text("Swap Panes"), section: .view, menu: .view, group: 1,
              toolbar: .init("swap", "arrow.left.arrow.right", title: L10n.text("Swap Panes (toolbar)")),
              isEnabled: { $0.app.dual }, run: { $0.app.swapPanes() }),
        .init(id: "clonePane", title: L10n.text("Clone Pane"), section: .view, menu: .view, group: 1,
              toolbar: .init("clonePane", "rectangle.on.rectangle",
                             tip: L10n.text("Open the current folder in the other pane")),
              requirement: .directory(.list), run: { c in
            if let folder = c.pane.fileDirectory { c.app.openFolderInOtherPane(folder, from: c.pane) }
        }),
        .init(id: "sidebar", title: L10n.text("Sidebar"), section: .view, menu: .view, group: 1,
              state: { $0.app.sidebarVisibility != .detailOnly },
              displayTitle: { $0.app.sidebarVisibility == .detailOnly ? L10n.text("Show Sidebar") : L10n.text("Hide Sidebar") }, run: {
            $0.app.sidebarVisibility = $0.app.sidebarVisibility == .detailOnly ? .all : .detailOnly
        }),
        .init(id: "toggleInfoPanel", title: L10n.text("Info Panel"), section: .view,
              shortcuts: [.init("i", [.command, .option])], menu: .view, group: 1,
              toolbar: .init("info", "info.circle"), state: { $0.app.showInfo },
              displayTitle: { $0.app.showInfo ? L10n.text("Hide Info Panel") : L10n.text("Show Info Panel") }, run: { $0.app.showInfo.toggle() }),
        .init(id: "transfers", title: L10n.text("Transfers"), section: .view, menu: .view, group: 1,
              toolbar: .init("transfers", "arrow.up.arrow.down"), state: { $0.app.showTransfers }, run: { context in
            if context.app.showTransfers { context.app.closeTransfers() }
            else { context.app.openTransfers() }
        }),
        .init(id: "reload", title: L10n.text("Reload"), section: .view, shortcuts: [.init("r", [.command, .option])], menu: .view, group: 2,
              toolbar: .init("reload", "arrow.clockwise"), run: { $0.app.reloadActivePane() }),
        .init(id: "sortBy", title: L10n.text("Sort by"), section: .view, menu: .view, group: 2, inPalette: false,
              inShortcuts: false, isEnabled: { c in
                  c.pane.location is NetworkPane || c.pane.viewMode != 2 || c.pane.fileContent != .folder
              }, run: { c in
            guard let column = c.text else { return }
            if let network = c.pane.location as? NetworkPane {
                let current = network.viewState.sort
                let ascending = c.flag ?? (column != current.column || !current.ascending)
                network.viewState.sort = NetworkServerSort(column: column, ascending: ascending)
            } else {
                c.pane.sort(by: column, ascending: c.flag)
            }
        }),
        fileViewOption("foldersFirst", L10n.text("Keep Folders on Top"), \.foldersFirst, group: 2),
        .init(id: "hidden", title: L10n.text("Hidden Files"), section: .view, shortcuts: [.init(".", [.command, .shift])], menu: .view, group: 3,
              toolbar: .init("hidden", "eye.slash"), requirement: .directory(.list), state: { $0.pane.showHidden },
              displayTitle: { $0.pane.showHidden ? L10n.text("Hide Hidden Files") : L10n.text("Show Hidden Files") }, run: { $0.pane.toggleHidden() }),
        fileViewOption("showExtensions", L10n.text("Show File Extensions"), \.showExtensions, hideTitle: L10n.text("Hide File Extensions")),
        fileViewOption("iconPreviews", L10n.text("Show Icon Previews"), \.iconPreviews, hideTitle: L10n.text("Hide Icon Previews")),
        fileViewOption("calculateAllFolderSizes", L10n.text("Calculate All Folder Sizes"), \.calculateAllFolderSizes),
        .init(id: "customizeToolbar", title: L10n.text("Customize Toolbar…"), section: .view, menu: .view, group: 4, run: { $0.app.showCustomize = true }),
        .init(id: "restoreToolbar", title: L10n.text("Restore Toolbar Defaults"), section: .view, menu: .view, group: 4, run: { $0.app.toolbarModel.restoreDefaults() }),
        .init(id: "toolbarLabels", title: L10n.text("Toolbar Labels"), section: .view, inPalette: false, inShortcuts: false,
              displayTitle: { $0.app.toolbarModel.showLabels ? L10n.text("Icon Only") : L10n.text("Icon and Text") }, run: {
            $0.app.toolbarModel.showLabels.toggle()
            $0.app.toolbarModel.save()
        }),
        interfaceSize("increaseInterface", L10n.text("Increase Interface Size"), "+", step: 1),
        interfaceSize("decreaseInterface", L10n.text("Decrease Interface Size"), "-", step: -1),
        .init(id: "actions", title: L10n.text("Actions…"), section: .view, shortcuts: [.init("k")], menu: .view, group: 5, inPalette: false, run: {
            $0.app.toggleCommandPalette(dropStackSelection: $0.dropStack)
        }),
        .init(id: "shortcuts", title: L10n.text("Keyboard Shortcuts"), section: .view, shortcuts: [.init("k", [.command, .option])],
              menu: .view, group: 5, displayTitle: { $0.app.showShortcuts ? L10n.text("Hide Keyboard Shortcuts") : L10n.text("Keyboard Shortcuts") }, run: { $0.app.showShortcuts.toggle() }),
    ]

    private static let navigationCommands: [AppCommand] = [
        .init(id: "back", title: L10n.text("Back"), section: .navigation, shortcuts: [.init(.leftArrow), .init("[", scope: .window)],
              menu: .go, isEnabled: { $0.pane.canGoBack }, run: { $0.pane.goBack() }),
        .init(id: "forward", title: L10n.text("Forward"), section: .navigation, shortcuts: [.init(.rightArrow), .init("]", scope: .window)],
              menu: .go, isEnabled: { $0.pane.canGoForward }, run: { $0.pane.goForward() }),
        .init(id: "enclosing", title: L10n.text("Enclosing Folder"), section: .navigation, shortcuts: [.init(.upArrow)], menu: .go,
              toolbar: .init("enclosing", "chevron.up"), bareDeleteKeyCodesInPane: [51],
              isEnabled: { $0.pane.canGoUp }, run: { $0.pane.goUp() }),
        .init(id: "goToFolder", title: L10n.text("Go to…"), section: .navigation, shortcuts: [.init("g", [.command, .shift])],
              menu: .go, group: 1, toolbar: .init("connect", "arrow.right.circle", title: L10n.text("Go to")), run: { $0.app.openGoTo() }),
        .init(id: "connectToServer", title: L10n.text("Connect to…"), section: .navigation,
              shortcuts: [.init(.return, [], scope: .network, keyCodes: [36, 76])], menu: .go, group: 1,
              isEnabled: { c in
                  guard let server = c.server else { return true }
                  guard let location = c.pane.location as? NetworkPane else { return false }
                  return location.browser.connecting == nil && location.browser.servers.contains { $0.id == server.id }
              },
              displayTitle: { $0.server == nil ? L10n.text("Connect to…") : L10n.text("Connect") }, run: { c in
            if let server = c.server, let location = c.pane.location as? NetworkPane {
                location.viewState.selectedID = server.id
                c.app.connect(.server(server), in: c.pane)
            } else { c.app.openConnect() }
        }),
        .init(id: "switchPane", title: L10n.text("Switch Pane"), section: .navigation, shortcuts: [.init(.tab, [], scope: .pane, keyCodes: [48])],
              run: { _ = $0.app.focusOtherPane(from: $0.pane) }),
        .init(id: "focusLeftPane", title: L10n.text("Focus Left Pane"), section: .navigation, menu: .go, group: 2, run: { context in
            context.app.focusContent(of: context.app.groups[0].current)
        }),
        .init(id: "focusRightPane", title: L10n.text("Focus Right Pane"), section: .navigation, menu: .go, group: 2,
              isEnabled: { $0.app.dual }, run: { context in
            context.app.focusContent(of: context.app.groups[1].current)
        }),
        .init(id: "focusDropStack", title: L10n.text("Focus Drop Stack"), section: .navigation,
              shortcuts: [.init(.tab, [.shift], scope: .pane, keyCodes: [48])],
              run: { _ = $0.app.focusDropStack(from: $0.pane) }),
        .init(id: "focusActivePane", title: L10n.text("Focus File Pane"), section: .navigation,
              shortcuts: [.init(.tab, [], scope: .dropStack, keyCodes: [48])],
              inPalette: false, isEnabled: { $0.app.canFocusContent(of: $0.app.active) }, run: { context in
            if context.dropStack != nil { context.app.closeDropStack() }
            _ = context.app.focusActivePane()
        }),
        .init(id: "closeOverlay", title: L10n.text("Close Overlay"), section: .window, shortcuts: [.init(.escape, [], scope: .window)],
              inPalette: false, inShortcuts: false, isEnabled: {
                  let app = $0.app
                  return app.hasFileDialog || (app.showTransfers && !app.transfersPinned) || app.showPalette || app.showGoTo
                      || app.showQuickSelect || app.showShortcuts || app.showSearchOptions
              }, run: { c in
            if c.app.hasFileDialog { c.app.dismissFileDialog() }
            else if c.app.showQuickSelect { c.app.dismissFileOverlay(\.showQuickSelect) }
            else if c.app.showTransfers, !c.app.transfersPinned { c.app.closeTransfers() }
            else if c.app.showPalette { c.app.dismissFileOverlay(\.showPalette) }
            else if c.app.showGoTo { c.app.dismissFileOverlay(\.showGoTo) }
            else if c.app.showSearchOptions { c.app.dismissFileOverlay(\.showSearchOptions) }
            else if c.app.showShortcuts { c.app.showShortcuts = false }
        }),
    ]

    private static func makeLink(_ id: String, _ title: String, kind: LocalLinkKind, inOtherPane: Bool) -> AppCommand {
        .init(id: id, title: title, section: .files, menu: .tools, group: 1, requirement: .localSelection,
              isEnabled: { $0.dropStack == nil && $0.app.linkDestination(from: $0.pane, inOtherPane: inOtherPane) != nil },
              run: { $0.app.makeLinks($0.urls, kind: kind, from: $0.pane, inOtherPane: inOtherPane, title: title) })
    }

    private static let toolCommands: [AppCommand] = [
        .init(id: "copyTo", title: L10n.text("Copy to…"), section: .files, menu: .tools, group: 1,
              requirement: .chooseTransfer(move: false), run: { $0.app.chooseFolderAndTransfer($0.urls, move: false) }),
        .init(id: "moveTo", title: L10n.text("Move to…"), section: .files, menu: .tools, group: 1,
              requirement: .chooseTransfer(move: true), run: { $0.app.chooseFolderAndTransfer($0.urls, move: true) }),
        .init(id: "copyToPane", title: L10n.text("Copy to Pane"), section: .files, shortcuts: [.init(.f5, [])], menu: .tools,
              toolbar: .init("copy", "doc.on.doc", title: L10n.text("Copy")), isEnabled: { $0.canTransfer(move: false) },
              displayTitle: { $0.dropStack == nil ? L10n.text("Copy to Other Pane") : L10n.text("Copy into Active Pane") }, run: { $0.transfer(move: false) }),
        .init(id: "moveToPane", title: L10n.text("Move to Pane"), section: .files, shortcuts: [.init(.f6, [])], menu: .tools,
              toolbar: .init("move", "arrow.right.doc.on.clipboard", title: L10n.text("Move")), isEnabled: { $0.canTransfer(move: true) },
              displayTitle: { $0.dropStack == nil ? L10n.text("Move to Other Pane") : L10n.text("Move into Active Pane") }, run: { $0.transfer(move: true) }),
        makeLink("makeAliasHere", L10n.text("Make Alias Here"), kind: .alias, inOtherPane: false),
        makeLink("makeAliasInOtherPane", L10n.text("Make Alias in Other Pane"), kind: .alias, inOtherPane: true),
        makeLink("makeSymlinkHere", L10n.text("Make Symlink Here"), kind: .symlink, inOtherPane: false),
        makeLink("makeSymlinkInOtherPane", L10n.text("Make Symlink in Other Pane"), kind: .symlink, inOtherPane: true),
        .init(id: "addToDropStack", title: L10n.text("Add to Drop Stack"), section: .files, shortcuts: [.init(.f9, [])],
              menu: .tools, requirement: .localSelection, run: {
            $0.app.addToDropStack($0.urls.sorted { $0.path < $1.path })
        }),
        .init(id: "removeFromDropStack", title: L10n.text("Remove from Drop Stack"), section: .files,
              shortcuts: [.init(.delete, [], scope: .dropStack, keyCodes: [51]), .init(.deleteForward, [], scope: .dropStack, keyCodes: [117])],
              inPalette: false, isEnabled: { $0.dropStack?.isEmpty == false }, run: { c in
            c.app.removeFromDropStack(Set(c.dropStack ?? []))
        }),
        .init(id: "archiveProject", title: L10n.text("Archive Project…"), section: .tools, menu: .tools, group: 1,
              requirement: .localSelection, isEnabled: { $0.items.count == 1 && $0.items.first?.isDirectory == true }, run: {
            $0.app.archiveFolder = $0.items.first?.url
        }),
        .init(id: "optimize", title: L10n.text("Optimize Images…"), section: .tools, menu: .tools, group: 1,
              toolbar: .init("optimize", "photo", title: L10n.text("Optimize")), requirement: .localSelection,
              isEnabled: image, run: { $0.app.optimizeImages($0.urls) }),
        .init(id: "dupes", title: L10n.text("Find Duplicates…"), section: .tools, menu: .tools, group: 1,
              requirement: .localDirectory, run: { $0.app.findDuplicates() }),
        .init(id: "compare", title: L10n.text("Compare Folders…"), section: .tools, menu: .tools, group: 1,
              requirement: .comparisonDirectories, run: { $0.app.compareFolders() }),
        .init(id: "touch", title: L10n.text("Touch"), section: .files, toolbar: .init("touch", "clock"),
              requirement: .localSelection, run: { $0.app.touch($0.urls) }),
        .init(id: "airdrop", title: L10n.text("AirDrop"), section: .files, toolbar: .init("airdrop", "airplayaudio"),
              requirement: .localSelection, run: { $0.app.airDrop($0.urls) }),
        .init(id: "favorites", title: L10n.text("Add to Favorites"), section: .files,
              isEnabled: { c in c.items.contains(where: c.app.canFavorite) }, run: { c in
            c.app.addFavorites(c.items.filter(c.app.canFavorite).map(\.url), in: c.pane)
        }),
        .init(id: "newConnection", title: L10n.text("New Connection…"), section: .navigation, menu: .go, group: 1,
              run: { $0.app.showConnectionForm(in: $0.pane) }),
        .init(id: "saveConnection", title: L10n.text("Save Connection…"), section: .navigation, menu: .go, group: 1,
              isEnabled: { $0.app.canSaveConnection(in: $0.pane) }, run: { $0.app.saveCurrentConnection(in: $0.pane) }),
        .init(id: "showInFolder", title: L10n.text("Show in Folder"), section: .navigation, inPalette: false, inShortcuts: false,
              isEnabled: { $0.containingFolderSelection != nil }, run: { c in
            if let url = c.containingFolderSelection {
                c.pane.filter = ""
                c.pane.navigate(to: url.deletingLastPathComponent(), selecting: url)
            }
        }),
        .init(id: "containingFolderInNewTab", title: L10n.text("Containing Folder in New Tab"), section: .navigation,
              inPalette: false, inShortcuts: false, isEnabled: { $0.containingFolderSelection != nil }, run: { c in
            guard let url = c.containingFolderSelection else { return }
            c.app.newTab(in: c.pane, at: url.deletingLastPathComponent(), selecting: url)
        }),
        .init(id: "containingFolderInNewWindow", title: L10n.text("Containing Folder in New Window"), section: .navigation,
              inPalette: false, inShortcuts: false,
              isEnabled: { $0.app.openFileWindow != nil && $0.containingFolderSelection != nil }, run: { c in
            guard let url = c.containingFolderSelection else { return }
            c.app.openFileWindow?(FileWindowRequest(folder: url.deletingLastPathComponent(), selection: url))
        }),
        .init(id: "showPackageContents", title: L10n.text("Show Package Contents"), section: .navigation,
              inPalette: false, inShortcuts: false, isEnabled: { c in
            let items = c.items
            guard items.count == 1, let item = items.first, item.isPackage else { return false }
            return c.pane.fileSystems.allows(.list, at: item.url)
        }, run: { c in
            guard let item = c.items.first else { return }
            c.pane.filter = ""
            c.pane.navigate(to: item.url)
        }),
        .init(id: "newFolderWithSelection", title: L10n.text("New Folder with Selection…"), section: .files,
              inPalette: false, inShortcuts: false,
              isEnabled: { $0.app.groupingDirectory(for: $0.items) != nil }, run: {
            $0.app.newFolder(containing: $0.items, in: $0.pane)
        }),
        .init(id: "openInNewTab", title: L10n.text("Open in New Tab"), section: .navigation, inPalette: false, inShortcuts: false,
              isEnabled: { c in c.targetURL.map { c.pane.fileSystems.allows(.list, at: $0) } == true }, run: { c in
            if let url = c.targetURL, let group = c.app.groups.first(where: { $0.current === c.pane }) {
                group.newTab(at: url)
            }
        }),
        .init(id: "openInOtherPane", title: L10n.text("Open in Other Pane"), section: .navigation, inPalette: false, inShortcuts: false,
              isEnabled: { c in c.app.dual && c.targetURL.map { c.pane.fileSystems.allows(.list, at: $0) } == true }, run: { c in
            if let url = c.targetURL { c.app.openFolderInOtherPane(url, from: c.pane) }
        }),
        .init(id: "eject", title: L10n.text("Eject"), section: .files, inPalette: false, inShortcuts: false,
              isEnabled: { c in c.targetURL.flatMap { c.pane.fileSystems.nativeURL(at: $0) } != nil }, run: { c in
            if let url = c.targetURL { c.app.eject(url) }
        }),
        .init(id: "share", title: L10n.text("Share"), section: .files, inPalette: false,
              requirement: .localSelection, run: { c in
            if let name = sharingServices.first(where: { $0.rawValue == c.text }),
               let service = NSSharingService(named: name) {
                let urls = c.urls.sorted { $0.path < $1.path }
                if service.canPerform(withItems: urls) { service.perform(withItems: urls) }
            }
        }),
        .init(id: "newTag", title: L10n.text("New Tag…"), section: .files, inPalette: false, inShortcuts: false,
              requirement: .selection(.write), run: { $0.app.newTag(for: $0.urls) }),
        .init(id: "removeTags", title: L10n.text("Remove All Tags"), section: .files, inPalette: false, inShortcuts: false,
              requirement: .selection(.write), run: { $0.app.removeAllTags($0.urls) }),
        .init(id: "showSavedSearch", title: L10n.text("Open Saved Search"), section: .navigation, inPalette: false, inShortcuts: false,
              isEnabled: { $0.savedSearch != nil }, run: { c in
            if let search = c.savedSearch {
                if c.pane.savedSearchID == search.id { c.pane.clearTag(); c.pane.load() }
                else { c.pane.showSaved(search) }
            }
        }),
        .init(id: "browseTag", title: L10n.text("Browse Tag"), section: .navigation, inPalette: false, inShortcuts: false,
              isEnabled: { $0.text != nil }, run: { c in
            if let tag = c.text {
                if c.pane.tagFilter == tag && c.pane.savedSearchID == nil { c.pane.clearTag(); c.pane.load() }
                else { c.pane.showTag(tag) }
            }
        }),
        .init(id: "sidebarSection", title: L10n.text("Sidebar Section"), section: .view, inPalette: false, inShortcuts: false,
              isEnabled: { $0.text != nil }, run: { c in
            guard let section = c.text, let hidden = c.flag else { return }
            let raw = UserDefaults.standard.string(forKey: "hiddenSidebarSections") ?? ""
            var sections = Set(raw.split(separator: ",").map(String.init))
            if hidden { sections.insert(section) } else { sections.remove(section) }
            UserDefaults.standard.set(sections.sorted().joined(separator: ","), forKey: "hiddenSidebarSections")
        }),
        .init(id: "fileColumn", title: L10n.text("File List Column"), section: .view, inPalette: false, inShortcuts: false,
              isEnabled: { $0.text != nil }, run: { c in
            guard let id = c.text else { return }
            let neededLocalAccess = FileAccessMetadata.needsLocalRead
            var visible = FileTableView.Coordinator.visibleColumns()
            if !visible.insert(id).inserted { visible.remove(id) }
            UserDefaults.standard.set(Array(visible), forKey: "fileColumns")
            if !neededLocalAccess && FileAccessMetadata.needsLocalRead { c.app.refresh() }
        }),
    ]

    private static let contextualCommands: [AppCommand] = [
        .init(id: "removeFavorite", title: L10n.text("Remove from Favorites"), section: .navigation, inPalette: false, inShortcuts: false,
              isEnabled: { $0.targetURL != nil }, run: { c in
            if let url = c.targetURL { c.app.favorites.remove(url) }
        }),
        .init(id: "editSavedSearch", title: L10n.text("Edit…"), section: .navigation, inPalette: false, inShortcuts: false,
              isEnabled: { $0.savedSearch != nil }, run: { $0.app.savedSearchDialog = $0.savedSearch }),
        .init(id: "removeSavedSearch", title: L10n.text("Remove from Sidebar"), section: .navigation, inPalette: false, inShortcuts: false,
              isEnabled: { $0.savedSearch != nil }, run: { c in
            if let search = c.savedSearch {
                if c.pane.savedSearchID == search.id { c.pane.clearTag(); c.pane.load() }
                SavedSearchStore.shared.remove(search.id)
            }
        }),
        .init(id: "removeSidebarTag", title: L10n.text("Remove from Sidebar"), section: .navigation, inPalette: false, inShortcuts: false,
              isEnabled: { $0.text != nil }, run: { c in if let tag = c.text { TagStore.shared.remove(tag) } }),
        .init(id: "removeSearchSuggestion", title: L10n.text("Remove from Search History"), section: .navigation, inPalette: false, inShortcuts: false,
              isEnabled: { $0.searchSuggestion?.isRecent == true }, run: { c in
            if let suggestion = c.searchSuggestion { SearchHistory.remove(suggestion) }
        }),
        .init(id: "sidebarSettings", title: L10n.text("Sidebar Settings…"), section: .view, inPalette: false, inShortcuts: false, run: {
            $0.app.settingsPage = SettingsPage.window
            $0.app.showSettings = true
        }),
        .init(id: "clearDropStack", title: L10n.text("Clear Drop Stack"), section: .files, inShortcuts: false,
              isEnabled: { !$0.app.dropStack.isEmpty }, run: { c in
            c.app.removeFromDropStack(Set(c.app.dropStack), clearing: true)
            c.app.closeDropStack()
        }),
        .init(id: "browseNetwork", title: L10n.text("Browse Network"), section: .navigation, menu: .go, group: 1, run: {
            if !($0.pane.location is NetworkPane) { $0.pane.openLocation(NetworkPane(browser: $0.app.network)) }
        }),
        .init(id: "savedSearch", title: L10n.text("New Saved Search…"), section: .navigation, requirement: .localDirectory, run: { $0.app.openNewSavedSearch() }),
        .init(id: "askAI", title: L10n.text("Search with AI"), section: .navigation, inPalette: false, inShortcuts: false,
              requirement: .localDirectory, run: { c in
            if let text = c.text { c.pane.askAI(text) }
        }),
        .init(id: "whatsNew", title: L10n.text("What’s New…"), section: .window,
              run: { $0.app.showWhatsNew = true }),
        .init(id: "settings", title: L10n.text("Settings…"), section: .window, shortcuts: [.init(",")], menu: .settings,
              toolbar: .init("customize", "gearshape", title: L10n.text("Settings")), run: { $0.app.showSettings = true })
    ]

    private static let settingsPageCommands = SettingsPage.allCases.map { page in
        AppCommand(id: "settingsPage:\(page.id)", title: L10n.format("Settings › %@", page.title), section: .window,
                   worksInSettings: true, run: { context in
            context.app.settingsPage = page
            context.app.showSettings = true
        })
    }

    static let sharingServices: [NSSharingService.Name] = [.sendViaAirDrop, .composeEmail, .composeMessage]

    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    static let viewModes = ["asIcons", "asList", "asColumns", "asFlat", "asGallery"].map { CommandCatalog[$0] }

    static subscript(id: String) -> AppCommand {
        guard let command = byID[id] else { preconditionFailure(L10n.format("Unknown Crossbelt command: %@", "\(id)")) }
        return command
    }

    static func command(for event: NSEvent, scope: CommandShortcut.Scope) -> AppCommand? {
        all.first { command in command.activeShortcuts.contains { $0.scope == scope && $0.matches(event) } }
    }

    private static func viewMode(_ id: String, _ title: String, _ mode: Int, _ symbol: String) -> AppCommand {
        .init(id: id, title: title, section: .view, menu: .view,
              toolbar: .init(id, symbol),
              isEnabled: { mode != PaneModel.flatViewMode || $0.pane.canShowFlatView },
              state: {
                  let pane = $0.pane
                  let displayedMode = pane.viewMode == PaneModel.flatViewMode && !pane.isFlatView ? 0 : pane.viewMode
                  return displayedMode == mode
              }, run: { $0.app.setViewMode(mode, in: $0.pane) })
    }

    private static func fileViewOption(
        _ id: String, _ title: String, _ setting: ReferenceWritableKeyPath<FileViewPreferences, Bool>,
        group: Int = 3, hideTitle: String? = nil
    ) -> AppCommand {
        .init(id: id, title: title, section: .view, menu: .view, group: group,
              menuPresentation: hideTitle == nil ? .toggle : .stateTitle,
              state: { _ in FileViewPreferences.shared[keyPath: setting] },
              displayTitle: { _ in
                  FileViewPreferences.shared[keyPath: setting] ? hideTitle ?? title : title
              },
              run: { _ in FileViewPreferences.shared[keyPath: setting].toggle() })
    }

    private static func interfaceSize(_ id: String, _ title: String, _ key: KeyEquivalent, step: Int) -> AppCommand {
        .init(id: id, title: title, section: .view, shortcuts: [.init(key)], menu: .view, group: 4,
              isEnabled: { _ in
                  let current = UIScale.clampedIndex(UserDefaults.standard.object(forKey: "textSize") as? Int ?? 1)
                  return UIScale.factors.indices.contains(current + step)
              }, run: { _ in
            let current = UIScale.clampedIndex(UserDefaults.standard.object(forKey: "textSize") as? Int ?? 1)
            UserDefaults.standard.set(UIScale.clampedIndex(current + step), forKey: "textSize")
        })
    }
}
