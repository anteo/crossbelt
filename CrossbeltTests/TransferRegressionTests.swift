import Foundation
import Testing
@testable import Crossbelt

private actor MergeAnswers {
    private(set) var prompts: [String] = []

    func answer(_ conflict: ConflictInfo) -> ConflictAnswer {
        prompts.append(conflict.name)
        if conflict.srcIsDir && conflict.dstIsDir {
            return ConflictAnswer(choice: .merge, applyToAll: true)
        }
        return ConflictAnswer(choice: .skip, applyToAll: false)
    }
}

private actor GatedExportProvider: FileSystemProvider {
    nonisolated let root = URL(string: "memory://gated-export/")!
    private let started: AsyncStream<Void>.Continuation
    private let release: AsyncStream<Void>
    private let hasTree: Bool
    private(set) var listedFolders: [URL] = []

    init(started: AsyncStream<Void>.Continuation, release: AsyncStream<Void>, hasTree: Bool = false) {
        self.started = started
        self.release = release
        self.hasTree = hasTree
    }

    nonisolated func capabilities(at reference: FileReference) -> Set<FileOperation> { [.list, .read, .copy] }

    func item(_ reference: FileReference) throws -> FileItem {
        let isDirectory = hasTree && reference.url.hasDirectoryPath
        return FileItem(reference: reference, isDirectory: isDirectory, size: isDirectory ? 0 : 8)
    }

    func list(_ directory: FileReference, hidden: Bool, unlessUnchanged: Int?) throws -> FolderListing? {
        guard hasTree else { return nil }
        listedFolders.append(directory.url)
        if directory.url.lastPathComponent == "nested" {
            let file = directory.url.appending(path: ".hidden", directoryHint: .notDirectory)
            return FolderListing(items: hidden ? [try item(FileReference(file))] : [], signature: 0)
        }
        let file = directory.url.appending(path: "document", directoryHint: .notDirectory)
        let nested = directory.url.appending(path: "nested", directoryHint: .isDirectory)
        return FolderListing(items: [try item(FileReference(file)), try item(FileReference(nested))], signature: 0)
    }

    func export(_ reference: FileReference, to staged: URL, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        try Data(repeating: 1, count: 4).write(to: staged)
        reportBytes?(4)
        started.finish()
        for await _ in release {}
        try Task.checkCancellation()
        let file = try FileHandle(forWritingTo: staged)
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: Data(repeating: 1, count: 4))
        reportBytes?(8)
        return FileMutationItem(url: reference.url, version: "original")
    }
}

private actor GatedUploadProvider: FileSystemProvider {
    nonisolated let root = URL(string: "memory://gated-upload/")!
    private let started: AsyncStream<Void>.Continuation
    private let release: AsyncStream<Void>
    private(set) var uploaded: Data?

    init(started: AsyncStream<Void>.Continuation, release: AsyncStream<Void>) {
        self.started = started
        self.release = release
    }

    nonisolated func capabilities(at reference: FileReference) -> Set<FileOperation> { [.write, .createFile] }

    func item(_ reference: FileReference) throws -> FileItem { throw CocoaError(.fileReadNoSuchFile) }

    func list(_ directory: FileReference, hidden: Bool, unlessUnchanged: Int?) throws -> FolderListing? { nil }

    func create(_ target: FileReference, directory: Bool, contentsOf staged: URL?, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        let staged = try #require(staged)
        started.finish()
        for await _ in release {}
        let data = try Data(contentsOf: staged)
        uploaded = data
        reportBytes?(Int64(data.count))
        return FileMutationItem(url: target.url, version: "uploaded")
    }
}

@Test @MainActor func remoteCopyReportsBytesBeforeItFinishesAndShowsTransfersOnce() async throws {
    let started = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    defer { release.continuation.finish() }
    let provider = GatedExportProvider(started: started.continuation, release: release.stream)
    let app = AppModel(fileSystems: FileSystems(additional: [provider]))
    let showDetails = app.transfers.onShowDetails
    var detailsRequests = 0
    app.transfers.onShowDetails = {
        detailsRequests += 1
        showDetails?()
    }
    let destination = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: destination) }
    let source = provider.root.appending(path: "document")

    app.transfers.start(items: [(src: source, dstDir: destination)], move: false)
    let job = try #require(app.transfers.jobs.first)
    #expect(!job.showsProgress)
    #expect(app.transfers.runningJobs.count == 1)
    #expect(app.transfers.detailJobs.first === job)
    #expect(!app.showTransfers && !app.showsSidebarTransfers)
    for await _ in started.stream {}

    let displayed = try await waitForPane { job.showsProgress }
    try #require(displayed)
    #expect(detailsRequests == 1)
    app.closeTransfers()

    let reported = try await waitForPane { job.doneBytes > 0 }
    try #require(reported)
    #expect(job.doneBytes == 4)
    #expect(job.totalBytes == 8)
    #expect(job.files.first?.done == 4)
    #expect(job.files.first?.state == .active)
    #expect(!job.isFinished)
    #expect(!app.showTransfers)
    #expect(detailsRequests == 1)

    release.continuation.finish()
    let finished = try await waitForPane { job.isFinished }
    try #require(finished)
    #expect(job.doneBytes == 8)
    #expect(job.totalBytes == 8)
    #expect(job.files.first?.destination == destination.appending(path: "document"))
    #expect(try Data(contentsOf: destination.appending(path: "document")) == Data(repeating: 1, count: 8))
}

@Test func cancellingAReviewedCopyDuringExportLeavesNoDestinationFolder() async throws {
    let started = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    defer { release.continuation.finish() }
    let source = GatedExportProvider(started: started.continuation, release: release.stream)
    let destination = MemoryProvider("cancel-reviewed-destination")
    let systems = FileSystems(additional: [source, destination])
    let plan = ReviewedFileCopy(source: source.root.appending(path: "document"),
                                sourceMetadata: .init(size: 8, modified: .distantPast, providerVersion: nil),
                                destination: destination.root.appending(path: "Projects/document"),
                                destinationRoot: destination.root, destinationMetadata: nil)
    let worker = Task { try await systems.transferReviewedCopy(plan) }
    for await _ in started.stream {}
    worker.cancel()
    release.continuation.finish()
    await #expect(throws: CancellationError.self) { try await worker.value }
    let listing = try await systems.list(destination.root, hidden: true)
    #expect(listing?.items.isEmpty == true)
}

@Test(arguments: [false, true])
@MainActor func completedDuplicateRespectsTheDestinationSelection(selectionChanged: Bool) async throws {
    let folder = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: folder) }
    let sourceURL = folder.appending(path: "document.txt")
    let otherURL = folder.appending(path: "other.txt")
    try Data([1]).write(to: sourceURL)
    try Data([2]).write(to: otherURL)

    let app = AppModel()
    let pane = app.active
    pane.navigate(to: folder)
    try #require(try await waitForPane { pane.items.count == 2 })
    let source = try #require(pane.items.first { $0.reference.sameLocation(as: sourceURL) }?.url)
    let other = try #require(pane.items.first { $0.reference.sameLocation(as: otherURL) }?.url)
    pane.selection = [source]
    app.duplicate([source])
    let job = try #require(app.transfers.jobs.first)
    if selectionChanged { pane.selection = [other] }
    try #require(try await waitForPane { job.isFinished })
    let result = try #require(job.files.first?.destination)
    #expect(!FileReference(result).sameLocation(as: source))

    let watch = try #require(pane.directoryWatches.first)
    let watcher = Task { await pane.watchDirectory(watch) }
    defer { watcher.cancel() }
    try #require(try await waitForPane { pane.items.contains { $0.reference.sameLocation(as: result) } })
    let visibleResult = try #require(pane.items.first { $0.reference.sameLocation(as: result) }?.url)
    #expect(pane.selection == [selectionChanged ? other : visibleResult])
    #expect(app.active === pane)
}

@Test @MainActor func stagingALocalFileDoesNotAdvanceTheRemoteUpload() async throws {
    let started = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    defer { release.continuation.finish() }
    let provider = GatedUploadProvider(started: started.continuation, release: release.stream)
    let app = AppModel(fileSystems: FileSystems(additional: [provider]))
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = directory.appending(path: "document")
    let data = Data(repeating: 1, count: 8)
    try data.write(to: source)

    app.transfers.start(items: [(src: source, dstDir: provider.root)], move: false)
    let job = try #require(app.transfers.jobs.first)
    for await _ in started.stream {}
    let reported = try await waitForPane { job.totalBytes == 8 }
    try #require(reported)
    #expect(job.doneBytes == 0)
    #expect(job.files.first?.done == 0)
    #expect(job.fraction == 0)

    release.continuation.finish()
    let finished = try await waitForPane { job.isFinished }
    try #require(finished)
    let uploaded = await provider.uploaded
    #expect(uploaded == data)
    #expect(job.doneBytes == 8)
    #expect(job.totalBytes == 8)
}

@Test @MainActor func remoteFolderProgressUsesTheWholeTreeBeforeTheFirstDownloadFinishes() async throws {
    let started = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    defer { release.continuation.finish() }
    let provider = GatedExportProvider(started: started.continuation, release: release.stream, hasTree: true)
    let app = AppModel(fileSystems: FileSystems(additional: [provider]))
    let destination = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: destination) }
    let folder = provider.root.appending(path: "folder", directoryHint: .isDirectory)
    let nested = folder.appending(path: "nested", directoryHint: .isDirectory)

    app.transfers.start(items: [(src: folder, dstDir: destination)], move: false)
    let job = try #require(app.transfers.jobs.first)
    let reported = try await waitForPane { job.doneBytes > 0 || job.isFinished }
    try #require(reported)
    #expect(!job.isFinished)
    #expect(job.doneBytes == 4)
    #expect(job.totalBytes == 16)
    #expect(job.files.first?.sizeIsEstimated == false)
    #expect(job.fraction == 0.25)

    release.continuation.finish()
    let finished = try await waitForPane { job.isFinished }
    try #require(finished)
    let listedFolders = await provider.listedFolders
    #expect(listedFolders == [folder, nested])
    #expect(job.doneBytes == 16)
    #expect(job.totalBytes == 16)
    #expect(job.failedFiles.isEmpty)
    let copied = destination.appending(path: "folder/nested/.hidden")
    #expect(try Data(contentsOf: copied) == Data(repeating: 1, count: 8))
}

@Test @MainActor func copyingBetweenProvidersAsksBeforeReplacingAnExistingFile() async throws {
    let from = MemoryProvider("replace-source")
    let to = MemoryProvider("replace-destination")
    let incoming = Data([1, 2, 3])
    let old = Data([4, 5])
    let source = await from.seed("document", data: incoming)
    let destination = await to.seed("document", data: old)
    let app = AppModel(fileSystems: FileSystems(additional: [from, to]))

    app.transfers.start(items: [(src: source, dstDir: to.root)], move: false)
    let job = try #require(app.transfers.jobs.first)
    let prompted = try await waitForPane { app.transfers.pending != nil }
    try #require(prompted)
    let conflict = try #require(app.transfers.pending)
    #expect(conflict.info.canReplace)
    #expect(conflict.info.dst == destination)
    let before = await from.exportCount
    let existing = await to.contents(destination)
    #expect(before == 0)
    #expect(existing == old)

    app.transfers.answer(conflict, choice: .replace, applyToAll: false)
    let finished = try await waitForPane { job.isFinished }
    try #require(finished)
    let exports = await from.exportCount
    let final = await to.contents(destination)
    #expect(exports == 1)
    #expect(final == incoming)
    #expect(job.failedFiles.isEmpty)
}

@Test(arguments: [false, true])
@MainActor func stoppingATransferCancelsAnInFlightProviderRead(closeProvider: Bool) async throws {
    let started = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    defer { release.continuation.finish() }
    let provider = GatedExportProvider(started: started.continuation, release: release.stream)
    let app = AppModel(fileSystems: FileSystems(additional: [provider]))
    let anotherWindow = AppModel(fileSystems: app.fileSystems)
    let manager = app.transfers
    let destination = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: destination) }
    let source = provider.root.appending(path: "document")

    manager.start(items: [(src: source, dstDir: destination)], move: false)
    let job = try #require(manager.jobs.first)
    for await _ in started.stream {}
    if closeProvider {
        #expect(anotherWindow.closeFileSystem(at: provider.root))
    } else {
        manager.cancel(job)
    }

    let finished = try await waitForPane { job.isFinished }
    try #require(finished)
    #expect(job.wasCancelled)
    #expect(job.files.first?.state == .cancelled)
    #expect(!FileManager.default.fileExists(atPath: destination.appending(path: "document").path))
}

@Test @MainActor func cancellingATransferDismissesItsPendingConflict() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appending(path: "document")
    let destination = root.appending(path: "destination", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
    let existing = destination.appending(path: "document")
    try Data([1]).write(to: source)
    try Data([2]).write(to: existing)
    let manager = TransferManager(fileSystems: .shared)

    manager.start(items: [(src: source, dstDir: destination)], move: false)
    let job = try #require(manager.jobs.first)
    let prompted = try await waitForPane { manager.pending != nil }
    try #require(prompted)
    manager.cancel(job)

    let finished = try await waitForPane { job.isFinished }
    #expect(finished)
    #expect(manager.pending == nil)
    #expect(try Data(contentsOf: existing) == Data([2]))
}

@Test @MainActor func retryLeavesACommittedCopyAlone() async throws {
    let source = MemoryProvider("retry-source", blocked: ["occupied"], failDeletes: true)
    let destination = MemoryProvider("retry-destination")
    let copied = await source.seed("copied", data: Data([1]))
    let blocked = await source.seed("occupied", data: Data([2]))
    let alreadyThere = await destination.seed("occupied", data: Data([3]))
    let manager = TransferManager(fileSystems: FileSystems(additional: [source, destination]))
    manager.start(items: [(src: copied, dstDir: destination.root), (src: blocked, dstDir: destination.root)], move: true)
    let job = try #require(manager.jobs.first)
    let finished = try await waitForPane { job.isFinished }
    try #require(finished)
    #expect(job.failedFiles.count == 2)
    #expect(job.retryableFailures.map(\.name) == ["occupied"])

    manager.retry(job)
    let retry = try #require(manager.jobs.first { $0 !== job })
    #expect(retry.items.map(\.src) == [blocked])
    #expect(job.failedFiles.map(\.name) == ["copied"])
    #expect(job.retryableFailures.isEmpty)
    let retryFinished = try await waitForPane { retry.isFinished }
    #expect(retryFinished)

    let original = await source.contents(copied)
    let output = await destination.contents(destination.root.appending(path: "copied"))
    let existing = await destination.contents(alreadyThere)
    #expect(original == Data([1]))
    #expect(output == original)
    #expect(existing == Data([3]))
}

@Test func mergeForAllKeepsPromptingOnFileConflicts() async throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let source = root.appending(path: "source", directoryHint: .isDirectory)
    let destination = root.appending(path: "destination", directoryHint: .isDirectory)
    for parent in [source, destination] {
        for folder in ["first", "second"] {
            try fm.createDirectory(at: parent.appending(path: folder), withIntermediateDirectories: true)
        }
    }
    let new = Data([1, 2])
    let original = Data([3, 4])
    try new.write(to: source.appending(path: "first/shared"))
    try original.write(to: destination.appending(path: "first/shared"))
    try new.write(to: source.appending(path: "second/new"))
    try original.write(to: destination.appending(path: "second/old"))

    let answers = MergeAnswers()
    let engine = TransferEngine(fileSystems: .shared, move: false, control: TransferControl()) { conflict in
        await answers.answer(conflict)
    }
    let errors = await engine.run(items: ["first", "second"].map {
        (src: source.appending(path: $0, directoryHint: .isDirectory), dstDir: destination)
    })
    let prompts = await answers.prompts

    #expect(errors.isEmpty)
    #expect(prompts == ["first", "shared"])
    #expect(try Data(contentsOf: destination.appending(path: "first/shared")) == original)
    #expect(try Data(contentsOf: destination.appending(path: "second/new")) == new)
    #expect(try Data(contentsOf: destination.appending(path: "second/old")) == original)
}

enum CopyUndoScenario: CaseIterable, Equatable, Sendable {
    case noTrash, withTrash, editedCopy, replacedCopy, editedSource, missingSource
}

@Test(arguments: CopyUndoScenario.allCases)
func undoOfOrdinaryCopyOnNetworkOrRemovableVolume(_ scenario: CopyUndoScenario) async throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let source = root.appending(path: "document")
    let folder = root.appending(path: "Съёмный том", directoryHint: .isDirectory)
    let destination = folder.appending(path: source.lastPathComponent)
    let trashItem = root.appending(path: "trashed")
    let contents = Data([1, 2])
    let edited = Data([3, 4])
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    try contents.write(to: source)

    let engine = TransferEngine(fileSystems: .shared, move: false, control: TransferControl(),
                                needsCopyVersion: { $0 == folder }) { _ in
        Issue.record("An ordinary copy shouldn't ask for a conflict decision.")
        return ConflictAnswer(choice: .stop, applyToAll: false)
    }
    let failures = await engine.run(items: [(src: source, dstDir: folder)])
    try #require(failures.isEmpty)
    var record = try #require(engine.records.first)
    try #require(record.copiedFileVersion != nil)
    // Simulate a volume that provides no usable inode identity.
    record.destinationIdentity = nil
    switch scenario {
    case .noTrash:
        break
    case .editedCopy:
        let handle = try FileHandle(forWritingTo: destination)
        try handle.write(contentsOf: edited)
        try handle.close()
    case .replacedCopy:
        try fm.moveItem(at: destination, to: root.appending(path: "previous copy"))
        try edited.write(to: destination)
    case .editedSource:
        try edited.write(to: source)
    case .withTrash, .missingSource:
        try fm.removeItem(at: source)
    }

    let work = AppModel.transferUndoWork([record], trash: { url in
        guard scenario == .withTrash else { throw CocoaError(.featureUnsupported) }
        try fm.moveItem(at: url, to: trashItem)
    })
    let error = work.perform(undoing: true)
    switch scenario {
    case .noTrash:
        try #require(error == nil)
        #expect(try fm.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(try Data(contentsOf: source) == contents)
        try #require(work.perform(undoing: false) == nil)
        #expect(try Data(contentsOf: destination) == contents)
        try #require(work.perform(undoing: true) == nil)
        #expect(try fm.contentsOfDirectory(atPath: folder.path).isEmpty)
    case .withTrash:
        try #require(error == nil)
        #expect(try fm.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(try Data(contentsOf: trashItem) == contents)
    case .editedCopy, .replacedCopy:
        #expect(error?.contains("The copy changed") == true)
        #expect(try Data(contentsOf: destination) == edited)
        #expect(try Data(contentsOf: source) == contents)
    case .editedSource, .missingSource:
        #expect(error?.contains("the original file is missing or has changed") == true)
        #expect(try Data(contentsOf: destination) == contents)
    }
}

@Test(arguments: [false, true])
@MainActor func replacingAFileCanBeUndoneAndRedone(move: Bool) async throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let source = root.appending(path: "document")
    let targetFolder = root.appending(path: "target", directoryHint: .isDirectory)
    try fm.createDirectory(at: targetFolder, withIntermediateDirectories: false)
    let target = targetFolder.appending(path: "document")
    let original = Data([1])
    let replacement = Data([2, 3])
    try original.write(to: target)
    try replacement.write(to: source)

    let engine = TransferEngine(fileSystems: .shared, move: move, control: TransferControl(), preset: .replace) { _ in
        Issue.record("The preset should answer the conflict.")
        return ConflictAnswer(choice: .stop, applyToAll: false)
    }
    let errors = await engine.run(items: [(src: source, dstDir: targetFolder)])
    try #require(errors.isEmpty)
    let record = try #require(engine.records.first)
    let backup = try #require(record.backup)
    #expect(try Data(contentsOf: backup.url) == original)
    #expect(try Data(contentsOf: target) == replacement)
    #expect(fm.fileExists(atPath: source.path) == !move)

    let app = AppModel()
    app.recordTransferUndo(move: move, records: [record])
    let undo = try #require(app.undoSteps.last?.work)
    try #require(undo.perform(undoing: true) == nil)
    #expect(try Data(contentsOf: target) == original)
    #expect(try Data(contentsOf: source) == replacement)
    try #require(undo.perform(undoing: false) == nil)
    #expect(try Data(contentsOf: target) == replacement)
    #expect(fm.fileExists(atPath: source.path) == !move)
    try #require(undo.perform(undoing: true) == nil)
    #expect(try Data(contentsOf: target) == original)
}

@Test func failedReplacementRestoresTheOriginalDestination() throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let source = root.appending(path: "source")
    let target = root.appending(path: "target")
    let sourceContents = Data([1])
    let targetContents = Data([2, 3])
    try sourceContents.write(to: source)
    try targetContents.write(to: target)
    let identity = try #require(FileObjectIdentity(at: target))

    #expect(throws: (any Error).self) {
        // Simulate the staged copy disappearing before the swap publishes it.
        try TransferEngine.replace(source, at: target, move: false) { _, _ in }
    }

    #expect(FileObjectIdentity(at: target) == identity)
    #expect(try Data(contentsOf: target) == targetContents)
    #expect(try Data(contentsOf: source) == sourceContents)
    #expect(try Set(fm.contentsOfDirectory(atPath: root.path)) == ["source", "target"])
}

@Test(arguments: [false, true])
@MainActor func undoOfCopyWithReplacePreservesEditsAtTheDestination(directory: Bool) async throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let source = root.appending(path: "document", directoryHint: directory ? .isDirectory : .notDirectory)
    let targetFolder = root.appending(path: "target", directoryHint: .isDirectory)
    try fm.createDirectory(at: targetFolder, withIntermediateDirectories: false)
    let target = targetFolder.appending(path: "document", directoryHint: directory ? .isDirectory : .notDirectory)
    if directory {
        for folder in [source, target] { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }
    }
    let original = Data([1])
    let copied = Data([2])
    let edited = Data([3, 4])
    let input = directory ? source.appending(path: "content") : source
    let output = directory ? target.appending(path: "content") : target
    try original.write(to: output)
    try copied.write(to: input)

    let engine = TransferEngine(fileSystems: .shared, move: false, control: TransferControl(), preset: .replace) { _ in
        Issue.record("The preset should answer the conflict.")
        return ConflictAnswer(choice: .stop, applyToAll: false)
    }
    let errors = await engine.run(items: [(src: source, dstDir: targetFolder)])
    try #require(errors.isEmpty)
    let record = try #require(engine.records.first)
    let backup = try #require(record.backup)
    let changed = directory ? target.appending(path: "new file") : output
    try edited.write(to: changed)
    #expect(FileObjectIdentity(at: target) == record.destinationIdentity)

    let app = AppModel()
    app.recordTransferUndo(move: false, records: [record])
    let undo = try #require(app.undoSteps.last?.work)
    #expect(undo.perform(undoing: true) != nil)
    #expect(try Data(contentsOf: changed) == edited)
    let backedUpContent = directory ? backup.url.appending(path: "content") : backup.url
    #expect(try Data(contentsOf: backedUpContent) == original)
}

@Test(arguments: [false, true])
func crossVolumeMoveKeepsTheSourceWhenACopiedDescendantChanges(replacing: Bool) throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let source = root.appending(path: "source", directoryHint: .isDirectory)
    let nested = source.appending(path: "nested", directoryHint: .isDirectory)
    try fm.createDirectory(at: nested, withIntermediateDirectories: true)
    let child = nested.appending(path: "document")
    try Data([1]).write(to: child)
    let childIdentity = try #require(FileObjectIdentity(at: child))
    let destination = root.appending(path: "destination", directoryHint: .isDirectory)
    let backup = replacing ? root.appending(path: "backup", directoryHint: .isDirectory) : nil
    let originalDestination = destination.appending(path: "original")
    if replacing {
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        try Data([2]).write(to: originalDestination)
    }

    #expect(throws: (any Error).self) {
        // Use the copy-and-publish path directly so the regression needs no second disk.
        try TransferEngine.copyAcrossVolumes(source, to: destination, backup: backup) { from, staged in
            try fm.copyItem(at: from, to: staged)
            try Data([3, 4]).write(to: child)
        }
    }

    #expect(FileObjectIdentity(at: child) == childIdentity)
    #expect(try Data(contentsOf: child) == Data([3, 4]))
    if replacing {
        #expect(try Data(contentsOf: originalDestination) == Data([2]))
        #expect(try Set(fm.contentsOfDirectory(atPath: root.path)) == ["source", "destination"])
    } else {
        #expect(try fm.contentsOfDirectory(atPath: root.path) == ["source"])
    }
}

@Test func unchangedCrossVolumeMovePublishesTheCopyAndRemovesTheSource() throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let source = root.appending(path: "source", directoryHint: .isDirectory)
    try fm.createDirectory(at: source, withIntermediateDirectories: false)
    try Data([1]).write(to: source.appending(path: "child"))
    let destination = root.appending(path: "destination", directoryHint: .isDirectory)

    try TransferEngine.copyAcrossVolumes(source, to: destination) { from, staged in
        try fm.copyItem(at: from, to: staged)
    }

    #expect(try Data(contentsOf: destination.appending(path: "child")) == Data([1]))
    #expect(try fm.contentsOfDirectory(atPath: root.path) == ["destination"])
}

@Test(arguments: [false, true])
func aMoveBetweenSMBAndALocalDiskNeverStagesOnSMB(towardLocal: Bool) throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let smb = root.appending(path: "share", directoryHint: .isDirectory)
    let local = root.appending(path: "disk", directoryHint: .isDirectory)
    for folder in [smb, local] { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }
    let smbPath = smb.resolvingSymlinksInPath().path
    let service = local.appending(path: "service")
    let workspace = LocalFileWorkspace(root: service) { directory in
        let path = directory.resolvingSymlinksInPath().path
        return path != smbPath && !path.hasPrefix(smbPath + "/")
    }
    let source = (towardLocal ? smb : local).appending(path: "source")
    let destination = (towardLocal ? local : smb).appending(path: "destination")
    try Data([1]).write(to: source)

    do {
        let operation = try workspace.begin()
        defer { operation.end() }
        #expect(throws: CocoaError.self) { try operation.temporary(near: smb.appending(path: "untouched")) }
    }

    try TransferEngine.copyAcrossVolumes(source, to: destination, workspace: workspace) { from, staged in
        #expect(from == source)
        if towardLocal {
            #expect(staged.path.hasPrefix(service.resolvingSymlinksInPath().path + "/"))
            #expect(try fm.contentsOfDirectory(atPath: smb.path) == ["source"])
        } else {
            #expect(staged == destination)
            #expect(try fm.contentsOfDirectory(atPath: smb.path).isEmpty)
        }
        try fm.copyItem(at: from, to: staged)
    }

    #expect(!fm.fileExists(atPath: source.path))
    #expect(try Data(contentsOf: destination) == Data([1]))
    #expect(try fm.contentsOfDirectory(atPath: smb.path) == (towardLocal ? [] : ["destination"]))
    workspace.finishSession()
}

@Test func interruptionAfterPublishingAnSMBMoveKeepsBothCopies() throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let smb = root.appending(path: "share", directoryHint: .isDirectory)
    try fm.createDirectory(at: smb, withIntermediateDirectories: false)
    let source = smb.appending(path: "source")
    let destination = root.appending(path: "destination")
    let service = root.appending(path: "service")
    let smbPath = smb.resolvingSymlinksInPath().path
    let workspace = LocalFileWorkspace(root: service) { $0.resolvingSymlinksInPath().path != smbPath }
    try Data([1]).write(to: source)

    #expect(throws: PartialTransferError.self) {
        try TransferEngine.copyAcrossVolumes(source, to: destination, workspace: workspace, cancelled: {
            fm.fileExists(atPath: destination.path)
        }) { from, staged in
            try fm.copyItem(at: from, to: staged)
        }
    }

    #expect(try fm.contentsOfDirectory(atPath: smb.path) == ["source"])
    #expect(try Data(contentsOf: source) == Data([1]))
    #expect(try Data(contentsOf: destination) == Data([1]))
    workspace.finishSession()
    #expect(try Data(contentsOf: destination) == Data([1]))
}

@Test func anSMBConflictDoesNotApplyAReplacePreset() async throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let smb = root.appending(path: "share", directoryHint: .isDirectory)
    try fm.createDirectory(at: smb, withIntermediateDirectories: false)
    let source = root.appending(path: "document")
    let existing = smb.appending(path: "document")
    try Data([1]).write(to: source)
    try Data([2]).write(to: existing)
    let smbPath = smb.resolvingSymlinksInPath().path
    let workspace = LocalFileWorkspace(root: root.appending(path: "service")) {
        $0.resolvingSymlinksInPath().path != smbPath
    }
    let engine = TransferEngine(fileSystems: .shared, move: false, control: TransferControl(), preset: .replace, workspace: workspace) { info in
        #expect(!info.replacementIsUndoable)
        return ConflictAnswer(choice: .keepBoth, applyToAll: false)
    }

    let errors = await engine.run(items: [(src: source, dstDir: smb)])
    #expect(errors.isEmpty)
    #expect(try Data(contentsOf: existing) == Data([2]))
    #expect(try Data(contentsOf: smb.appending(path: "document 2")) == Data([1]))
    #expect(try Set(fm.contentsOfDirectory(atPath: smb.path)) == ["document", "document 2"])
}

@Test(arguments: [false, true], [false, true])
func smbReplacementWorksWithoutTemporaryFilesOrUndo(move: Bool, directory: Bool) async throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let smb = root.appending(path: "share", directoryHint: .isDirectory)
    let inbound = smb.appending(path: "incoming", directoryHint: .isDirectory)
    try fm.createDirectory(at: inbound, withIntermediateDirectories: true)
    let source = inbound.appending(path: "document", directoryHint: directory ? .isDirectory : .notDirectory)
    let destination = smb.appending(path: "document", directoryHint: directory ? .isDirectory : .notDirectory)
    if directory {
        for folder in [source, destination] { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }
    }
    let input = directory ? source.appending(path: "source-child") : source
    let old = directory ? destination.appending(path: "old-child") : destination
    let output = directory ? destination.appending(path: "source-child") : destination
    try Data([1]).write(to: input)
    try Data([2]).write(to: old)
    let smbPath = smb.resolvingSymlinksInPath().path
    let service = root.appending(path: "service")
    let workspace = LocalFileWorkspace(root: service) {
        let path = $0.resolvingSymlinksInPath().path
        return path != smbPath && !path.hasPrefix(smbPath + "/")
    }
    let engine = TransferEngine(fileSystems: .shared, move: move, control: TransferControl(), workspace: workspace) { info in
        #expect(!info.replacementIsUndoable)
        return ConflictAnswer(choice: .replace, applyToAll: false)
    }

    let errors = await engine.run(items: [(src: source, dstDir: smb)])
    #expect(errors.isEmpty)
    #expect(engine.records.isEmpty)
    #expect(try Data(contentsOf: output) == Data([1]))
    if directory { #expect(!fm.fileExists(atPath: old.path)) }
    #expect(fm.fileExists(atPath: source.path) == !move)
    #expect(try Set(fm.contentsOfDirectory(atPath: smb.path)) == ["document", "incoming"])
    #expect(try fm.contentsOfDirectory(atPath: inbound.path) == (move ? [] : ["document"]))
    #expect(!fm.fileExists(atPath: service.path))
}

@Test func replacementWithoutUndoLeavesAnAncestorOfTheSourceIntact() async throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let destination = root.appending(path: "folder", directoryHint: .isDirectory)
    let source = destination.appending(path: "folder", directoryHint: .isDirectory)
    try fm.createDirectory(at: source, withIntermediateDirectories: true)
    let file = source.appending(path: "file")
    try Data([1]).write(to: file)
    let workspace = LocalFileWorkspace(root: root.appending(path: "service")) { _ in false }
    let engine = TransferEngine(fileSystems: .shared, move: false, control: TransferControl(), workspace: workspace) { _ in
        ConflictAnswer(choice: .replace, applyToAll: false)
    }

    let errors = await engine.run(items: [(src: source, dstDir: root)])
    #expect(!errors.isEmpty)
    #expect(engine.records.isEmpty)
    #expect(try Data(contentsOf: file) == Data([1]))
}

@Test func aReplacementCopySkipsTheServiceDirectoryInsideItsSource() async throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let source = root.appending(path: "documents", directoryHint: .isDirectory)
    let targetFolder = root.appending(path: "target", directoryHint: .isDirectory)
    let destination = targetFolder.appending(path: source.lastPathComponent, directoryHint: .isDirectory)
    for folder in [source, targetFolder, destination] { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }
    try Data([1]).write(to: source.appending(path: "file"))
    try Data([2]).write(to: source.appending(path: ".user-file"))
    let service = source.appending(path: "service", directoryHint: .isDirectory)
    let workspace = LocalFileWorkspace(root: service)
    let engine = TransferEngine(fileSystems: .shared, move: false, control: TransferControl(), preset: .replace, workspace: workspace) { _ in
        ConflictAnswer(choice: .stop, applyToAll: false)
    }

    let errors = await engine.run(items: [(source, targetFolder)])
    #expect(errors.isEmpty)
    #expect(try Set(fm.contentsOfDirectory(atPath: destination.path)) == ["file", ".user-file"])
    workspace.finishSession()
}

@Test func localPermanentDeleteRejectsAReplacementAtTheConfirmedPath() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "confirmed")
    let parked = root.appending(path: "original")
    try Data([1]).write(to: file)
    let confirmation = try await FileSystems.shared.snapshot(file, for: .delete)
    try FileManager.default.moveItem(at: file, to: parked)
    try Data([2]).write(to: file)

    await #expect(throws: (any Error).self) { try await FileSystems.shared.delete(confirmation) }
    #expect(try Data(contentsOf: file) == Data([2]))
    #expect(try Data(contentsOf: parked) == Data([1]))
}

@Test func renameUndoRejectsAReplacementAndCanBeRetried() async throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let file = root.appending(path: "before")
    let renamed = root.appending(path: "after")
    let parked = root.appending(path: "original")
    try Data([1]).write(to: file)
    let history = try await FileSystems.shared.rename([(file, "after")])
    let undo = try #require(history)
    try fm.moveItem(at: renamed, to: parked)
    try Data([2]).write(to: renamed)

    #expect(undo.perform(undoing: true) != nil)
    #expect(try Data(contentsOf: renamed) == Data([2]))
    #expect(!fm.fileExists(atPath: file.path))

    try fm.moveItem(at: renamed, to: root.appending(path: "replacement"))
    try fm.moveItem(at: parked, to: renamed)
    try #require(undo.perform(undoing: true) == nil)
    #expect(try Data(contentsOf: file) == Data([1]))
    #expect(!fm.fileExists(atPath: renamed.path))
}

@Test func batchRenameRollsBackWhenADestinationAppearsAfterPlanning() throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let first = root.appending(path: "first")
    let second = root.appending(path: "second")
    let blocker = root.appending(path: "second renamed")
    try Data([1]).write(to: first)
    try Data([2]).write(to: second)
    let plan = try BatchRenamePlan([(first, "first renamed"), (second, "second renamed")])
    try Data([3]).write(to: blocker)

    #expect(plan.perform() != nil)
    #expect(try Data(contentsOf: first) == Data([1]))
    #expect(try Data(contentsOf: second) == Data([2]))
    #expect(try Data(contentsOf: blocker) == Data([3]))
    #expect(try Set(fm.contentsOfDirectory(atPath: root.path)) == ["first", "second", "second renamed"])
}

@Test func concurrentCreatesChooseDistinctNamesAndKeepExistingFiles() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let existing = root.appending(path: "untitled.txt")
    try Data([1, 2, 3]).write(to: existing)

    async let left = FileSystems.shared.create(in: root, folder: false)
    async let right = FileSystems.shared.create(in: root, folder: false)
    let (a, b) = try await (left, right)

    #expect(Set([a.url.lastPathComponent, b.url.lastPathComponent]) == ["untitled 2.txt", "untitled 3.txt"])
    #expect(try Data(contentsOf: existing) == Data([1, 2, 3]))
    #expect(try Data(contentsOf: a.url).isEmpty)
    #expect(try Data(contentsOf: b.url).isEmpty)
}
