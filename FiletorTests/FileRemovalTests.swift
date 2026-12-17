import Foundation
import Testing
@testable import Filetor

private actor GatedRemovalProvider: FileSystemProvider {
    nonisolated let root = URL(string: "memory://gated-removal/")!
    private let started: AsyncStream<Void>.Continuation
    private let release: AsyncStream<Void>
    private(set) var removals: [URL] = []

    init(started: AsyncStream<Void>.Continuation, release: AsyncStream<Void>) {
        self.started = started
        self.release = release
    }

    nonisolated func capabilities(at reference: FileReference) -> Set<FileOperation> { [.delete, .trash] }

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
