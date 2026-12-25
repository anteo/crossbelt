import Foundation
import Testing
@testable import Crossbelt

@Test func serviceStorageRequiresAFixedInternalVolume() {
    #expect(LocalFileWorkspace.supportsWorkspace(local: true, builtIn: true, removable: false, ejectable: false))
    #expect(!LocalFileWorkspace.supportsWorkspace(local: false, builtIn: false, removable: false, ejectable: false))
    #expect(!LocalFileWorkspace.supportsWorkspace(local: true, builtIn: false, removable: false, ejectable: false))
    #expect(!LocalFileWorkspace.supportsWorkspace(local: true, builtIn: true, removable: true, ejectable: false))
    #expect(!LocalFileWorkspace.supportsWorkspace(local: true, builtIn: true, removable: false, ejectable: true))
    #expect(!LocalFileWorkspace.supportsWorkspace(local: true, builtIn: nil, removable: false, ejectable: false))
}

private func abandonWorkspace(at root: URL, prepare: (LocalFileWorkspace.Operation) throws -> Void) throws {
    let workspace = LocalFileWorkspace(root: root)
    let operation = try workspace.begin()
    defer { operation.end() }
    try prepare(operation)
    // Drop the session lock without orderly shutdown, as if the process exited.
}

@Test func interruptedReplacementRestoresTheOriginal() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let storage = root.appending(path: "service")
    let destination = root.appending(path: "document")
    try Data([1]).write(to: destination)

    try abandonWorkspace(at: storage) { operation in
        let backup = try operation.temporary(near: destination)
        let staged = try operation.temporary(near: destination)
        #expect(backup.path.hasPrefix(storage.resolvingSymlinksInPath().path + "/"))
        try Data([2]).write(to: staged)
        try operation.move(destination, to: backup)
    }

    #expect(LocalFileWorkspace(root: storage).recoverPreviousSessions().isEmpty)
    #expect(try Data(contentsOf: destination) == Data([1]))
    #expect(try FileManager.default.contentsOfDirectory(atPath: storage.path).isEmpty)
}

@Test func aPublishedReplacementSurvivesAStopBeforeTheJournalIsCleared() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let storage = root.appending(path: "service")
    let destination = root.appending(path: "document")
    try Data([1]).write(to: destination)

    try abandonWorkspace(at: storage) { operation in
        let backup = try operation.temporary(near: destination)
        let staged = try operation.temporary(near: destination)
        try Data([2]).write(to: staged)
        try operation.move(destination, to: backup)
        try operation.move(staged, to: destination, completesOperation: true)
    }

    #expect(LocalFileWorkspace(root: storage).recoverPreviousSessions().isEmpty)
    #expect(try Data(contentsOf: destination) == Data([2]))
    #expect(try FileManager.default.contentsOfDirectory(atPath: storage.path).isEmpty)
}

@Test func recoveryPreservesAnOriginalWhenAnotherFileOccupiesItsPath() throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let storage = root.appending(path: "service")
    let destination = root.appending(path: "document")
    try Data([1]).write(to: destination)
    var parked: URL?

    try abandonWorkspace(at: storage) { operation in
        let backup = try operation.temporary(near: destination)
        parked = backup
        try operation.move(destination, to: backup)
        try Data([2]).write(to: destination)
    }

    let backup = try #require(parked)
    let issues = LocalFileWorkspace(root: storage).recoverPreviousSessions()
    #expect(issues.contains { $0.contains(backup.path) })
    #expect(try Data(contentsOf: destination) == Data([2]))
    #expect(try Data(contentsOf: backup) == Data([1]))

    try fm.removeItem(at: destination)
    #expect(LocalFileWorkspace(root: storage).recoverPreviousSessions().isEmpty)
    #expect(try Data(contentsOf: destination) == Data([1]))
    #expect(!fm.fileExists(atPath: backup.path))
}

@Test func aNewInstanceSkipsAllActiveSessionsAndCleansAbandonedFiles() throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let storage = root.appending(path: "service")
    let target = root.appending(path: "document")
    let instances = (0..<3).map { _ in LocalFileWorkspace(root: storage) }
    let activeFiles = try instances.map { workspace in
        let operation = try workspace.begin()
        defer { operation.end() }
        let staged = try operation.temporary(near: target)
        try Data([1]).write(to: staged)
        return staged
    }
    var abandoned: URL?
    try abandonWorkspace(at: storage) { operation in
        let staged = try operation.temporary(near: target)
        try Data([2]).write(to: staged)
        abandoned = staged
    }

    let fourth = LocalFileWorkspace(root: storage)
    #expect(fourth.recoverPreviousSessions().isEmpty)
    let discarded = try #require(abandoned)
    #expect(!fm.fileExists(atPath: discarded.path))
    for (instance, file) in zip(instances, activeFiles) {
        #expect(try Data(contentsOf: file) == Data([1]))
        instance.finishSession()
        #expect(!fm.fileExists(atPath: file.path))
    }
}

@Test func interruptedPermanentDeletionRestoresAnItemThatHasNotBeenRemoved() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let storage = root.appending(path: "service")
    let destination = root.appending(path: "document")
    try Data([1]).write(to: destination)

    try abandonWorkspace(at: storage) { operation in
        let staged = try operation.temporary(near: destination)
        try operation.move(destination, to: staged, completesWhenRemoved: true)
    }

    #expect(LocalFileWorkspace(root: storage).recoverPreviousSessions().isEmpty)
    #expect(try Data(contentsOf: destination) == Data([1]))
}

@Test func anUnreadableJournalKeepsTheEntireAbandonedSession() throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let storage = root.appending(path: "service")
    let destination = root.appending(path: "document")
    try Data([1]).write(to: destination)
    var parked: URL?

    try abandonWorkspace(at: storage) { operation in
        let backup = try operation.temporary(near: destination)
        parked = backup
        try operation.move(destination, to: backup)
    }

    let sessions = try fm.contentsOfDirectory(at: storage, includingPropertiesForKeys: nil)
    let session = try #require(sessions.first)
    try Data([0]).write(to: session.appending(path: "journal.json"))
    let cleanup = LocalFileWorkspace(root: storage).recoverPreviousSessions()
    #expect(!cleanup.isEmpty)
    let backup = try #require(parked)
    #expect(try Data(contentsOf: backup) == Data([1]))
    #expect(!fm.fileExists(atPath: destination.path))
}

@Test func interruptedUndoKeepsTheReserveOfTheEarlierReplacement() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let storage = root.appending(path: "service")
    let destination = root.appending(path: "document")
    try Data([1]).write(to: destination)

    let (backup, stagedUndo) = try {
        let workspace = LocalFileWorkspace(root: storage)
        let replace = try workspace.begin()
        defer { replace.end() }
        let backup = try replace.temporary(near: destination)
        let stagedReplacement = try replace.temporary(near: destination)
        try Data([2]).write(to: stagedReplacement)
        try replace.move(destination, to: backup)
        try replace.move(stagedReplacement, to: destination, completesOperation: true)
        try replace.commit()

        let undo = try workspace.begin()
        defer { undo.end() }
        let stagedUndo = try undo.temporary(near: destination)
        try undo.move(destination, to: stagedUndo)
        return (backup, stagedUndo)
    }()
    try Data([3]).write(to: destination)

    #expect(!LocalFileWorkspace(root: storage).recoverPreviousSessions().isEmpty)
    #expect(try Data(contentsOf: destination) == Data([3]))
    #expect(try Data(contentsOf: backup) == Data([1]))
    #expect(try Data(contentsOf: stagedUndo) == Data([2]))
}

@Test(arguments: [false, true])
func recoveryPreservesEditsToAnUncommittedPublishedCopy(directory: Bool) throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let storage = root.appending(path: "service")
    let source = root.appending(path: "source")
    let destination = root.appending(path: "destination")
    if directory { try fm.createDirectory(at: source, withIntermediateDirectories: false) }
    let input = directory ? source.appending(path: "document") : source
    try Data([1]).write(to: input)
    var parked: URL?

    try abandonWorkspace(at: storage) { operation in
        let retired = try operation.temporary(near: source)
        parked = retired
        let staged = try operation.temporary(near: destination)
        try fm.copyItem(at: source, to: staged)
        let copy = try LocalFileTreeVersion(at: staged)
        try operation.move(source, to: retired)
        try operation.move(staged, to: destination, rollbackVersion: copy)
    }

    if directory {
        try Data([2]).write(to: destination.appending(path: "added after the crash"))
    } else {
        let originalDate = try #require(fm.attributesOfItem(atPath: destination.path)[.modificationDate] as? Date)
        try Data([2]).write(to: destination)
        try fm.setAttributes([.modificationDate: originalDate], ofItemAtPath: destination.path)
    }

    #expect(!LocalFileWorkspace(root: storage).recoverPreviousSessions().isEmpty)
    let retired = try #require(parked)
    let preserved = directory ? retired.appending(path: "document") : retired
    let changed = directory ? destination.appending(path: "added after the crash") : destination
    #expect(try Data(contentsOf: preserved) == Data([1]))
    #expect(try Data(contentsOf: changed) == Data([2]))
}

@Test func recoveryRollsBackAnUnchangedUncommittedPublishedCopy() throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let storage = root.appending(path: "service")
    let source = root.appending(path: "source")
    let destination = root.appending(path: "destination")
    try Data([1]).write(to: source)

    try abandonWorkspace(at: storage) { operation in
        let retired = try operation.temporary(near: source)
        let staged = try operation.temporary(near: destination)
        try fm.copyItem(at: source, to: staged)
        let copy = try LocalFileTreeVersion(at: staged)
        try operation.move(source, to: retired)
        try operation.move(staged, to: destination, rollbackVersion: copy)
    }

    #expect(LocalFileWorkspace(root: storage).recoverPreviousSessions().isEmpty)
    #expect(try Data(contentsOf: source) == Data([1]))
    #expect(!fm.fileExists(atPath: destination.path))
    #expect(try fm.contentsOfDirectory(atPath: storage.path).isEmpty)
}
