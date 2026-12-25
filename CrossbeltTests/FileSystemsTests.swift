import Foundation
import Testing
@testable import Crossbelt

@Test func providersWithoutMediaMetadataDoNotExportFiles() async throws {
    let sftp: any FileSystemProvider.Type = SFTPFileSystem.self
    #expect(!(sftp is any FileMetadataProvider.Type))

    let provider = MemoryProvider("no-media-metadata")
    let systems = FileSystems(additional: [provider])
    let url = await provider.seed("photo.jpg", data: Data([0]))
    let item = try await systems.item(at: url)
    #expect(await systems.fileMetadata(for: item, requiring: [.captureDate, .dimensions]).isEmpty)
    #expect(await provider.exportCount == 0)
}

/// URL hosts distinguish independent providers even when their paths coincide.
actor MemoryProvider: FileSystemProvider {
    nonisolated let root: URL
    nonisolated let searchFeatures: FileSearchFeatures = .listing
    nonisolated let permissions: Set<FileOperation>
    nonisolated let blocked: Set<String>
    let unreadable: Set<String>
    let failWrites: Bool
    let failDeletes: Bool
    let writtenModificationDate: Date?
    private var files: [URL: Data] = [:]
    private var directories: Set<URL> = []
    private var links: Set<URL> = []
    private var packages: Set<URL> = []
    private var modifiedDates: [URL: Date] = [:]
    private var revision = 0
    private(set) var exportCount = 0

    init(_ host: String, permissions: Set<FileOperation> = Set(FileOperation.allCases).subtracting([.createLink, .renameBatch]),
         blocked: Set<String> = [], unreadable: Set<String> = [], failWrites: Bool = false, failDeletes: Bool = false,
         writtenModificationDate: Date? = nil) {
        root = URL(string: "memory://\(host)/")!
        self.permissions = permissions
        self.blocked = blocked
        self.unreadable = unreadable
        self.failWrites = failWrites
        self.failDeletes = failDeletes
        self.writtenModificationDate = writtenModificationDate
        directories.insert(root)
    }

    nonisolated func capabilities(at reference: FileReference) -> Set<FileOperation> {
        blocked.contains(reference.url.lastPathComponent) ? [] : permissions
    }

    @discardableResult
    func seed(_ path: String, data: Data? = nil, isLink: Bool = false, isPackage: Bool = false,
              modified: Date = .distantPast) -> URL {
        let url = root.appending(path: path, directoryHint: data == nil ? .isDirectory : .notDirectory)
        if let data { files[url] = data }
        else { directories.insert(url) }
        if isLink { links.insert(url) }
        if isPackage { packages.insert(url) }
        modifiedDates[url] = modified
        revision += 1
        return url
    }

    func contents(_ url: URL) -> Data? { files[url] }

    func item(_ reference: FileReference) throws -> FileItem {
        let url = reference.url
        guard directories.contains(url) || files[url] != nil else { throw CocoaError(.fileReadNoSuchFile) }
        return FileItem(reference: reference, isDirectory: directories.contains(url), isPackage: packages.contains(url),
                        isLink: links.contains(url), size: Int64(files[url]?.count ?? 0),
                        modified: modifiedDates[url] ?? .distantPast)
    }

    func list(_ directory: FileReference, hidden: Bool, unlessUnchanged: Int?) throws -> FolderListing? {
        if unreadable.contains(directory.path) { throw CocoaError(.fileReadNoPermission) }
        guard directories.contains(directory.url) else { throw CocoaError(.fileReadNoSuchFile) }
        if revision == unlessUnchanged { return nil }
        let children = directories.union(files.keys).filter {
            $0 != root && FileReference($0.deletingLastPathComponent()).sameLocation(as: directory.url) &&
                (hidden || !$0.lastPathComponent.hasPrefix("."))
        }
        let rows = try children.map { try item(FileReference($0)) }
        return FolderListing(items: rows, signature: revision)
    }

    func snapshot(_ reference: FileReference) async throws -> FileMutationItem {
        _ = try item(reference)
        return FileMutationItem(url: reference.url, version: String(revision))
    }

    func export(_ reference: FileReference, to staged: URL, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        guard let data = files[reference.url] else { throw CocoaError(.fileReadNoSuchFile) }
        exportCount += 1
        try data.write(to: staged, options: .withoutOverwriting)
        reportBytes?(Int64(data.count))
        return try await snapshot(reference)
    }

    func replacementSnapshot(_ target: FileReference) async throws -> FileMutationItem? {
        guard files[target.url] != nil else { return nil }
        return FileMutationItem(url: target.url, version: String(revision))
    }

    func replace(_ target: FileMutationItem, contentsOf staged: URL, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        guard files[target.url] != nil, target.version == String(revision) else { throw CocoaError(.fileWriteUnknown) }
        let data = try Data(contentsOf: staged)
        files[target.url] = data
        if let writtenModificationDate { modifiedDates[target.url] = writtenModificationDate }
        revision += 1
        reportBytes?(Int64(data.count))
        return FileMutationItem(url: target.url, version: String(revision))
    }

    func create(_ target: FileReference, directory: Bool, contentsOf staged: URL?, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        if failWrites { throw CocoaError(.fileWriteOutOfSpace) }
        let url = target.url
        guard files[url] == nil, !directories.contains(url) else { throw CocoaError(.fileWriteFileExists) }
        if directory { directories.insert(url) }
        else {
            let data = try staged.map { try Data(contentsOf: $0) } ?? Data()
            files[url] = data
            if let writtenModificationDate { modifiedDates[url] = writtenModificationDate }
            reportBytes?(Int64(data.count))
        }
        revision += 1
        return try await snapshot(target)
    }

    func delete(_ item: FileMutationItem) async throws {
        if failDeletes { throw CocoaError(.fileWriteNoPermission) }
        guard item.version == String(revision) else { throw CocoaError(.fileWriteUnknown) }
        files[item.url] = nil
        revision += 1
    }
}

func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
}

@Test func concurrentReadsWithSamePathStayInTheirProvider() async throws {
    let left = MemoryProvider("left")
    let right = MemoryProvider("right")
    let file = await left.seed("same", data: Data([1]))
    let folder = await right.seed("same")
    await right.seed(".hidden", data: Data())
    let systems = FileSystems(additional: [left, right])
    async let a = systems.reads.read(left.root, using: systems, hidden: false, priority: .utility)
    async let b = systems.reads.read(right.root, using: systems, hidden: false, priority: .utility)
    let (first, second) = await (a, b)
    #expect(first?.items.map(\.url) == [file])
    #expect(second?.items.map(\.url) == [folder])
    #expect(!FileReference(file).sameLocation(as: folder))
    let entry = try #require(second?.items.first)
    #expect(systems.canOpen(entry))
    let unchanged = try await systems.list(right.root, hidden: false, unlessUnchanged: second?.signature)
    #expect(unchanged == nil)
    let all = try await systems.list(right.root, hidden: true)
    #expect(all?.items.count == 2)
}

@Test func readOnlySourceAndDestinationAndMixedSelection() async throws {
    let source = MemoryProvider("readonly", permissions: [.list, .read, .copy], blocked: ["denied"])
    let destination = MemoryProvider("destination")
    let file = await source.seed("document", data: Data([42]))
    let denied = await source.seed("denied", data: Data())
    let systems = FileSystems(additional: [source, destination])
    #expect(systems.allowsTransfer([file], to: destination.root, move: false))
    #expect(!systems.allowsTransfer([file, denied], to: destination.root, move: false))
    #expect(!systems.allowsTransfer([file], to: source.root, move: false))
    #expect(!systems.allowsTransfer([file], to: destination.root, move: true))
    #expect(!systems.allows(.trash, at: file))
    #expect(!systems.allows(.rename, at: file))
    await #expect(throws: CocoaError.self) { try await systems.create(in: source.root, folder: true) }
    await #expect(throws: CocoaError.self) { try await systems.rename([(file, "other")]) }
    await #expect(throws: CocoaError.self) { try await systems.transfer(file, into: destination.root, move: true) }
    let missing = await destination.contents(destination.root.appending(path: "document"))
    #expect(missing == nil)
    try await systems.transfer(file, into: destination.root, move: false)
    let copy = await destination.contents(destination.root.appending(path: "document"))
    let original = await source.contents(file)
    #expect(copy == Data([42]))
    #expect(original == copy)
}

@Test func operationRightsAreIndependent() async throws {
    let source = MemoryProvider("source", permissions: [.read, .move, .copy, .trash])
    let destination = MemoryProvider("target", permissions: [.write, .createDirectory])
    let systems = FileSystems(additional: [source, destination])
    let file = await source.seed("file", data: Data())
    #expect(systems.allows(.trash, at: file))
    #expect(!systems.allows(.delete, at: file))
    #expect(!systems.allowsTransfer([file], to: nil, move: true))
    #expect(!systems.allowsTransfer([file], to: destination.root, move: false))
    #expect(!systems.allows(.list, at: source.root))
    await #expect(throws: CocoaError.self) { try await systems.list(source.root, hidden: true) }
    let unknown = URL(string: "memory://unknown/file")!
    #expect(!systems.allows(.read, at: unknown))
    await #expect(throws: CocoaError.self) { try await systems.snapshot(unknown, for: .delete) }
}

@Test func moveCommitsBeforeDeletingAndPreservesSourceOnFailure() async throws {
    let source = MemoryProvider("source")
    let failed = MemoryProvider("failed", failWrites: true)
    let destination = MemoryProvider("destination")
    let systems = FileSystems(additional: [source, failed, destination])
    let file = await source.seed("file", data: Data([3]))
    await #expect(throws: CocoaError.self) { try await systems.transfer(file, into: failed.root, move: true) }
    let preserved = await source.contents(file)
    #expect(preserved == Data([3]))
    try await systems.transfer(file, into: destination.root, move: true)
    let removed = await source.contents(file)
    let written = await destination.contents(destination.root.appending(path: "file"))
    #expect(removed == nil)
    #expect(written == Data([3]))
}

@Test func deletingAfterConfirmationRequiresUnchangedSource() async throws {
    let provider = MemoryProvider("provider")
    let systems = FileSystems(additional: [provider])
    let file = await provider.seed("file", data: Data())
    let snapshot = try await systems.snapshot(file, for: .delete)
    await provider.seed("file", data: Data([2]))
    await #expect(throws: CocoaError.self) { try await systems.delete(snapshot) }
    let retained = await provider.contents(file)
    #expect(retained == Data([2]))
}

@Test func copyingTreeToLocalIncludesHiddenChildrenAndRejectsDirectoryMoves() async throws {
    let source = MemoryProvider("source")
    let directory = await source.seed("folder")
    await source.seed("folder/nested")
    await source.seed("folder/nested/.hidden", data: Data([1, 2]))
    let systems = FileSystems(additional: [source])
    let local = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: local) }
    #expect(!systems.allowsTransfer([directory], to: local, move: true))
    try await systems.transfer(directory, into: local, move: false)
    let hidden = local.appending(path: "folder/nested/.hidden")
    #expect(try Data(contentsOf: hidden) == Data([1, 2]))
    await #expect(throws: (any Error).self) { try await systems.transfer(directory, into: local, move: false) }
    #expect(try Data(contentsOf: hidden) == Data([1, 2]))
}

@Test func duplicatingInAProviderKeepsExistingFilesAndCopiesFolderContents() async throws {
    let provider = MemoryProvider("duplicates")
    let systems = FileSystems(additional: [provider])
    let original = await provider.seed("note.txt", data: Data([1]))
    let occupied = await provider.seed("note 2.txt", data: Data([2]))
    let folder = await provider.seed("folder")
    await provider.seed("folder/contents", data: Data([3]))

    let copiedFile = try await systems.transfer(original, into: provider.root, move: false)
    let copiedFolder = try await systems.transfer(folder, into: provider.root, move: false)
    #expect(copiedFile?.lastPathComponent == "note 3.txt")
    #expect(copiedFolder?.lastPathComponent == "folder 2")

    let originalData = await provider.contents(original)
    let occupiedData = await provider.contents(occupied)
    let copy = await provider.contents(provider.root.appending(path: "note 3.txt"))
    let folderCopy = await provider.contents(provider.root.appending(path: "folder 2/contents"))
    #expect(originalData == Data([1]))
    #expect(occupiedData == Data([2]))
    #expect(copy == originalData)
    #expect(folderCopy == Data([3]))
}

@Test func localCreateRenameUndoDeleteAndList() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let systems = FileSystems.shared
    let folder = try await systems.create(in: directory, folder: true)
    let file = try await systems.create(in: directory, folder: false)
    let second = try await systems.create(in: directory, folder: false)
    #expect(folder.url.hasDirectoryPath)
    #expect(file.url != second.url)
    let undo = try await systems.rename([(file.url, "renamed")])
    let listing = try await systems.list(directory, hidden: true)
    #expect(listing?.items.contains(where: { $0.name == "renamed" }) == true)
    #expect(undo?.perform(undoing: true) == nil)
    try await systems.delete(file)
    let remaining = try await systems.list(directory, hidden: false)
    #expect(remaining?.items.count == 2)
}

@Test func localExportCannotDeleteAnEditedFile() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "source")
    let staged = directory.appending(path: "staged")
    try Data([1]).write(to: file)
    let snapshot = try await LocalFileSystem().export(FileReference(file), to: staged)
    try Data([2, 3]).write(to: file)
    await #expect(throws: (any Error).self) { try await FileSystems.shared.delete(snapshot) }
    #expect(try Data(contentsOf: file) == Data([2, 3]))
}

@Test @MainActor func reloadKeepsSelectedItemsThatStillExist() async throws {
    let provider = MemoryProvider("reload")
    let retained = await provider.seed("retained", data: Data([1]))
    let removed = await provider.seed("removed", data: Data([2]))
    let systems = FileSystems(additional: [provider])
    let pane = PaneModel(url: provider.root, fileSystems: systems)
    let loaded = try await waitForPane { pane.items.count == 2 }
    try #require(loaded)
    pane.selection = [retained, removed]

    let deletion = try await systems.snapshot(removed, for: .delete)
    try await systems.delete(deletion)
    pane.reloadCurrentLocation()
    let reloaded = try #require(pane.directoryWatches.first)
    #expect(pane.pendingDirectoryRefreshTime(for: reloaded) != nil)
    let watcher = Task { await pane.watchDirectory(reloaded) }
    defer { watcher.cancel() }

    let updated = try await waitForPane { pane.items.map(\.url) == [retained] }
    try #require(updated)
    #expect(pane.selection == [retained])
    #expect(pane.selectedFiles().map(\.url) == [retained])

    pane.selection = []
    let reattached = try #require(pane.directoryWatches.first)
    #expect(reattached == reloaded)
    #expect(pane.pendingDirectoryRefreshTime(for: reattached) == nil)

    pane.reloadCurrentLocation()
    let nextReload = try #require(pane.directoryWatches.first)
    #expect(pane.pendingDirectoryRefreshTime(for: reloaded) == nil)
    #expect(pane.pendingDirectoryRefreshTime(for: nextReload) != nil)
}
