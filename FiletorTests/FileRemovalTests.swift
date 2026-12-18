import Foundation
import Testing
@testable import Filetor

private actor GatedRemovalProvider: FileSystemProvider {
    nonisolated let root = URL(string: "memory://gated-removal/")!
    private let started: AsyncStream<Void>.Continuation
    private let release: AsyncStream<Void>
    nonisolated private let hasTrash: Bool
    private(set) var removals: [URL] = []

    init(started: AsyncStream<Void>.Continuation, release: AsyncStream<Void>, hasTrash: Bool = true) {
        self.started = started
        self.release = release
        self.hasTrash = hasTrash
    }

    nonisolated func capabilities(at reference: FileReference) -> Set<FileOperation> {
        hasTrash ? [.delete, .trash] : [.delete]
    }

    func item(_ reference: FileReference) throws -> FileItem {
        FileItem(reference: reference, isDirectory: false)
    }

    func list(_ directory: FileReference, hidden: Bool, unlessUnchanged: Int?) throws -> FolderListing? { nil }

    func snapshot(_ reference: FileReference) throws -> FileMutationItem {
        FileMutationItem(url: reference.url, version: "original")
    }

    func delete(_ item: FileMutationItem) async {
        removals.append(item.url)
        if removals.count == 1 {
            started.finish()
            for await _ in release {}
        }
    }

    func trash(_ item: FileMutationItem) async -> FileMutationItem? {
        await delete(item)
        return nil
    }
}

@Test(arguments: [1, 3])
@MainActor func deleteCommandConfirmsAndRemovesTheWholeSelectionWithoutTrash(count: Int) async throws {
    let started = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    release.continuation.finish()
    let provider = GatedRemovalProvider(started: started.continuation, release: release.stream, hasTrash: false)
    let app = AppModel(fileSystems: FileSystems(additional: [provider]))
    let urls = (0..<count).map { provider.root.appending(path: "file-\($0)", directoryHint: .notDirectory) }
    let items = urls.map { FileItem(reference: FileReference($0), isDirectory: false) }
    let context = CommandContext(app: app, selection: items)
    let command = CommandCatalog["trash"]

    #expect(command.title(in: context) == "Delete Immediately…")
    #expect(command.perform(in: context))
    let prepared = try await waitForPane { app.pendingDelete != nil }
    try #require(prepared)
    let confirmed = try #require(app.pendingDelete)
    #expect(Set(confirmed.map(\.url)) == Set(urls))
    let beforeConfirmation = await provider.removals
    #expect(beforeConfirmation.isEmpty)

    app.pendingDelete = nil
    app.confirmDelete(confirmed)
    let finished = try await waitForPane { app.transfers.jobs.first?.isFinished == true }
    try #require(finished)
    let removed = await provider.removals
    #expect(Set(removed) == Set(urls))
}

@Test(arguments: [false, true])
@MainActor func cancellingRemovalStopsBeforeTheNextItem(permanent: Bool) async throws {
    let started = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    defer { release.continuation.finish() }
    let provider = GatedRemovalProvider(started: started.continuation, release: release.stream)
    let app = AppModel(fileSystems: FileSystems(additional: [provider]))
    let urls = [provider.root.appending(path: "first"), provider.root.appending(path: "second")]

    if permanent {
        app.pendingDelete = urls.map { FileMutationItem(url: $0, version: "original") }
        app.confirmDelete()
    } else {
        app.trash(Set(urls))
    }

    let displayed = try await waitForPane { !app.transfers.jobs.isEmpty }
    try #require(displayed)
    let job = try #require(app.transfers.jobs.first)
    for await _ in started.stream {}
    app.transfers.cancel(job)
    release.continuation.finish()

    let finished = try await waitForPane { job.isFinished }
    try #require(finished)
    let removals = await provider.removals
    #expect(removals.count == 1)
    #expect(job.wasCancelled)
    #expect(app.pendingDelete == nil)
}
