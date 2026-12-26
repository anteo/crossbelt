import AppKit
import Foundation
import Testing
import SwiftUI
@testable import Crossbelt

@Test @MainActor func theCatalogKeepsDistinctActionsAndAllShortcutAliases() {
    let commands = CommandCatalog.all
    #expect(Set(commands.map(\.id)).count == commands.count)
    let toolbarKinds = commands.compactMap { $0.toolbar?.kind }
    #expect(Set(toolbarKinds).count == toolbarKinds.count)

    #expect(CommandCatalog["back"].shortcuts.map(\.text) == ["⌘ ←", "⌘ ["])
    #expect(CommandCatalog["rename"].shortcuts.map(\.text) == ["F2", "Return"])
    #expect(CommandCatalog["open"].menuBinding?.text == "⌘ ↓")
    #expect(CommandCatalog["open"].menuBinding?.scope == .pane)
    #expect(CommandCatalog["connectToServer"].shortcuts.first?.scope == .network)
    #expect(CommandCatalog["copyToClipboard"].keys == "⌘ C")
    #expect(CommandCatalog["copyToPane"].keys == "F5")
    #expect(commands.filter { $0.shortcuts.contains { $0.text == "F5" } }.map(\.id) == ["copyToPane"])
    #expect(Shortcuts.groups.flatMap(\.entries).filter { $0.keys == "F5" }.count == 1)
    #expect(ToolCatalog.command("copy")?.id == "copyToPane")
    #expect(ToolCatalog.command("info")?.id == "toggleInfoPanel")
    #expect(ToolCatalog.command("connect")?.id == "goToFolder")
    #expect(ToolCatalog.palette.contains("transfers"))
    #expect(ToolCatalog.defaultKinds.contains("transfers"))
    #expect(ToolCatalog.symbol("transfers") != ToolCatalog.symbol("swap"))
}

@Test @MainActor func transfersOpenWithNoJobsOrToolbarItem() {
    let app = AppModel()
    app.toolbarModel.entries = []
    let command = CommandCatalog["transfers"]
    let context = CommandContext(app: app)
    #expect(app.transfers.detailJobs.isEmpty)
    #expect(command.perform(in: context))
    #expect(app.showTransfers)

    app.openTransfers(automatically: true)
    app.closeAutomaticTransfers()
    #expect(app.showTransfers)
    #expect(!app.toolbarModel.contains("transfers"))

    #expect(command.perform(in: context))
    #expect(!app.showTransfers)
    app.openTransfers(automatically: true)
    app.closeAutomaticTransfers()
    #expect(!app.showTransfers)
}

@Test @MainActor func savedToolbarDropsExternalActionsAndKeepsBuiltInOrder() throws {
    let suite = "ToolbarLayoutTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let tool = ExternalTool()
    let command = CommandCatalog.externalTool(tool)
    #expect(command.id == tool.commandID)
    #expect(command.toolbar == nil)
    #expect(!ToolCatalog.palette.contains(command.id))

    let toolbar = ToolbarModel(defaults: defaults)
    let before = ToolbarEntry(kind: "connect")
    let after = ToolbarEntry(kind: "newFolder")
    toolbar.entries = [before, ToolbarEntry(kind: command.id), after]
    toolbar.save()

    #expect(ToolbarModel(defaults: defaults).entries == [before, after])
}

@Test @MainActor func shortcutOverridesKeepThreeBindingsAndRestoreDefaults() throws {
    let suite = "ShortcutPreferencesTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = ShortcutPreferences(defaults: defaults)
    let command = CommandCatalog["reload"]
    let keys = [KeyEquivalent("1"), KeyEquivalent("2"), KeyEquivalent("3")]
    let bindings = keys.map { ShortcutAssignment(CommandShortcut($0, .control)) }
    preferences.set(bindings, for: command)
    #expect(ShortcutPreferences(defaults: defaults).bindings(for: command).map(\.text) == ["⌃ 1", "⌃ 2", "⌃ 3"])

    preferences.set([], for: command)
    #expect(ShortcutPreferences(defaults: defaults).bindings(for: command).isEmpty)

    preferences.restoreAll()
    #expect(ShortcutPreferences(defaults: defaults).bindings(for: command).map(\.text) == command.shortcuts.map(\.text))
}

@Test @MainActor func rebindingSwitchPanePreservesTabInOtherContexts() throws {
    let suite = "PaneShortcutsTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = ShortcutPreferences(defaults: defaults)
    let switchPane = CommandCatalog["switchPane"]
    let focusDropStack = CommandCatalog["focusDropStack"]
    let focusFilePane = CommandCatalog["focusActivePane"]
    let canEditFocusShortcuts = [switchPane, focusDropStack, focusFilePane].allSatisfy(\.canEditShortcuts)
    #expect(canEditFocusShortcuts)

    preferences.set([ShortcutAssignment(CommandShortcut("j", .control, scope: .pane))], for: switchPane)
    #expect(preferences.bindings(for: switchPane).map(\.text) == ["⌃ J"])
    #expect(preferences.bindings(for: focusDropStack).map(\.text) == ["⇧ Tab"])
    #expect(preferences.bindings(for: focusFilePane).map(\.text) == ["Tab"])

    let backtab = "\u{19}"
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
                                            windowNumber: 0, context: nil, characters: backtab,
                                            charactersIgnoringModifiers: backtab, isARepeat: false, keyCode: 48))
    let recorded = try #require(CommandShortcut(recording: event, scope: .dropStack, showsInMenu: false))
    #expect(recorded.canRecord)
    #expect(ShortcutAssignment(recorded).shortcut?.matches(event) == true)
}

@Test @MainActor func paneFocusCommandsTargetFixedSides() {
    let app = AppModel()
    app.dual = true
    app.activeIndex = 0
    let context = CommandContext(app: app)
    let left = app.groups[0].current
    let right = app.groups[1].current
    let focusLeft = CommandCatalog["focusLeftPane"]
    let focusRight = CommandCatalog["focusRightPane"]

    #expect(focusLeft.shortcuts.isEmpty && focusRight.shortcuts.isEmpty)
    #expect(focusRight.perform(in: context))
    #expect(app.active === right)
    #expect(right.contentFocusRequest == 1)
    #expect(focusRight.perform(in: context))
    #expect(app.active === right)
    #expect(focusLeft.perform(in: context))
    #expect(app.active === left)
    #expect(left.contentFocusRequest == 1)

    app.dual = false
    #expect(!focusRight.perform(in: context))
    #expect(app.active === left)
}

@Test(arguments: ["a", "ф", "q"])
@MainActor func recordingUsesTheEnglishKeyRegardlessOfInputLayout(_ input: String) throws {
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0,
                                            windowNumber: 0, context: nil, characters: input,
                                            charactersIgnoringModifiers: input, isARepeat: false, keyCode: 0))
    let binding = try #require(CommandShortcut(recording: event, scope: .menu, showsInMenu: true))
    #expect(ShortcutAssignment(binding).key == "a")
    #expect(binding.text == "⌃ A")
}

@Test @MainActor func folderShortcutFollowsTheFolderAcrossSections() throws {
    let suite = "FolderShortcutTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = ShortcutPreferences(defaults: defaults)
    let folder = URL(filePath: "/tmp/example", directoryHint: .isDirectory)
    let recent = CommandCatalog.folder(folder)
    let favorite = CommandCatalog.folder(folder, title: "Example project")
    let otherFolder = CommandCatalog.folder(URL(filePath: "/elsewhere/example", directoryHint: .isDirectory))
    let binding = ShortcutAssignment(CommandShortcut("1", .control))

    preferences.set([binding], for: recent)
    #expect(preferences.bindings(for: favorite).map(\.text) == ["⌃ 1"])
    #expect(preferences.bindings(for: otherFolder).isEmpty)
    #expect(preferences.conflict(for: binding, among: [favorite], excluding: otherFolder, replacing: nil)?.id == recent.id)
}

@Test @MainActor func savedSearchShortcutsFollowTheSearchAcrossRenames() throws {
    let suite = "SavedSearchShortcutsTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = ShortcutPreferences(defaults: defaults)
    var search = SavedSearch(name: "Pictures", groups: ["images"])
    let original = CommandCatalog.savedSearch(search)
    let sameName = CommandCatalog.savedSearch(SavedSearch(name: search.name, groups: ["images"]))
    preferences.set([ShortcutAssignment(CommandShortcut("1", .control))], for: original)

    search.name = "Recent Pictures"
    let renamed = CommandCatalog.savedSearch(search)
    #expect(renamed.id == original.id)
    #expect(renamed.title == "Recent Pictures")
    #expect(preferences.bindings(for: renamed).map(\.text) == ["⌃ 1"])
    #expect(preferences.bindings(for: sameName).isEmpty)
}

@Test @MainActor func copyToPaneUsesTheFocusedSourceAndTheMatchingDestination() async throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let left = root.appending(path: "left", directoryHint: .isDirectory)
    let right = root.appending(path: "right", directoryHint: .isDirectory)
    try fm.createDirectory(at: left, withIntermediateDirectories: false)
    try fm.createDirectory(at: right, withIntermediateDirectories: false)
    let paneFile = left.appending(path: "selected.txt")
    let stackFile = root.appending(path: "collected.txt")
    try Data([1]).write(to: paneFile)
    try Data([2]).write(to: stackFile)

    let app = AppModel()
    app.dual = true
    app.groups[0].current.navigate(to: left)
    app.groups[1].current.navigate(to: right)
    let selected = FileItem(reference: FileReference(paneFile), isDirectory: false)
    let paneContext = CommandContext(app: app, sourcePane: app.active, selection: [selected])
    let stackContext = CommandContext(app: app, dropStack: [stackFile])
    let command = CommandCatalog["copyToPane"]

    #expect(paneContext.transferDirectory == right)
    #expect(stackContext.transferDirectory == left)
    try #require(command.perform(in: paneContext))
    try #require(command.perform(in: stackContext))
    let jobs = app.transfers.jobs
    try #require(jobs.count == 2)
    let finished = try await waitForPane { jobs.allSatisfy(\.isFinished) }
    try #require(finished)
    #expect(try Data(contentsOf: right.appending(path: paneFile.lastPathComponent)) == Data([1]))
    #expect(try Data(contentsOf: left.appending(path: stackFile.lastPathComponent)) == Data([2]))
}
