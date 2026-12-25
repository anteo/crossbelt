import Foundation
import Testing
@testable import Crossbelt

private actor GatedFolderProvider: FileSystemProvider {
    nonisolated let root = URL(string: "memory://gated-folder/")!
    private let firstReadStarted: AsyncStream<Void>.Continuation
    private let releaseFirstRead: AsyncStream<Void>
    private(set) var reads = 0
    private var activeReads = 0
    private(set) var maxActiveReads = 0

    init(firstReadStarted: AsyncStream<Void>.Continuation, releaseFirstRead: AsyncStream<Void>) {
        self.firstReadStarted = firstReadStarted
        self.releaseFirstRead = releaseFirstRead
    }

    nonisolated func capabilities(at reference: FileReference) -> Set<FileOperation> { [.list] }

    func item(_ reference: FileReference) throws -> FileItem {
        FileItem(reference: reference, isDirectory: true)
    }

    func list(_ directory: FileReference, hidden: Bool, unlessUnchanged: Int?) async throws -> FolderListing? {
        reads += 1
        let revision = reads
        activeReads += 1
        maxActiveReads = max(maxActiveReads, activeReads)
        defer { activeReads -= 1 }
        if revision == 1 {
            firstReadStarted.finish()
            for await _ in releaseFirstRead {}
        }
        return FolderListing(items: [], signature: revision)
    }
}

private extension FolderReadCoordinator {
    func readAfterSignaling(_ directory: URL, using systems: FileSystems, notBefore: ContinuousClock.Instant?,
                            started: AsyncStream<Void>.Continuation) async -> FolderListing? {
        // Signal from the coordinator's actor so the first subscriber cannot retire the read
        // between this signal and the second subscriber acquiring its in-flight slot.
        started.finish()
        return await read(directory, using: systems, hidden: false, notBefore: notBefore, priority: .utility)
    }
}

@Test(arguments: [false, true])
func concurrentFolderReadsShareWorkUnlessAReloadNeedsAFreshRead(forceReload: Bool) async {
    let firstStarted = AsyncStream<Void>.makeStream()
    let secondStarted = AsyncStream<Void>.makeStream()
    let releaseFirstRead = AsyncStream<Void>.makeStream()
    let provider = GatedFolderProvider(firstReadStarted: firstStarted.continuation, releaseFirstRead: releaseFirstRead.stream)
    let systems = FileSystems(additional: [provider])
    let first = Task {
        defer { firstStarted.continuation.finish() }
        return await systems.reads.read(provider.root, using: systems, hidden: false, priority: .utility)
    }
    for await _ in firstStarted.stream {}

    let notBefore: ContinuousClock.Instant? = forceReload ? .now : nil
    let second = Task {
        await systems.reads.readAfterSignaling(provider.root, using: systems, notBefore: notBefore,
                                              started: secondStarted.continuation)
    }
    for await _ in secondStarted.stream {}
    if forceReload { first.cancel() }
    releaseFirstRead.continuation.finish()

    let original = await first.value
    let refreshed = await second.value
    let readCount = await provider.reads
    let peak = await provider.maxActiveReads
    #expect(original?.signature == (forceReload ? nil : 1))
    #expect(refreshed?.signature == (forceReload ? 2 : 1))
    #expect(readCount == (forceReload ? 2 : 1))
    #expect(peak == 1)
}
