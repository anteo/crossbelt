import Foundation
import Testing
@testable import Crossbelt

@MainActor
struct TransferProgressTests {
    @Test func overallProgressAveragesAllRunningJobsRegardlessOfTheirDisplayedDetails() throws {
        let manager = TransferManager(fileSystems: FileSystems())
        let copy = TransferJob(title: "Copy")
        copy.fraction = 0.25
        copy.doneBytes = 250
        copy.totalBytes = 1000
        let update = TransferJob(title: "Update")
        update.stageProgress = TransferStageProgress(title: "Rewriting", fraction: 0.75)
        let finished = TransferJob(title: "Finished")
        finished.fraction = 1
        finished.isFinished = true
        manager.jobs = [copy, update, finished]

        #expect(manager.overallProgress == 0.5)
        update.stageProgress = TransferStageProgress(title: "Another title", fraction: 0.75)
        copy.totalBytes = 1_000_000
        #expect(manager.overallProgress == 0.5)
        update.stageProgress = TransferStageProgress(title: "Verifying", fraction: nil)
        #expect(manager.overallProgress == nil)
        update.isFinished = true
        #expect(manager.overallProgress == 0.25)
    }

    @Test func aStageContributesOnlyItsShareOfAMultipleItemOperation() {
        let copy = TransferJob(title: "Copy")
        let folder = URL(filePath: "/tmp/target", directoryHint: .isDirectory)
        let first = URL(filePath: "/tmp/one.txt")
        let second = URL(filePath: "/tmp/two.txt")
        copy.items = [(first, folder), (second, folder)]
        copy.files = [
            TransferFile(id: 0, source: first, size: 10, done: 10, state: .done),
            TransferFile(id: 1, source: second, size: 50, state: .active),
        ]
        let stage = TransferStageProgress(title: "Rewriting", fraction: 0.5)
        copy.stageProgress = stage

        let deletion = TransferJob(title: "Delete", operationItemCount: 2)
        deletion.fraction = 0.5
        deletion.stageProgress = stage
        #expect(copy.overallFraction == 0.75)
        #expect(deletion.overallFraction == 0.75)

        copy.files[0].state = .waiting
        let batch = TransferStageProgress(title: "Rewriting", fraction: 0.5, itemCount: 2)
        copy.stageProgress = batch
        deletion.fraction = 0
        deletion.stageProgress = batch
        #expect(copy.overallFraction == 0.5)
        #expect(deletion.overallFraction == 0.5)
    }
}
