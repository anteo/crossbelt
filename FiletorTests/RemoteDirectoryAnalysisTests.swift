import Foundation
import Testing
@testable import Filetor

struct RemoteDirectoryAnalysisTests {
    @Test func recursiveSearchPreservesProviderURLsAndRelativeFolders() async {
        let provider = MemoryProvider("search-tree", blocked: ["Shortcut"])
        let systems = FileSystems(additional: [provider])
        await provider.seed("Projects")
        await provider.seed("Projects/Review")
        let note = await provider.seed("Projects/Review/Résumé.txt", data: Data())
        let hidden = await provider.seed("Projects/.resume.txt", data: Data())
        await provider.seed("Shortcut", isLink: true)
        await provider.seed("Shortcut/resume.txt", data: Data())

        for showHidden in [false, true] {
            var matches: [FileItem] = []
            for await batch in await systems.search(SavedSearch(nameContains: "resume"), in: provider.root, showHidden: showHidden) {
                #expect(batch.error == nil)
                matches.append(contentsOf: batch.items)
            }
            #expect(Set(matches.map(\.url)) == (showHidden ? [note, hidden] : [note]))
            #expect(matches.first(where: { $0.url == note })?.folder == "Projects/Review")
        }
        #expect(await provider.exportCount == 0)
    }

    @Test func searchContinuesPastUnreadableFoldersAndShowsEachOnce() async {
        let provider = MemoryProvider("search-incomplete", unreadable: ["/Private", "/Projects/Reports"])
        let systems = FileSystems(additional: [provider])
        let report = await provider.seed("report.txt", data: Data())
        let privateFolder = await provider.seed("Private")
        await provider.seed("Projects")
        let reports = await provider.seed("Projects/Reports")
        let otherReport = await provider.seed("Projects/approval-report.txt", data: Data())
        var matches: [FileItem] = []
        for await batch in await systems.search(SavedSearch(nameContains: "report"), in: provider.root, showHidden: false) {
            batch.append(to: &matches)
            #expect(batch.error == nil)
        }
        #expect(matches.count == 4)
        #expect(Set(matches.filter { $0.folderReadError == nil }.map(\.url)) == [report, otherReport])
        let warnings = matches.filter { $0.folderReadError != nil }
        #expect(Set(warnings.map(\.url)) == [privateFolder, reports])
        #expect(warnings.first { $0.url == reports }?.folder == "Projects")
    }

    @Test @MainActor func paneSearchesByMetadataWithoutANameInTheSelectedScope() async throws {
        let provider = MemoryProvider("pane-metadata-search")
        let systems = FileSystems(additional: [provider])
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let PDF = await provider.seed("report.PDF", data: Data(repeating: 0, count: 10), modified: date)
        await provider.seed("old.pdf", data: Data(repeating: 0, count: 10), modified: date.addingTimeInterval(-120))
        await provider.seed("unknown.pdf", data: Data(repeating: 0, count: 10))
        await provider.seed("small.pdf", data: Data(), modified: date)
        await provider.seed("large.txt", data: Data(repeating: 0, count: 10), modified: date)
        await provider.seed("Review")
        let image = await provider.seed("Review/draft.PNG", data: Data(repeating: 0, count: 20), modified: date)
        let pane = PaneModel(url: provider.root, fileSystems: systems)
        #expect(pane.searchFeatures == .listing)

        var query = SavedSearch(groups: ["pdf"], extensions: ".png", recursive: false,
                                modifiedAfter: date.addingTimeInterval(-30), modifiedBefore: date.addingTimeInterval(30),
                                minBytes: 8, maxBytes: 20)
        pane.applySearch(query)
        #expect(pane.searchActive)
        #expect(pane.filter.isEmpty)
        try #require(try await waitForPane { !pane.searching })
        #expect(pane.searchResults.map(\.url) == [PDF])

        query.recursive = true
        pane.applySearch(query)
        try #require(try await waitForPane { !pane.searching })
        #expect(Set(pane.searchResults.map(\.url)) == [PDF, image])
        #expect(await provider.exportCount == 0)
    }

    @Test @MainActor func warningsAreExcludedFromFileActions() async {
        let provider = MemoryProvider("search-actions")
        let app = AppModel(fileSystems: FileSystems(additional: [provider]))
        let file = await provider.seed("report.txt", data: Data())
        let directory = await provider.seed("Private")
        let item = FileItem(reference: FileReference(file), isDirectory: false)
        var warning = FileItem(reference: FileReference(directory), isDirectory: true)
        warning.folderReadError = "Permission denied."
        app.active.selection = [file, directory]

        #expect(app.active.selectedFiles(in: [item, warning]) == [item])
        #expect(CommandContext(app: app, selection: [item, warning]).urls == [file])
        #expect(app.active.dragURLs(startingAt: warning).isEmpty)
    }

    @Test func cancellingTheWalkStopsBeforeReadingAnotherDirectory() async throws {
        let provider = MemoryProvider("cancel-tree", blocked: ["Private"])
        let systems = FileSystems(additional: [provider])
        await provider.seed("Private")
        let walk = Task {
            try await systems.walkDirectory(provider.root, recursive: true, hidden: false) { path, _ in
                #expect(path.isEmpty)
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            }
        }
        await #expect(throws: CancellationError.self) { try await walk.value }
    }
}
