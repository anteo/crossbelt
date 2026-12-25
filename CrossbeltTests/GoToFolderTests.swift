import Foundation
import Testing
@testable import Crossbelt

@Test func typedPathsStayOnTheCurrentProviderUnlessAnAddressNamesAnotherOne() async throws {
    let remote = MemoryProvider("go-to-folder")
    let other = MemoryProvider("another-folder")
    let nested = await remote.seed("folder/nested")
    let expected = await remote.seed("folder/with space")
    let systems = FileSystems(additional: [remote, other])

    let relative = try #require(GoToInput("../with space", from: nested, using: systems).location)
    let result = await GoToInput.entry(at: relative, using: systems)
    #expect(result?.url == expected)
    #expect(GoToInput("/folder/with space/", from: nested, using: systems).location == expected)
    #expect(GoToInput("../../../", from: nested, using: systems).location == remote.root)
    #expect(GoToInput("memory://go-to-folder", from: nested, using: systems).location == remote.root)
    #expect(GoToInput(other.root.absoluteString, from: nested, using: systems).location == other.root)
    #expect(GoToInput("file:///tmp/", from: nested, using: systems).location?.isFileURL == true)
    if case .server(let address) = GoToInput("smb://nas/share", from: nested, using: systems) {
        #expect(address?.host == "nas")
    } else {
        Issue.record("An unregistered server address must go through connection routing.")
    }
}

@Test func typedLocalPathsAreRelativeToThePane() throws {
    let folder = URL(filePath: "/tmp/Фото", directoryHint: .isDirectory)
    let file = try #require(GoToInput("image.jpeg", from: folder, using: .shared).location)
    #expect(file == folder.appending(path: "image.jpeg").standardizedFileURL)
    let child = try #require(GoToInput("Untitled Folder/", from: folder, using: .shared).location)
    #expect(child.hasDirectoryPath)
    #expect(FileReference(child).sameLocation(as: folder.appending(path: "Untitled Folder")))
}

@Test(arguments: [0, 1, 2])
@MainActor func goingToAFileRevealsItInThePane(mode: Int) async throws {
    let folder = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: folder) }
    let nested = folder.appending(path: "Untitled Folder", directoryHint: .isDirectory)
    let rootFile = folder.appending(path: "photo.jpeg")
    let nestedFile = nested.appending(path: "other.jpeg")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
    try Data([1]).write(to: rootFile)
    try Data([2]).write(to: nestedFile)

    let pane = PaneModel(url: folder)
    pane.viewMode = mode
    let loaded = try await waitForPane { pane.items.count == 2 }
    try #require(loaded)
    if mode == 2 {
        pane.columns.chain = [nested]
        pane.columns.activeColumn = 1
    }
    pane.filter = "another file"
    pane.navigate(to: folder, selecting: rootFile)

    let revealed = try #require(pane.folderToReveal)
    #expect(FileReference(revealed).sameLocation(as: rootFile))
    #expect(pane.selectedFiles().map(\.url) == [revealed])

    pane.navigate(to: nested, selecting: nestedFile)
    let navigated = try await waitForPane { pane.folderToReveal != nil }
    try #require(navigated)
    let nestedResult = try #require(pane.folderToReveal)
    #expect(FileReference(nestedResult).sameLocation(as: nestedFile))
    #expect(pane.selectedFiles().map(\.url) == [nestedResult])
}
