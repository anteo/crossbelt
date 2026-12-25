import Foundation
import Testing
@testable import Crossbelt

struct SyncChoiceTests {
    @Test @MainActor func confirmedFolderSkipAppliesToFutureDescendantsAndCanBeReset() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = directory.appending(path: "SyncState.sqlite")
        let store = SyncHistory(url: db)
        let left = MemoryProvider("sync-choices-left")
        let right = MemoryProvider("sync-choices-right")
        let leftIdentity = SyncFolderIdentity.mounted("smb://left/shared", path: [])
        let rightIdentity = SyncFolderIdentity.mounted("smb://right/shared", path: [])
        let pair = try #require(SyncFolderPair(left: leftIdentity, right: rightIdentity))
        let systems = FileSystems(additional: [left, right])
        await left.seed("Target")
        await left.seed("Target/old.txt", data: Data([1]))

        let app = AppModel(fileSystems: systems, syncHistory: store)
        let session = SyncSession(left: left.root, right: right.root, canSynchronize: true, fileSystems: systems, historyPair: pair)
        app.sync = session
        await app.loadComparison(session, scope: session.scope)
        session.setFolderAction(.toRight, for: "Target")
        #expect(session.actionChanges.isEmpty)
        session.setFolderAction(.skip, for: "Target")
        #expect(session.rows.first?.action == .skip)
        let beforeConfirmation = try await store.choices(for: pair)
        #expect(beforeConfirmation.isEmpty)
        app.runSync(session)
        try #require(try await waitForPane { app.sync == nil })
        #expect(app.transfers.jobs.isEmpty)

        await left.seed("Target/new.txt", data: Data([2]))
        await left.seed("TargetBackup")
        await left.seed("TargetBackup/keep.txt", data: Data([3]))
        let swapped = try #require(SyncFolderPair(left: rightIdentity, right: leftIdentity))
        let reopened = SyncHistory(url: db)
        let otherApp = AppModel(fileSystems: systems, syncHistory: reopened)
        let next = SyncSession(left: right.root, right: left.root, canSynchronize: true, fileSystems: systems, historyPair: swapped)
        otherApp.sync = next
        await otherApp.loadComparison(next, scope: next.scope)
        #expect(next.rows.filter { $0.rel.hasPrefix("Target/") }.map(\.action) == [.skip, .skip])
        #expect(next.rows.first { $0.rel.hasPrefix("TargetBackup/") }?.action == .toLeft)

        next.resetFolderAction("Target")
        #expect(next.rows.allSatisfy { $0.action == .toLeft })
        try await reopened.save([:], for: swapped, observed: .distantPast, choices: next.actionChanges)
        let cleared = try await store.choices(for: pair)
        #expect(cleared.isEmpty)
    }

    @Test @MainActor func savedCopyKeepsItsDestinationAndLeavesNewConflictsForReview() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = SyncHistory(url: directory.appending(path: "SyncState.sqlite"))
        let left = MemoryProvider("sync-choice-copy-left")
        let right = MemoryProvider("sync-choice-copy-right")
        let systems = FileSystems(additional: [left, right])
        let a = SyncFolderIdentity.mounted("smb://left/shared", path: [])
        let b = SyncFolderIdentity.mounted("smb://right/shared", path: [])
        let pair = try #require(SyncFolderPair(left: a, right: b))
        let swapped = try #require(SyncFolderPair(left: b, right: a))
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let leftFile = await left.seed("file.txt", data: Data([1]), modified: date)
        let rightFile = await right.seed("file.txt", data: Data([2]), modified: date.addingTimeInterval(60))
        let key = SyncHistory.ChoiceKey(path: "file.txt", isFolder: false)
        let trash = SyncHistory.ChoiceKey(path: "trash.txt", isFolder: false)
        try await history.save([:], for: pair, observed: .distantPast, choices: [key: .toRight, trash: .trash])

        let session = SyncSession(left: right.root, right: left.root, canSynchronize: true, fileSystems: systems, historyPair: swapped)
        let actions = try await history.choices(for: swapped)
        #expect(actions == [key: .toLeft])
        session.savedActions = actions
        session.rows = [SyncRow(rel: "file.txt",
                                left: .init(url: rightFile, size: 1, date: date.addingTimeInterval(60)),
                                right: .init(url: leftFile, size: 1, date: date))]
        session.applyOptions()
        #expect(session.rows.first?.action == .toLeft)

        session.rows[0].historyChange = .conflict
        session.applyOptions()
        #expect(session.rows.first?.action == .skip)
        session.setAction(.toLeft, for: "file.txt")
        #expect(session.rows.first?.action == .toLeft)
        #expect(session.actionChanges.isEmpty)
    }
}
