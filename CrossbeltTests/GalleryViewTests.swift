import AppKit
import Foundation
import Testing
@testable import Crossbelt

@Test @MainActor func galleryCommandKeepsSelectionAndRemembersTheFolderMode() async throws {
    let suite = "CrossbeltTests.Gallery.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let first = root.appending(path: "First.txt")
    let second = root.appending(path: "Second.txt")
    try Data().write(to: first)
    try Data().write(to: second)

    let app = AppModel()
    let pane = PaneModel(url: root, sortDefaults: defaults)
    try #require(await waitForPane { pane.visibleFiles().count == 2 })
    let original = try #require(pane.visibleFiles().first { $0.name == "Second.txt" })
    pane.selection = [original.url]
    let context = CommandContext(app: app, sourcePane: pane)
    let command = CommandCatalog["asGallery"]

    try #require(command.perform(in: context))
    #expect(command.state?(context) == true)
    #expect(pane.viewMode == PaneModel.galleryViewMode)
    #expect(pane.selection == [original.url])
    #expect(PaneModel(url: root, sortDefaults: defaults).viewMode == PaneModel.galleryViewMode)
}

@Test(arguments: [0, 1]) @MainActor func galleryExpandsTheActivePaneAndRestoresTheSplit(_ index: Int) throws {
    let suite = "CrossbeltTests.GalleryLayout.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    let app = AppModel()
    app.dual = true
    let group = app.groups[index]
    let pane = PaneModel(url: root, sortDefaults: defaults)
    group.tabs.append(pane)
    group.selected = 1
    app.activate(pane)
    let tabsBeforeGallery = app.groups.map { $0.tabs.map(\.id) }
    let context = CommandContext(app: app)
    let gallery = CommandCatalog["asGallery"]
    let list = CommandCatalog["asList"]
    let toggleSplit = CommandCatalog["dual"]

    try #require(gallery.perform(in: context))
    #expect(app.visiblePaneIndices == index..<(index + 1))
    #expect(app.active === pane)

    try #require(list.perform(in: context))
    #expect(app.dual)
    #expect(app.active === pane)
    #expect(app.groups.map { $0.tabs.map(\.id) } == tabsBeforeGallery)

    try #require(gallery.perform(in: context))
    try #require(toggleSplit.perform(in: context))
    #expect(app.dual)
    #expect(app.active === pane)
    #expect(pane.viewMode == PaneModel.galleryViewMode)

    try #require(gallery.perform(in: context))
    #expect(app.dual)
    try #require(list.perform(in: context))
    #expect(app.dual)
}

@Test @MainActor func leavingGalleryKeepsAnInitiallySinglePaneWindowSingle() throws {
    let suite = "CrossbeltTests.SinglePaneGallery.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    let app = AppModel()
    app.dual = false
    app.activeGroup.tabs = [PaneModel(url: root, sortDefaults: defaults)]
    let context = CommandContext(app: app)

    try #require(CommandCatalog["asGallery"].perform(in: context))
    #expect(app.visiblePaneIndices == 0..<1)
    try #require(CommandCatalog["asList"].perform(in: context))
    #expect(app.visiblePaneIndices == 0..<1)
}

@Test @MainActor func galleryPreviewFollowsTheMovingEndOfTheThumbnailSelection() throws {
    let suite = "CrossbeltTests.GallerySelection.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let app = AppModel()
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let pane = PaneModel(url: root, sortDefaults: defaults)
    pane.viewMode = PaneModel.galleryViewMode
    let entries = ["first", "second", "third"].map {
        FileItem(reference: FileReference(root.appending(path: $0)), isDirectory: false)
    }
    let gallery = GalleryView(pane: pane, app: app, scale: 1, gridIconSize: 48, showExtensions: true, iconPreviews: true)
    pane.selectIcon(entries[0], modifiers: [], in: entries)

    func arrow(_ code: UInt16, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                     windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                     isARepeat: false, keyCode: code))
    }

    #expect(gallery.selectedItem(in: entries) == entries[0])
    #expect(try gallery.handleKey(arrow(124), entries: entries))
    #expect(pane.selection == [entries[1].url])
    #expect(gallery.selectedItem(in: entries) == entries[1])

    #expect(try gallery.handleKey(arrow(124, modifiers: .shift), entries: entries))
    #expect(pane.selection == [entries[1].url, entries[2].url])
    #expect(gallery.selectedItem(in: entries) == entries[2])

    gallery.setFileSelection([entries[0].url])
    #expect(gallery.selectedItem(in: entries) == entries[0])
}
