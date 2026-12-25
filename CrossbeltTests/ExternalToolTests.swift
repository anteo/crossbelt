import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Crossbelt

@Test func externalScriptKeepsFileArgumentsIntactAndRunsEachBatch() {
    let literal = "a file with spaces, an apostrophe ' and a variable $example"
    let script = ExternalScript(directory: FileManager.default.temporaryDirectory,
                                body: #"printf '%s\n' "$@"; [[ "$1" != "fail" ]]"#,
                                arguments: [[.value(literal), .value("another")], [.value("fail")], [.value("last")]])
    let output = script.run()
    #expect(output.failed)
    #expect(output.text.hasPrefix(literal + "\nanother\nfail\nlast\n"))
}

@Test func externalScriptDrainsAndLimitsBothOutputStreams() {
    let script = ExternalScript(directory: FileManager.default.temporaryDirectory, body: #"""
    print -r -- 'regular output'
    print -ru2 -- 'error output'
    printf '%*s' 131072 '' >&2
    printf '%*s' 131072 ''
    exit 7
    """#, arguments: [[]])
    let output = script.run()
    #expect(output.standardOutput.hasPrefix("regular output\n"))
    #expect(output.standardError.hasPrefix("error output\n"))
    #expect(!output.standardOutput.contains("error output"))
    #expect(output.standardOutput.hasSuffix(L10n.text("Output truncated.")))
    #expect(output.standardError.hasSuffix(L10n.text("Output truncated.")))
    #expect(output.failures == [L10n.format("Script exited with status %d.", 7)])
}

@Test func externalScriptPassesFileListsAsSingleArgumentsAndCleansUp() throws {
    let directory = FileManager.default.temporaryDirectory
    let source = [directory.appending(path: "a file with spaces"), directory.appending(path: "файл.txt")]
    let target = [directory.appending(path: "other pane's file")]
    let script = ExternalScript(directory: directory,
                                body: #"printf '%s\n' "$#" "$1" "$2"; cat "$1" "$2"; exit 7"#,
                                arguments: [[.fileList(source), .fileList(target)]])
    let output = script.run()
    let lines = output.text.components(separatedBy: "\n")
    try #require(lines.count >= 6)
    #expect(output.failed)
    #expect(lines[0] == "2")
    #expect(Array(lines[3..<6]) == (source + target).map(\.path))
    for path in lines[1...2] {
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}

@Test @MainActor func editUsesTheSavedToolForTheSelectedExtension() throws {
    let suite = "ExternalToolTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ExternalToolStore(defaults: defaults)
    let app = AppModel()
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "notes.MD")
    try Data().write(to: file)
    let application = URL(fileURLWithPath: "/Applications/Zed.app")
    let fallback = ExternalTool(name: "General editor", application: application, useForEdit: true)
    let markdown = ExternalTool(name: "Markdown editor", application: application, extensions: ".md, txt", useForEdit: true)
    store.save(fallback)
    store.save(markdown)

    let context = CommandContext(app: app, selection: [FileItem(url: file)])
    #expect(ExternalToolStore(defaults: defaults).editor(in: context)?.id == markdown.id)
}

@Test @MainActor func mimeFiltersMatchEitherFieldAndTakePriorityOverFallback() throws {
    let suite = "ExternalToolTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ExternalToolStore(defaults: defaults)
    let app = AppModel()
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    func context(_ names: String...) throws -> CommandContext {
        let items = try names.map { name in
            let file = root.appending(path: name)
            try Data().write(to: file)
            return FileItem(url: file)
        }
        return CommandContext(app: app, selection: items)
    }

    let application = URL(fileURLWithPath: "/System/Applications/Preview.app")
    let fallback = ExternalTool(name: "General editor", application: application, useForEdit: true)
    let images = ExternalTool(name: "Image editor", application: application, mimeTypes: "image/*", useForEdit: true)
    let specific = ExternalTool(name: "PNG and text editor", application: application, extensions: "txt", mimeTypes: "IMAGE/PNG")
    store.save(fallback)
    store.save(images)

    let imageSelection = try context("first.jpg", "second.PNG")
    let mixedSelection = try context("second.PNG", "notes.txt")
    let jpegSelection = try context("first.jpg")
    #expect(images.canRun(in: imageSelection))
    #expect(!images.canRun(in: mixedSelection))
    #expect(specific.canRun(in: mixedSelection))
    #expect(!specific.canRun(in: jpegSelection))
    #expect(ExternalToolStore(defaults: defaults).editor(in: imageSelection)?.id == images.id)
}

@Test @MainActor func explicitApplicationShortcutOpensFilesOutsideItsFilters() throws {
    let suite = "ExternalToolTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ExternalToolStore(defaults: defaults)
    let app = AppModel()
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let urls = ["syntax.cases", "Makefile", "notes.md"].map { root.appending(path: $0) }
    for url in urls { try Data().write(to: url) }
    let zed = ExternalTool(name: "Edit with Zed", application: URL(fileURLWithPath: "/Applications/Zed.app"),
                           extensions: "md", mimeTypes: "image/png", useForEdit: true)
    let fallback = ExternalTool(name: "Hex editor", application: URL(fileURLWithPath: "/Applications/Hex Fiend.app"),
                                useForEdit: true)
    let script = ExternalTool(name: "Convert markdown", kind: .script, script: "true", extensions: "md")
    for tool in [fallback, zed, script] { store.save(tool) }

    var command = CommandCatalog.externalTool(zed, store: store)
    command.shortcuts = [.init("z"), .init("z", [.command, .shift], scope: .window)]
    #expect(command.menuShortcut == nil)
    #expect(command.extraWindowShortcuts.count == 2)

    for url in urls.prefix(2) {
        let context = CommandContext(app: app, selection: [FileItem(url: url)])
        let explicit = command.shortcutContext(context)
        #expect(!command.canRun(in: context))
        #expect(command.canRun(in: explicit))
        #expect(!script.canRun(in: explicit))
        #expect(store.editor(in: context)?.id == fallback.id)
        let editShortcut = CommandCatalog["editWithTool"].shortcutContext(context)
        #expect(!editShortcut.opensInChosenApplication)
        #expect(store.editor(in: editShortcut)?.id == fallback.id)
    }

    let markdown = CommandContext(app: app, selection: [FileItem(url: urls[2])])
    #expect(command.canRun(in: markdown))
    #expect(store.editor(in: markdown)?.id == zed.id)
    let empty = CommandContext(app: app, selection: [])
    #expect(!command.canRun(in: command.shortcutContext(empty)))
}

@Test @MainActor func fileContextOpenWithUsesExternalApplicationsOnlyWhenTheSystemListIsEmpty() throws {
    let suite = "ExternalToolTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ExternalToolStore(defaults: defaults)
    let app = AppModel()
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "syntax.cases")
    try Data().write(to: file)
    let context = CommandContext(app: app, selection: [FileItem(url: file)])

    let zed = ExternalTool(name: "Edit with Zed", application: URL(fileURLWithPath: "/Applications/Zed.app"),
                           extensions: "md", mimeTypes: "image/png")
    store.save(ExternalTool(name: "Script", kind: .script, script: "true"))
    #expect(FileContextMenu.openWith(in: context, systemApplications: [], toolStore: store) == nil)
    store.save(zed)
    store.save(ExternalTool(name: "Open in Zed", application: zed.application))
    let fallback = FileContextMenu.openWith(in: context, systemApplications: [], toolStore: store)
    #expect(fallback?.submenu?.items.map(\.title) == ["Zed"])
    #expect(fallback?.submenu?.items.first?.action != nil)

    let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
    let standard = FileContextMenu.openWith(in: context, systemApplications: [textEdit], toolStore: store)
    let textEditName = FileManager.default.displayName(atPath: textEdit.path)
    #expect(standard?.submenu?.items.map(\.title) == [(textEditName as NSString).deletingPathExtension])

    for application in store.items where application.kind == .application {
        var tool = application
        tool.showsInContextMenu = false
        store.save(tool)
    }
    #expect(FileContextMenu.openWith(in: context, systemApplications: [], toolStore: store) == nil)
}

@Test @MainActor func fileContextVisibilityKeepsCommandsAvailableElsewhere() throws {
    let suite = "ExternalToolTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "notes.txt")
    try Data().write(to: file)
    let app = AppModel()
    let store = ExternalToolStore(defaults: defaults)
    let enabled = ExternalTool(name: "Shown tool", kind: .script, script: "true")
    var hidden = ExternalTool(name: "Hidden tool", kind: .script, script: "true")
    hidden.showsInContextMenu = false
    store.save(enabled)
    store.save(hidden)
    let savedTools = ExternalToolStore(defaults: defaults)
    let pane = PaneModel(url: root, fileSystems: app.fileSystems, externalTools: savedTools, sortDefaults: defaults)
    let items = [FileItem(url: file)]
    let context = CommandContext(app: app, sourcePane: pane, selection: items)
    let getInfo = CommandCatalog["getInfo"]
    let open = CommandCatalog["open"]
    defaults.set("getInfo,open", forKey: FileContextMenu.hiddenCommandsKey)

    let menu = FileContextMenu.make(app: app, pane: pane, items: items, defaults: defaults)
    let titles = menu.items.map(\.title)
    #expect(titles.contains(open.title(in: context)))
    #expect(!titles.contains(getInfo.title(in: context)))
    #expect(titles.contains(enabled.name))
    #expect(!titles.contains(hidden.name))
    #expect(getInfo.canRun(in: context))
    #expect(CommandCatalog.externalTool(hidden, store: savedTools).canRun(in: context))
}

@Test(arguments: [false, true])
@MainActor func externalFolderTransferUsesTheRegularTransferAndUndo(move: Bool) async throws {
    let suite = "ExternalToolTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ExternalToolStore(defaults: defaults)
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appending(path: "source.txt")
    let destination = root.appending(path: "Archive", directoryHint: .isDirectory)
    let output = destination.appending(path: source.lastPathComponent)
    let data = Data("Fixture".utf8)
    try data.write(to: source)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
    let app = AppModel()
    let tool = ExternalTool(name: "To Archive", kind: move ? .moveToFolder : .copyToFolder, destinationFolder: destination)
    store.save(tool)
    let savedTools = ExternalToolStore(defaults: defaults)
    let command = CommandCatalog.externalTool(tool, store: savedTools)
    let context = CommandContext(app: app, selection: [FileItem(url: source)])
    let selfTransfer = CommandContext(app: app, selection: [FileItem(url: destination)])
    #expect(!command.canRun(in: selfTransfer))
    try #require(command.perform(in: context))
    try #require(await waitForPane { app.undoTitle != nil })
    #expect(try Data(contentsOf: output) == data)
    #expect(FileManager.default.fileExists(atPath: source.path) == !move)

    app.performHistoryStep(undoing: true)
    try #require(await waitForPane { app.redoTitle != nil })
    #expect(!FileManager.default.fileExists(atPath: output.path))
    #expect(try Data(contentsOf: source) == data)
}

@Test @MainActor func conversionPresetsAreSeededOnceAndKeepExistingFiles() throws {
    let suite = "ExternalToolTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ExternalToolStore(defaults: defaults)
    store.preparePresets(ExternalToolPreset.bundled)

    let saved = ExternalToolStore(defaults: defaults)
    saved.preparePresets(ExternalToolPreset.bundled)
    #expect(saved.items == store.items)
    let formats: [(name: String, suffix: String, type: UTType)] = [
        ("PNG", "png", .png), ("JPEG", "jpg", .jpeg), ("HEIC", "heic", .heic), ("TIFF", "tiff", .tiff),
    ]
    #expect(saved.items.count == ExternalToolPreset.bundled.count)

    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let image = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAF0lEQVR4nGP4z8BAEiJN9aiGUQ1DSgMAkPn/Afnh+ngAAAAASUVORK5CYII="))
    let baseName = "photo with an apostrophe '"
    let input = directory.appending(path: "\(baseName).png")
    try image.write(to: input)

    for (name, suffix, type) in formats {
        let preset = try #require(saved.items.first { $0.name == L10n.format("Convert to %@", name) })
        #expect(preset.allowedMIMETypes == ["image/*"])
        #expect(preset.runPerFile)
        let occupied = directory.appending(path: "\(baseName).\(suffix)")
        if occupied != input { try image.write(to: occupied) }

        let result = ExternalScript(directory: directory, body: preset.script,
                                    arguments: [[.value(input.path)]], helpers: saved.scriptHelpers).run()
        #expect(!result.failed, "\(result.text)")
        let converted = directory.appending(path: "\(baseName) 2.\(suffix)")
        let convertedImage = try #require(CGImageSourceCreateWithURL(converted as CFURL, nil))
        #expect((CGImageSourceGetType(convertedImage) as String?) == type.identifier)
        #expect(try Data(contentsOf: occupied) == image)
    }
}

@Test @MainActor func savedScriptHelpersKeepArgumentsAndCleanUpTemporaryFilesOnFailure() throws {
    let suite = "ExternalToolTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ExternalToolStore(defaults: defaults)
    store.scriptHelpers += "\n" + #"show_argument() { print -r -- "$1"; }"# + "\n"

    let restored = ExternalToolStore(defaults: defaults)
    let script = ExternalScript(directory: FileManager.default.temporaryDirectory, body: #"""
    temp_file=$(crossbelt_temp_path txt) || exit 1
    show_argument "$1"
    print -r -- "$temp_file"
    print -r -- "$1" > "$temp_file"
    exit 7
    """#, arguments: [[.value("a path with spaces")]], helpers: restored.scriptHelpers)
    let output = script.run()
    let lines = output.text.components(separatedBy: "\n")
    try #require(lines.count >= 3)
    #expect(output.failed)
    #expect(lines[0] == "a path with spaces")
    let tempFile = URL(fileURLWithPath: lines[1])
    #expect(tempFile.pathExtension == "txt")
    let scriptFolder = tempFile.deletingLastPathComponent().deletingLastPathComponent()
    #expect(!FileManager.default.fileExists(atPath: scriptFolder.path))
}

@Test @MainActor func presetUpdatesPreserveEditsAndInstallNewToolsOnce() throws {
    let suite = "ExternalToolTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let original = ExternalTool(name: "Original", kind: .script, script: "print v1")
    let custom = ExternalTool(name: "Custom", kind: .script, script: "print v1")
    let removed = ExternalTool(name: "Removed", kind: .script, script: "print v1")
    let added = ExternalTool(name: "Added later", kind: .script, script: "print new")
    let store = ExternalToolStore(defaults: defaults)
    store.preparePresets([original, custom, removed].map { ExternalToolPreset(tool: $0, revision: 1) })

    var renamed = original
    renamed.name = "My name"
    renamed.arguments = [.init(text: "literal")]
    renamed.showOutput = true
    store.save(renamed)
    var edited = custom
    edited.script = "print edited"
    store.save(edited)
    store.remove(removed)

    var versionTwo = original
    versionTwo.script = "print v2"
    var updatedCustom = custom
    updatedCustom.script = "print changed default"
    let catalog = [
        ExternalToolPreset(tool: versionTwo, revision: 2),
        ExternalToolPreset(tool: updatedCustom, revision: 2),
        ExternalToolPreset(tool: removed, revision: 2),
        ExternalToolPreset(tool: added, revision: 1),
    ]
    let restored = ExternalToolStore(defaults: defaults)
    restored.preparePresets(catalog)
    renamed.script = versionTwo.script
    #expect(restored.items == [renamed, edited, added])

    let nextLaunch = ExternalToolStore(defaults: defaults)
    nextLaunch.preparePresets(catalog)
    #expect(nextLaunch.items == restored.items)

    var versionThree = original
    versionThree.script = "print v3"
    nextLaunch.preparePresets([ExternalToolPreset(tool: versionThree, revision: 3)])
    renamed.script = versionThree.script
    #expect(nextLaunch.items == [renamed, edited, added])
}

@Test @MainActor func legacyPresetsKeepDeletedToolsAndRecognizeUneditedScripts() throws {
    let suite = "ExternalToolTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    var untouched = ExternalFileToolPreset.rotateLeft.preset.tool
    untouched.script = #"/usr/bin/sips -r 270 "$1" >/dev/null"#
    untouched.name = "My rotation"
    var edited = ExternalFileToolPreset.rotateRight.preset.tool
    edited.script = "print my-rotation"
    try defaults.set(JSONEncoder().encode([edited, untouched]), forKey: "externalTools.v1")
    defaults.set(true, forKey: "externalTools.fileToolPresetsAdded")

    var revised = ExternalFileToolPreset.rotateLeft.preset.tool
    revised.script = "print revised"
    let store = ExternalToolStore(defaults: defaults)
    store.preparePresets([
        ExternalToolPreset(tool: revised, revision: 2),
        ExternalToolPreset(tool: ExternalFileToolPreset.rotateRight.preset.tool, revision: 2),
        ExternalFileToolPreset.decompress.preset,
    ])
    untouched.script = revised.script
    #expect(store.items == [edited, untouched])
    #expect(ExternalToolStore(defaults: defaults).items == [edited, untouched])
}

@Test @MainActor func archivePresetsHandleBatchNamesAndExistingFolders() throws {
    let directory = try temporaryDirectory()
    let files = FileManager.default
    defer { try? files.removeItem(at: directory) }
    let names = ["- leading dash.txt", "two words.txt"]
    let contents = Data("original".utf8)
    let inputs = try names.map { name in
        let url = directory.appending(path: name)
        try contents.write(to: url)
        return ExternalScript.Argument.value(url.path)
    }
    let existingArchive = directory.appending(path: "Archive.zip")
    try contents.write(to: existingArchive)
    let compressed = ExternalScript(directory: directory, body: ExternalFileToolPreset.compress.preset.script.text,
                                    arguments: [inputs], helpers: ExternalToolStore.defaultScriptHelpers).run()
    try #require(!compressed.failed, "\(compressed.text)")
    #expect(try Data(contentsOf: existingArchive) == contents)

    let archive = directory.appending(path: "Archive 2.zip")
    let existingFolder = directory.appending(path: "Archive 2", directoryHint: .isDirectory)
    try files.createDirectory(at: existingFolder, withIntermediateDirectories: false)
    let decompressed = ExternalScript(directory: directory, body: ExternalFileToolPreset.decompress.preset.script.text,
                                      arguments: [[.value(archive.path)]]).run()
    try #require(!decompressed.failed, "\(decompressed.text)")
    #expect(try files.contentsOfDirectory(atPath: existingFolder.path).isEmpty)
    let extracted = directory.appending(path: "Archive 2 2", directoryHint: .isDirectory)
    for name in names {
        #expect(try Data(contentsOf: extracted.appending(path: name)) == contents)
    }
}

@Test @MainActor func decompressUnwrapsMatchingRootFolder() throws {
    let directory = try temporaryDirectory()
    let files = FileManager.default
    defer { try? files.removeItem(at: directory) }
    let source = directory.appending(path: "source/refs", directoryHint: .isDirectory)
    try files.createDirectory(at: source, withIntermediateDirectories: true)
    let contents = Data("original".utf8)
    try contents.write(to: source.appending(path: ".hidden"))
    let compressed = ExternalScript(directory: directory, body: ExternalFileToolPreset.compress.preset.script.text,
                                    arguments: [[.value(source.path)]], helpers: ExternalToolStore.defaultScriptHelpers).run()
    try #require(!compressed.failed, "\(compressed.text)")

    let archive = directory.appending(path: "refs.zip")
    for folderName in ["refs", "refs 2"] {
        let decompressed = ExternalScript(directory: directory, body: ExternalFileToolPreset.decompress.preset.script.text,
                                          arguments: [[.value(archive.path)]]).run()
        try #require(!decompressed.failed, "\(decompressed.text)")
        let folder = directory.appending(path: folderName, directoryHint: .isDirectory)
        #expect(try files.contentsOfDirectory(atPath: folder.path) == [".hidden"])
        #expect(try Data(contentsOf: folder.appending(path: ".hidden")) == contents)
    }
}
