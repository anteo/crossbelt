import Foundation
import Testing
@testable import Crossbelt

private actor GatedRemovalProvider: FileSystemProvider {
    nonisolated let root: URL
    private let started: AsyncStream<Void>.Continuation
    private let release: AsyncStream<Void>
    nonisolated private let hasTrash: Bool
    private let fails: Bool
    private var files: [URL]
    private(set) var removals: [URL] = []

    init(started: AsyncStream<Void>.Continuation, release: AsyncStream<Void>, hasTrash: Bool = true,
         filenames: [String] = [], fails: Bool = false) {
        let root = URL(string: "memory://gated-removal/")!
        self.root = root
        self.started = started
        self.release = release
        self.hasTrash = hasTrash
        self.fails = fails
        files = filenames.map { root.appending(path: $0, directoryHint: .notDirectory) }
    }

    nonisolated func capabilities(at reference: FileReference) -> Set<FileOperation> {
        hasTrash ? [.list, .delete, .trash] : [.list, .delete]
    }

    func item(_ reference: FileReference) throws -> FileItem {
        FileItem(reference: reference, isDirectory: false)
    }

    func list(_ directory: FileReference, hidden: Bool, unlessUnchanged: Int?) throws -> FolderListing? {
        let signature = files.hashValue
        guard signature != unlessUnchanged else { return nil }
        let items = files.map { FileItem(reference: FileReference($0), isDirectory: false) }
        return FolderListing(items: items, signature: signature)
    }

    func snapshot(_ reference: FileReference) throws -> FileMutationItem {
        FileMutationItem(url: reference.url, version: "original")
    }

    func delete(_ item: FileMutationItem) async throws {
        removals.append(item.url)
        if removals.count == 1 {
            started.finish()
            for await _ in release {}
        }
        if fails { throw CocoaError(.fileWriteNoPermission) }
        files.removeAll { $0 == item.url }
    }

    func trash(_ item: FileMutationItem) async throws -> FileMutationItem? {
        try await delete(item)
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
    #expect(Set(confirmed.items.map(\.url)) == Set(urls))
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
        app.pendingDelete = .init(items: urls.map { FileMutationItem(url: $0, version: "original") })
        app.confirmDelete()
    } else {
        app.trash(Set(urls))
    }

    let displayed = try await waitForPane { app.transfers.hasVisibleActive }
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

private enum RemovalSelectionScenario: CaseIterable, Sendable {
    case middle, last, failure, newSelection, deselection
}

@Test(arguments: RemovalSelectionScenario.allCases, [false, true])
@MainActor private func removalKeepsTheCursorInPlace(scenario: RemovalSelectionScenario, permanent: Bool) async throws {
    for mode in 0...2 {
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let provider = GatedRemovalProvider(started: started.continuation, release: release.stream, hasTrash: !permanent,
                                            filenames: ["First", "Middle", "Last"], fails: scenario == .failure)
        let app = AppModel(fileSystems: FileSystems(additional: [provider]))
        let pane = app.active
        pane.navigate(to: provider.root)
        pane.viewMode = mode
        let loaded = try await waitForPane { pane.items.count == 3 }
        try #require(loaded)
        let files = pane.visibleFiles()
        let removed = files[scenario == .last ? 2 : 1].url
        pane.selection = [removed]

        #expect(CommandCatalog["trash"].perform(in: CommandContext(app: app, sourcePane: pane)))
        if permanent {
            let prepared = try await waitForPane { app.pendingDelete != nil }
            try #require(prepared)
            let request = try #require(app.pendingDelete)
            app.pendingDelete = nil
            app.confirmDelete(request)
        }
        let displayed = try await waitForPane { app.transfers.hasVisibleActive }
        try #require(displayed)
        let job = try #require(app.transfers.jobs.first)
        for await _ in started.stream {}

        let expected: Set<URL>
        switch scenario {
        case .middle:
            // Directory notifications can remove the selected row before the operation reports completion.
            pane.retainSelection(in: provider.root, items: files.filter { $0.url != removed })
            #expect(pane.selection.isEmpty)
            expected = [files[2].url]
        case .last: expected = [files[1].url]
        case .failure: expected = [removed]
        case .newSelection:
            pane.selection = [files[0].url]
            expected = pane.selection
        case .deselection:
            pane.selection = []
            expected = []
        }
        release.continuation.finish()
        let finished = try await waitForPane { job.isFinished }
        try #require(finished)
        #expect(pane.selection == expected)
        #expect((app.alert != nil) == (scenario == .failure))
        if scenario == .middle || scenario == .last {
            let cursor = mode == 1 ? pane.iconSelectionCursor.position : pane.columns.selectionCursor.position
            #expect(mode == 0 || cursor == expected.first)
            #expect(pane.folderToReveal == expected.first)
        }
    }
}
