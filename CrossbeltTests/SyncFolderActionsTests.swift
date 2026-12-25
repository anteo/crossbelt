import Foundation
import Testing
@testable import Crossbelt

struct SyncFolderActionsTests {
    @Test func planTotalsUseTheSourceSizeAndExcludeSkippedAndUnreadableRows() {
        let url = URL(fileURLWithPath: "/file")
        let small = FolderAnalysis.Entry(url: url, size: 15, date: .distantPast)
        let large = FolderAnalysis.Entry(url: url, size: 220, date: .distantPast)
        let warning = DirectoryWalkError(directory: url, relativePath: "Unreadable", reason: "Permission denied")
        let plan = SyncPlanSummary([
            SyncRow(rel: "replacement", left: large, right: small, action: .toRight),
            SyncRow(rel: "addition", left: small, right: nil, action: .toRight),
            SyncRow(rel: "incoming", left: nil, right: small, action: .toLeft),
            SyncRow(rel: "removed", left: nil, right: large, action: .trash),
            SyncRow(rel: "skipped", left: large, right: nil),
            SyncRow(rel: "Unreadable", left: nil, right: nil, rightReadError: warning)
        ])
        #expect(plan.toRight.count == 2)
        #expect(plan.toRight.bytes == 235)
        #expect(plan.toLeft.bytes == 15)
        #expect(plan.trash.bytes == 220)
        #expect(plan.skipped == 1)
        #expect(plan.unreadable == 1)
    }

    @Test @MainActor func skippingALocalFolderAlsoSkipsPlannedTrash() async throws {
        let temporary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let left = temporary.appending(path: "Left", directoryHint: .isDirectory)
        let right = temporary.appending(path: "Right", directoryHint: .isDirectory)
        let leftProjects = left.appending(path: "Projects", directoryHint: .isDirectory)
        let rightProjects = right.appending(path: "Projects", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try FileManager.default.createDirectory(at: leftProjects, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rightProjects, withIntermediateDirectories: true)
        try Data([1]).write(to: leftProjects.appending(path: "new.txt"))
        try Data([2]).write(to: rightProjects.appending(path: "orphan.txt"))
        try Data([3]).write(to: left.appending(path: "readme.txt"))

        let systems = FileSystems()
        let session = SyncSession(left: left, right: right, canSynchronize: true, fileSystems: systems)
        let comparison = try await FolderAnalysis.compare(left, right, scope: session.scope, using: systems)
        session.rows = comparison.rows
        #expect(comparison.leftFolders == ["Projects"])
        #expect(comparison.rightFolders == ["Projects"])
        session.direction = .leftToRight
        session.trashOrphans = true
        session.applyOptions()
        #expect(session.count(.trash) == 1)
        #expect(session.count(.toRight) == 2)

        session.setFolderAction(.skip, for: "Projects")
        #expect(session.count(.trash) == 0)
        #expect(session.rows.filter { $0.action == .toRight }.map(\.rel) == ["readme.txt"])
        let plan = SyncPlanSummary(session.rows)
        #expect(plan.toRight.bytes == 1)
        #expect(plan.trash.bytes == 0)
        #expect(plan.skipped == 2)
    }

    @Test @MainActor func foldersGroupDifferencesAndCollapseOnlyTheirOwnBranch() async throws {
        let left = MemoryProvider("sync-tree-left")
        let right = MemoryProvider("sync-tree-right")
        let systems = FileSystems(additional: [left, right])
        await left.seed("Projects")
        await right.seed("Projects")
        await left.seed("Projects/Review")
        await left.seed("Projects/Review/report.txt", data: Data([1]))
        await left.seed("ProjectsDraft")
        await left.seed("ProjectsDraft/notes.txt", data: Data([2]))
        await right.seed("readme.txt", data: Data([3]))

        let session = SyncSession(left: left.root, right: right.root, canSynchronize: true, fileSystems: systems)
        let comparison = try await FolderAnalysis.compare(left.root, right.root, scope: session.scope, using: systems)
        session.rows = comparison.rows
        session.leftFolders = comparison.leftFolders
        session.rightFolders = comparison.rightFolders
        session.applyOptions()

        let expanded = SyncTree(session: session, collapsed: []).items
        #expect(expanded.map(\.id) == [
            .folder("Projects"), .folder("Projects/Review"), .file("Projects/Review/report.txt"),
            .folder("ProjectsDraft"), .file("ProjectsDraft/notes.txt"), .file("readme.txt")
        ])
        #expect(expanded.map(\.depth) == [0, 1, 2, 0, 1, 0])
        let first = try #require(expanded.first)
        guard case let .folder(projects) = first.contents else {
            Issue.record("Expected a folder row.")
            return
        }
        #expect(projects.existsOnLeft)
        #expect(projects.existsOnRight)
        #expect(projects.selectedAction == .toRight)
        let collapsed = SyncTree(session: session, collapsed: ["Projects"]).items
        #expect(collapsed.map(\.id) == [.folder("Projects"), .folder("ProjectsDraft"),
                                        .file("ProjectsDraft/notes.txt"), .file("readme.txt")])

        session.scope.includesSubfolders = false
        let shallow = try await FolderAnalysis.compare(left.root, right.root, scope: session.scope, using: systems)
        session.rows = shallow.rows
        #expect(SyncTree(session: session, collapsed: []).items.map(\.id) == [.file("readme.txt")])
    }

    @Test @MainActor func folderRulesSurviveRescanAndSendOnlyReviewedFilesToTransfers() async throws {
        let left = MemoryProvider("sync-folder-action-left")
        let right = MemoryProvider("sync-folder-action-right")
        let systems = FileSystems(additional: [left, right])
        await left.seed("Projects")
        await right.seed("Projects")
        await left.seed("Projects/Review")
        await right.seed("Projects/Review")
        let report = await left.seed("Projects/Review/report.txt", data: Data([1]))
        let incoming = await right.seed("Projects/Review/incoming.txt", data: Data([2]))
        let notes = await left.seed("Projects/notes.txt", data: Data([3]))
        await left.seed("Projects/.hidden.txt", data: Data([4]))
        await left.seed("ProjectsDraft")
        let draft = await left.seed("ProjectsDraft/draft.txt", data: Data([5]))

        let app = AppModel(fileSystems: systems)
        app.dual = true
        app.groups[0].current.navigate(to: left.root)
        app.groups[1].current.navigate(to: right.root)
        app.compareFolders()
        let session = try #require(app.sync)
        await app.loadComparison(session, scope: session.scope)
        #expect(session.error == nil)
        #expect(Set(session.reviewedCopies().map(\.source)) == [report, incoming, notes, draft])

        session.setFolderAction(.toRight, for: "Projects")
        #expect(Set(session.reviewedCopies().map(\.source)) == [report, notes, draft])
        session.setFolderAction(.skip, for: "Projects")
        #expect(session.reviewedCopies().map(\.source) == [draft])
        session.setFolderAction(.toLeft, for: "Projects/Review")
        #expect(Set(session.reviewedCopies().map(\.source)) == [incoming, draft])
        session.setAction(.toRight, for: "Projects/Review/report.txt")
        #expect(Set(session.reviewedCopies().map(\.source)) == [incoming, report, draft])
        session.setFolderAction(.skip, for: "Projects")
        #expect(session.reviewedCopies().map(\.source) == [draft])

        session.scope.includesHidden = true
        await app.loadComparison(session, scope: session.scope)
        #expect(session.rows.first { $0.rel == "Projects/.hidden.txt" }?.action == .skip)
        session.direction = .leftToRight
        session.applyOptions()
        #expect(session.reviewedCopies().map(\.source) == [draft])
        session.setAction(.toRight, for: "Projects/Review/report.txt")
        #expect(Set(session.reviewedCopies().map(\.source)) == [report, draft])

        app.runSync(session)
        let job = try #require(app.transfers.jobs.first)
        try #require(try await waitForPane { job.isFinished })
        #expect(job.doneCount == 2)
        #expect(job.failedFiles.isEmpty)
        #expect(await right.contents(right.root.appending(path: "Projects/Review/report.txt")) == Data([1]))
        #expect(await right.contents(right.root.appending(path: "ProjectsDraft/draft.txt")) == Data([5]))
        #expect(await right.contents(right.root.appending(path: "Projects/notes.txt")) == nil)
        #expect(await left.contents(left.root.appending(path: "Projects/Review/incoming.txt")) == nil)
    }
}
