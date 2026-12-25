import Foundation
import Testing
@testable import Crossbelt

private struct HistoryFiles {
    let active: URL
    let undone: URL
    let blocked: URL
    let names = ["first", "second", "third"]

    init(in root: URL) throws {
        active = root.appending(path: "active", directoryHint: .isDirectory)
        undone = root.appending(path: "undone", directoryHint: .isDirectory)
        blocked = root.appending(path: "blocked")
        for folder in [active, undone] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        for name in names { try Data([1, 2, 3]).write(to: active.appending(path: name)) }
    }

    func work(failingWhileUndoing: Bool) -> FileUndoWork {
        FileUndoWork(operations: names.map { name in
            let current = active.appending(path: name)
            let parked = undone.appending(path: name)
            let fm = FileManager.default
            func move(_ source: URL, to destination: URL, undoing: Bool) -> String? {
                if name == "second", undoing == failingWhileUndoing, fm.fileExists(atPath: blocked.path) {
                    return "File is blocked."
                }
                do {
                    try fm.moveItem(at: source, to: destination)
                    return nil
                } catch { return error.localizedDescription }
            }
            return FileUndoWork.Operation(describe: { FileErrorItem($0 ? current : parked) },
                                          undo: { move(current, to: parked, undoing: true) },
                                          redo: { move(parked, to: current, undoing: false) })
        })
    }

    var activeNames: [String] {
        get throws { try FileManager.default.contentsOfDirectory(atPath: active.path).sorted() }
    }

    func blockSecond() throws { try Data().write(to: blocked) }
    func unblockSecond() throws { try FileManager.default.removeItem(at: blocked) }
}

@Test @MainActor func retryContinuesUndoAtTheFailedFile() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = try HistoryFiles(in: root)
    try files.blockSecond()
    let app = AppModel()
    app.pushUndo("Transfer", retryOnFailure: true, work: files.work(failingWhileUndoing: true))

    app.performHistoryStep(undoing: true)
    let prompted = try await waitForPane { app.undoFailure != nil }
    try #require(prompted)
    let failure = try #require(app.undoFailure)
    #expect(failure.undoing)
    #expect(failure.completed == 1)
    #expect(failure.total == 3)
    #expect(failure.item?.url == files.active.appending(path: "second"))
    #expect(failure.item?.iconURL == failure.item?.url)
    #expect(failure.item?.size == 3)
    #expect(failure.item?.modified != nil)
    #expect(try files.activeNames == ["first", "second"])

    app.resolveUndoFailure(failure.id, choice: .retry)
    let failedAgain = try await waitForPane { app.undoFailure?.id != failure.id }
    try #require(failedAgain)
    let repeated = try #require(app.undoFailure)
    #expect(repeated.attemptID == failure.attemptID)
    #expect(repeated.completed == 1)

    try files.unblockSecond()
    app.resolveUndoFailure(repeated.id, choice: .retry)
    let finished = try await waitForPane { app.undoFailure == nil && app.redoTitle == "Redo Transfer" }
    try #require(finished)
    #expect(try files.activeNames.isEmpty)
    #expect(app.undoSteps.isEmpty)
    #expect(app.redoSteps.last?.work.actions.count == 3)
}

@Test @MainActor func skippingDuringRedoLeavesOnlyAppliedFilesInUndoHistory() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = try HistoryFiles(in: root)
    try files.blockSecond()
    let app = AppModel()
    app.pushUndo("Transfer", retryOnFailure: true, work: files.work(failingWhileUndoing: false))

    app.performHistoryStep(undoing: true)
    let undone = try await waitForPane { app.redoTitle == "Redo Transfer" }
    try #require(undone)
    app.performHistoryStep(undoing: false)
    let prompted = try await waitForPane { app.undoFailure != nil }
    try #require(prompted)
    let failure = try #require(app.undoFailure)
    #expect(!failure.undoing)
    #expect(failure.completed == 1)
    #expect(try files.activeNames == ["first"])

    app.resolveUndoFailure(failure.id, choice: .skip)
    let redone = try await waitForPane { app.undoFailure == nil && app.undoTitle == "Undo Transfer" }
    try #require(redone)
    #expect(try files.activeNames == ["first", "third"])
    #expect(FileManager.default.fileExists(atPath: files.undone.appending(path: "second").path))
    #expect(app.redoSteps.isEmpty)
    #expect(app.undoSteps.last?.work.actions.count == 2)

    app.performHistoryStep(undoing: true)
    let undoneAgain = try await waitForPane { app.redoTitle == "Redo Transfer" }
    try #require(undoneAgain)
    #expect(try files.activeNames.isEmpty)
}

@Test @MainActor func stoppingUndoKeepsCompletedAndPendingFilesInTheirRespectiveHistory() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = try HistoryFiles(in: root)
    try files.blockSecond()
    let app = AppModel()
    app.pushUndo("Transfer", retryOnFailure: true, work: files.work(failingWhileUndoing: true))

    app.performHistoryStep(undoing: true)
    let prompted = try await waitForPane { app.undoFailure != nil }
    try #require(prompted)
    let failure = try #require(app.undoFailure)
    app.resolveUndoFailure(failure.id, choice: .stop)
    #expect(app.undoFailure == nil)
    #expect(try files.activeNames == ["first", "second"])
    #expect(app.undoSteps.last?.work.actions.count == 2)
    #expect(app.redoSteps.last?.work.actions.count == 1)

    app.performHistoryStep(undoing: false)
    let redone = try await waitForPane { app.undoSteps.count == 2 }
    try #require(redone)
    #expect(try files.activeNames == files.names.sorted())
}

@Test(arguments: [false, true])
func undoOfFolderCreationOnAVolumeWithoutTrashOnlyRemovesAnEmptyFolder(hasContents: Bool) throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let folder = root.appending(path: "New Folder", directoryHint: .isDirectory)
    let child = folder.appending(path: "document")
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    let work = AppModel.createdSteps(folder, trash: { _ in throw CocoaError(.featureUnsupported) })
    if hasContents {
        try Data([42]).write(to: child)
        #expect(work.perform(undoing: true)?.contains("contains files") == true)
        #expect(try Data(contentsOf: child) == Data([42]))
    } else {
        try #require(work.perform(undoing: true) == nil)
        #expect(!fm.fileExists(atPath: folder.path))
        try #require(work.perform(undoing: false) == nil)
        #expect(try fm.contentsOfDirectory(atPath: folder.path).isEmpty)
        try #require(work.perform(undoing: true) == nil)
        #expect(!fm.fileExists(atPath: folder.path))
    }
}

@Test @MainActor func undoOfCopyIdentifiesTheDestinationAndLeavesAnUnverifiedFileInPlace() async throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let source = root.appending(path: "source")
    let destination = root.appending(path: "destination")
    let contents = Data([1, 2])
    let replacement = Data([3, 4, 5])
    try contents.write(to: source)
    try fm.copyItem(at: source, to: destination)
    let identity = try #require(FileObjectIdentity(at: destination))
    let app = AppModel()
    app.recordTransferUndo(move: false, records: [
        TransferRecord(src: source, dst: destination, moved: false, backup: nil,
                       sourceIdentity: FileObjectIdentity(at: source), destinationIdentity: identity)
    ])
    try fm.moveItem(at: destination, to: root.appending(path: "previous copy"))
    try replacement.write(to: destination)

    app.performHistoryStep(undoing: true)
    let prompted = try await waitForPane { app.undoFailure != nil }
    try #require(prompted)
    let failure = try #require(app.undoFailure)
    #expect(failure.item?.url == destination)
    #expect(failure.item?.iconURL == nil)
    #expect(failure.message.contains("The copy"))
    #expect(!failure.message.contains(destination.path))
    #expect(try Data(contentsOf: destination) == replacement)
    #expect(try Data(contentsOf: source) == contents)
    app.resolveUndoFailure(failure.id, choice: .skip)
    let skipped = try await waitForPane { app.undoFailure == nil }
    try #require(skipped)
    #expect(app.redoSteps.isEmpty)
}
