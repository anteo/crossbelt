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
