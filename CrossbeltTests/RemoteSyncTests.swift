import Foundation
import Testing
@testable import Crossbelt

struct RemoteSyncTests {
    @Test @MainActor func compareAndSynchronizeCopiesInBothDirectionsAndCreatesMissingFolders() async throws {
        let left = MemoryProvider("sync-left")
        let right = MemoryProvider("sync-right")
        let systems = FileSystems(additional: [left, right])
        let oldDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = oldDate.addingTimeInterval(60)
        let newest = newer.addingTimeInterval(60)
        await left.seed("Projects")
        await left.seed("Projects/Review")
        let report = await left.seed("Projects/Review/report.txt", data: Data([1]), modified: newer)
        let incoming = await right.seed("incoming.txt", data: Data([2]), modified: newer)
        await left.seed("update.txt", data: Data([3, 4]), modified: newer)
        let toReplace = await right.seed("update.txt", data: Data([3]), modified: oldDate)
        await left.seed("same-size.txt", data: Data([5]), modified: newer)
        let sameSize = await right.seed("same-size.txt", data: Data([6]), modified: oldDate)

        let app = AppModel(fileSystems: systems)
        app.dual = true
        app.groups[0].current.navigate(to: left.root)
        app.groups[1].current.navigate(to: right.root)
        app.compareFolders()
        let session = try #require(app.sync)
        #expect(session.canSynchronize)
        #expect(!session.canTrashOrphans)
        await app.loadComparison(session, scope: session.scope)
        #expect(session.error == nil)
        #expect(await left.exportCount == 0)
        #expect(await right.exportCount == 0)
        #expect(Set(session.reviewedCopies().map(\.source)) == [report, incoming, left.root.appending(path: "update.txt")])
        #expect(session.rows.first { $0.rel == "same-size.txt" }?.action == .skip)
        session.setAction(.toRight, for: "same-size.txt")

        app.runSync(session)
        let job = try #require(app.transfers.jobs.first)
        try #require(try await waitForPane { job.isFinished })
        #expect(job.doneCount == 4)
        #expect(job.failedFiles.isEmpty)
        let copiedReport = right.root.appending(path: "Projects/Review/report.txt", directoryHint: .notDirectory)
        #expect(await right.contents(copiedReport) == Data([1]))
        #expect(await left.contents(left.root.appending(path: "incoming.txt")) == Data([2]))
        #expect(await right.contents(toReplace) == Data([3, 4]))
        #expect(await right.contents(sameSize) == Data([5]))

        // Object storage assigns a new modification time on upload.
        await right.seed("Projects/Review/report.txt", data: Data([1]), modified: newest)
        await left.seed("incoming.txt", data: Data([2]), modified: newest)
        await right.seed("update.txt", data: Data([3, 4]), modified: newest)
        await right.seed("same-size.txt", data: Data([5]), modified: newest)
        app.compareFolders()
        let next = try #require(app.sync)
        await app.loadComparison(next, scope: next.scope)
        #expect(next.rows.count == 4)
        #expect(next.reviewedCopies().isEmpty)
    }

    @Test(arguments: [false, true])
    func reviewedCopyLeavesNewOrChangedDestinationInPlace(replacing: Bool) async throws {
        let left = MemoryProvider("sync-conflict-left")
        let right = MemoryProvider("sync-conflict-right")
        let systems = FileSystems(additional: [left, right])
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let source = await left.seed("report.txt", data: Data([1, 2]), modified: date)
        let destination = right.root.appending(path: "report.txt", directoryHint: .notDirectory)
        if replacing { await right.seed("report.txt", data: Data([3]), modified: date) }
        let plan = ReviewedFileCopy(source: source, sourceMetadata: .init(size: 2, modified: date, providerVersion: nil),
                                    destination: destination, destinationRoot: right.root,
                                    destinationMetadata: replacing ? .init(size: 1, modified: date, providerVersion: nil) : nil)
        await right.seed("report.txt", data: Data([4]), modified: date.addingTimeInterval(60))

        let control = TransferControl()
        let engine = TransferEngine(fileSystems: systems, move: false, control: control) { _ in
            Issue.record("A reviewed copy must not ask for a different action.")
            return ConflictAnswer(choice: .stop, applyToAll: false)
        }
        let errors = await engine.run(items: [(src: source, dstDir: right.root)], reviewedCopies: [source: plan])
        #expect(errors.count == 1)
        #expect(control.snapshot.files.first?.state == .failed)
        #expect(control.snapshot.files.first?.failureCanRetry == false)
        #expect(await right.contents(destination) == Data([4]))
    }

    @Test func changedSourceKeepsTheDestinationTreeUntouched() async throws {
        let left = MemoryProvider("sync-source-changed")
        let right = MemoryProvider("sync-new-tree")
        let systems = FileSystems(additional: [left, right])
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        await left.seed("Projects")
        let source = await left.seed("Projects/report.txt", data: Data([1, 2]), modified: date)
        let plan = ReviewedFileCopy(source: source, sourceMetadata: .init(size: 2, modified: date, providerVersion: nil),
                                    destination: right.root.appending(path: "Projects/report.txt", directoryHint: .notDirectory),
                                    destinationRoot: right.root, destinationMetadata: nil)
        await left.seed("Projects/report.txt", data: Data([3]), modified: date)
        await #expect(throws: ReviewedCopyConflict.self) { try await systems.transferReviewedCopy(plan) }
        let root = try await systems.list(right.root, hidden: true)
        #expect(root?.items.isEmpty == true)
        #expect(await left.exportCount == 0)
    }
}
