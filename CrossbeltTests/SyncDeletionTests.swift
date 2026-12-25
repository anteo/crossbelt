import Foundation
import Testing
@testable import Crossbelt

struct SyncDeletionTests {
    enum BeforeExecution: CaseIterable {
        case unchanged, remoteRestored, localEdited
    }

    @Test(arguments: BeforeExecution.allCases)
    @MainActor func reviewedRemoteDeletionOnlyMovesAnUnchangedLocalCopyToTrash(before: BeforeExecution) async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let local = directory.appending(path: "Local", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: false)
        let filename = "report-\(UUID().uuidString).txt"
        let source = local.appending(path: filename)
        let original = Data([1, 2, 3])
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try original.write(to: source)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: source.path)
        let remote = MemoryProvider("sync-deleted-\(UUID().uuidString)")
        let systems = FileSystems(additional: [remote])
        let identity = try #require(SyncFolderIdentity.forVolume(local))
        let remoteIdentity = SyncFolderIdentity(["test", "reports"])
        let pair = try #require(SyncFolderPair(left: identity, right: remoteIdentity))
        let history = SyncHistory(url: directory.appending(path: "history.sqlite"))
        let metadata = ReviewedFileCopy.Metadata(size: Int64(original.count), modified: date, providerVersion: nil)
        try await history.save([filename: pair.record(left: metadata, right: metadata)], for: pair, observed: date)

        let app = AppModel(fileSystems: systems, syncHistory: history)
        let session = SyncSession(left: local, right: remote.root, canSynchronize: true, fileSystems: systems, historyPair: pair)
        app.sync = session
        await app.loadComparison(session, scope: session.scope)
        let row = try #require(session.rows.first)
        #expect(row.historyChange == .deleted)
        #expect(row.action == .skip)
        #expect(Set(session.choices(for: row)) == [.skip, .trash, .toRight])

        session.direction = .leftToRight
        session.applyOptions()
        #expect(session.rows.first?.action == .toRight)
        session.addsFiles = false
        session.applyOptions()
        #expect(session.rows.first?.action == .skip)
        session.addsFiles = true
        session.direction = .rightToLeft
        session.applyOptions()
        #expect(session.rows.first?.action == .skip)
        session.direction = .both
        session.applyOptions()
        #expect(session.rows.first?.action == .skip)
        session.setAction(.trash, for: filename)
        #expect(session.rows.first?.action == .trash)

        switch before {
        case .unchanged: break
        case .remoteRestored: await remote.seed(filename, data: original, modified: date)
        case .localEdited: try Data([4, 5, 6, 7]).write(to: source)
        }
        app.runSync(session)
        try #require(try await waitForPane { app.syncBatches.isEmpty })

        switch before {
        case .unchanged:
            #expect(!FileManager.default.fileExists(atPath: source.path))
            let undo = try #require(app.undoSteps.last?.work)
            #expect(undo.perform(undoing: true) == nil)
            #expect(try Data(contentsOf: source) == original)
        case .remoteRestored:
            #expect(try Data(contentsOf: source) == original)
            #expect(app.undoSteps.isEmpty)
        case .localEdited:
            #expect(try Data(contentsOf: source) == Data([4, 5, 6, 7]))
            #expect(app.undoSteps.isEmpty)
        }
        #expect(await remote.exportCount == 0)
    }
}
