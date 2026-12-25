import Foundation
import Testing
@testable import Crossbelt

struct SyncHistoryTests {
    @Test @MainActor func equalLocalFoldersCanSeedHistoryAndLaterDetectDeletionsAndConflicts() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appending(path: "SyncState.sqlite")
        let history = SyncHistory(url: database)
        let left = directory.appending(path: "Left", directoryHint: .isDirectory)
        let right = directory.appending(path: "Right", directoryHint: .isDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: left, withIntermediateDirectories: false)
        try fm.createDirectory(at: right, withIntermediateDirectories: false)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        for folder in [left, right] {
            for name in ["removed.txt", "changed.txt", "conflict.txt"] {
                try write([1], to: folder.appending(path: name), modified: date)
            }
        }

        let systems = FileSystems()
        let app = AppModel(fileSystems: systems, syncHistory: history)
        app.dual = true
        app.groups[0].current.navigate(to: left)
        app.groups[1].current.navigate(to: right)
        app.compareFolders()
        let session = try #require(app.sync)
        let pair = try #require(session.historyPair)
        await app.loadComparison(session, scope: session.scope)
        #expect(session.same == 3)
        #expect(session.rows.isEmpty)
        #expect(session.newMatches.count == 3)
        app.runSync(session)
        try #require(try await waitForPane { app.sync == nil })
        #expect(app.transfers.jobs.isEmpty)

        try fm.removeItem(at: right.appending(path: "removed.txt"))
        try write([2], to: left.appending(path: "changed.txt"), modified: date.addingTimeInterval(60))
        try write([3], to: left.appending(path: "conflict.txt"), modified: date.addingTimeInterval(60))
        try write([4], to: right.appending(path: "conflict.txt"), modified: date.addingTimeInterval(120))
        try write([5], to: left.appending(path: "new.txt"), modified: date)

        let reversedPair = try #require(SyncFolderPair(left: pair.right, right: pair.left))
        let comparison = try await FolderAnalysis.compare(right, left, scope: session.scope, using: systems,
                                                           pair: reversedPair, history: SyncHistory(url: database))
        let reversed = SyncSession(left: right, right: left, canSynchronize: true, fileSystems: systems, historyPair: reversedPair)
        reversed.rows = comparison.rows
        reversed.applyOptions()
        #expect(reversed.rows.first { $0.rel == "removed.txt" }?.historyChange == .deleted)
        #expect(reversed.rows.first { $0.rel == "removed.txt" }?.action == .skip)
        #expect(reversed.rows.first { $0.rel == "conflict.txt" }?.historyChange == .conflict)
        #expect(reversed.rows.first { $0.rel == "conflict.txt" }?.action == .skip)
        #expect(reversed.rows.first { $0.rel == "changed.txt" }?.action == .toLeft)
        #expect(reversed.rows.first { $0.rel == "new.txt" }?.action == .toLeft)
    }

    @Test @MainActor func successfulCopyRecordsServerTimeAndChecksumAcrossReconnect() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = SyncHistory(url: directory.appending(path: "SyncState.sqlite"))
        let left = directory.appending(path: "Documents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: false)
        let source = left.appending(path: "report.txt")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try write([1, 2, 3], to: source, modified: date)
        let writtenDate = date.addingTimeInterval(120)
        let right = MemoryProvider("sync-history-first-connection", writtenModificationDate: writtenDate)
        let systems = FileSystems(additional: [right])
        let remoteFolder = SyncFolderIdentity(["test", "documents"])
        let localFolder = try #require(SyncFolderIdentity.forVolume(left))
        let pair = try #require(SyncFolderPair(left: localFolder, right: remoteFolder))
        let scope = FolderScanScope()

        let comparison = try await FolderAnalysis.compare(left, right.root, scope: scope, using: systems, pair: pair, history: history)
        let session = SyncSession(left: left, right: right.root, canSynchronize: true, fileSystems: systems, historyPair: pair)
        session.rows = comparison.rows
        session.applyOptions()
        let copy = try #require(session.reviewedCopies(history: history).first)
        let result = try await systems.transferReviewedCopy(copy)
        #expect(result == right.root.appending(path: "report.txt"))
        let records = try await history.records(for: pair)
        let record = try #require(records["report.txt"])
        #expect(pair.sides(of: record).right.modified == writtenDate)
        #expect(record.checksum?.count == 32)

        let reconnected = MemoryProvider("sync-history-next-connection")
        await reconnected.seed("report.txt", data: Data([1, 2, 3]), modified: writtenDate)
        let nextSystems = FileSystems(additional: [reconnected])
        let next = try await FolderAnalysis.compare(left, reconnected.root, scope: scope, using: nextSystems, pair: pair, history: history)
        #expect(next.same == 1)
        #expect(next.rows.isEmpty)

        try FileManager.default.setAttributes([.modificationDate: date.addingTimeInterval(180)], ofItemAtPath: source.path)
        let touched = try await FolderAnalysis.compare(left, reconnected.root, scope: scope, using: nextSystems, pair: pair, history: history)
        #expect(touched.rows.isEmpty)
        await reconnected.seed("report.txt", data: Data([4, 5, 6]), modified: writtenDate.addingTimeInterval(60))
        let changed = try await FolderAnalysis.compare(left, reconnected.root, scope: scope, using: nextSystems, pair: pair, history: history)
        #expect(changed.rows.first?.historyChange == .modifiedOnRight)
        #expect(await reconnected.exportCount == 0)
    }

    private func write(_ bytes: [UInt8], to url: URL, modified: Date) throws {
        try Data(bytes).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }
}
