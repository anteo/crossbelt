import Darwin
import Foundation
import Testing
@testable import Crossbelt

private let archiveBackend = LibarchiveBackend()

enum ArchiveFixtureFormat: String, CaseIterable {
    case zip, tar, gzip, bzip2, xz, sevenZip, rar

    var writable: Bool { self != .sevenZip && self != .rar }

    var fileName: String {
        switch self {
        case .zip: "sample.zip"
        case .tar: "sample.tar"
        case .gzip: "sample.tar.gz"
        case .bzip2: "sample.tar.bz2"
        case .xz: "sample.tar.xz"
        case .sevenZip: "sample.7z"
        case .rar: "sample.rar"
        }
    }

    var formatArguments: [String] {
        switch self {
        case .zip: ["--format", "zip"]
        case .tar: []
        case .gzip: ["-z"]
        case .bzip2: ["-j"]
        case .xz: ["-J"]
        case .sevenZip: ["--format", "7zip"]
        case .rar: []
        }
    }
}

private func archiveFixture(_ format: ArchiveFixtureFormat, in directory: URL) throws -> URL {
    let archive = directory.appending(path: format.fileName)
    if format == .rar {
        // libarchive v3.8.11, libarchive/test/test_read_format_rar5_stored.rar.uu (BSD).
        let contents = try #require(Data(base64Encoded: "UmFyIRoHAQAzkrXlCgEFBgAFAQGAgAA4MAZjLAIDC50ABJ0ApIMCtEOglYAAAQ5oZWxsb3dvcmxkLnR4dAoDE34Oq1tW6Q4aaGVsbG8gbGliYXJjaGl2ZSB0ZXN0IHN1aXRlIQodd1ZRAwUEAA=="))
        try contents.write(to: archive)
        return archive
    }
    let input = directory.appending(path: "input", directoryHint: .isDirectory)
    let folder = input.appending(path: "Папка", directoryHint: .isDirectory)
    let fm = FileManager.default
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("examined".utf8).write(to: folder.appending(path: "one #.txt"))
    try Data("second".utf8).write(to: folder.appending(path: "two.txt"))
    try Data([1]).write(to: folder.appending(path: ".hidden"))
    try makeArchive(archive, from: input, options: format.formatArguments, entries: ["Папка/one #.txt", "Папка/two.txt", "Папка/.hidden"])
    return archive
}

private func makeArchive(_ archive: URL, from input: URL, options: [String] = [], entries: [String]) throws {
    let tar = Process()
    tar.executableURL = URL(filePath: "/usr/bin/tar")
    tar.arguments = options + ["--no-mac-metadata", "-cf", archive.path, "-C", input.path] + entries
    try tar.run()
    tar.waitUntilExit()
    try #require(tar.terminationStatus == 0)
}

private let fixturePassword = "Crossbelt integration fixture"
private let encryptedContents = Data("Protected content\n".utf8)

private func protectedZip(in directory: URL, encryption: String) throws -> URL {
    let input = directory.appending(path: "source", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: input, withIntermediateDirectories: false)
    try encryptedContents.write(to: input.appending(path: "protected.txt"))
    let archive = directory.appending(path: "protected.zip")
    try makeArchive(archive, from: input, options: [
        "--format", "zip", "--options", "zip:encryption=\(encryption)", "--passphrase", fixturePassword,
    ], entries: ["protected.txt"])
    return archive
}

private func touchArchiveMetadata(_ archive: URL) -> Int32 {
    archive.path.withCString { path in
        "changed metadata".withCString { value in
            setxattr(path, "com.crossbelt.archive-test", value, strlen(value), 0, 0)
        }
    }
}

struct ArchiveFileSystemTests {
    @Test func previewAndFileSystemUseTheSuppliedArchiveBackend() async throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let archive = temporary.appending(path: "sample.zip")
        try Data("original".utf8).write(to: archive)
        let backend = PlainFileArchiveBackend()
        let preview = try #require(ArchiveListing.list(archive, backend: backend))
        #expect(preview.entries.map(\.path) == ["folder", "folder/entry.txt"])

        let provider = try ArchiveFileSystem(archive: archive, backend: backend)
        let entry = FileReference(provider.root.appending(path: "folder/entry.txt"))
        let exported = temporary.appending(path: "exported.txt")
        let snapshot = try await provider.export(entry, to: exported, reportBytes: nil)
        #expect(try String(contentsOf: exported, encoding: .utf8) == "original")

        let edited = temporary.appending(path: "edited.txt")
        try Data("edited content".utf8).write(to: edited)
        _ = try await provider.replace(snapshot, contentsOf: edited, reportBytes: nil)
        #expect(try String(contentsOf: archive, encoding: .utf8) == "edited content")
        #expect(try await provider.item(entry).size == 14)
    }

    @Test(arguments: ["zipcrypt", "aes256"])
    @MainActor func protectedZipPromptsAgainThenCopiesAndRemembersThePassword(encryption: String) async throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let archive = try protectedZip(in: temporary, encryption: encryption)
        let original = try Data(contentsOf: archive)
        let provider = try ArchiveFileSystem(archive: archive, backend: archiveBackend)
        let systems = FileSystems(additional: [provider])
        let file = provider.root.appending(component: "protected.txt")
        let item = try await systems.item(at: file)
        #expect(systems.canOpen(item))
        #expect(!systems.allows(.write, at: provider.root))
        let transfers = TransferManager(fileSystems: systems)
        transfers.start(items: [(file, temporary)], move: false)
        defer { transfers.archivePasswords.cancel() }

        try #require(await waitForPane { transfers.archivePasswords.pending != nil })
        let first = try #require(transfers.archivePasswords.pending)
        #expect(!first.retry)
        transfers.archivePasswords.answer(first, password: "wrong test password")

        try #require(await waitForPane { transfers.archivePasswords.pending?.retry == true })
        let second = try #require(transfers.archivePasswords.pending)
        #expect(second.id != first.id)
        let destination = temporary.appending(path: "protected.txt")
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        transfers.archivePasswords.answer(second, password: fixturePassword)

        try #require(await waitForPane { transfers.jobs.first?.isFinished == true })
        #expect(transfers.jobs.first?.failedFiles.isEmpty == true)
        #expect(try Data(contentsOf: destination) == encryptedContents)
        let (opened, _) = try await systems.stageRemoteFile(item, in: .shared)
        #expect(try Data(contentsOf: opened.url) == encryptedContents)
        #expect(try Data(contentsOf: archive) == original)

        await provider.disconnect()
        do {
            _ = try await systems.stageRemoteFile(item, in: .shared)
            Issue.record("Opening after disconnect should require the password again.")
        } catch ArchiveFailure.passwordRequired {}
    }

    @Test(arguments: [false, true])
    @MainActor func cancellingAPasswordPromptLeavesNoDestination(cancelTransfer: Bool) async throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let archive = try protectedZip(in: temporary, encryption: "aes256")
        let provider = try ArchiveFileSystem(archive: archive, backend: archiveBackend)
        let systems = FileSystems(additional: [provider])
        let transfers = TransferManager(fileSystems: systems)
        let file = provider.root.appending(component: "protected.txt")
        transfers.start(items: [(file, temporary)], move: false)
        defer { transfers.archivePasswords.cancel() }

        try #require(await waitForPane { transfers.archivePasswords.pending != nil })
        let job = try #require(transfers.jobs.first)
        if cancelTransfer {
            transfers.cancel(job)
        } else {
            let prompt = try #require(transfers.archivePasswords.pending)
            transfers.archivePasswords.answer(prompt, password: nil)
        }
        try #require(await waitForPane { job.isFinished })
        #expect(job.wasCancelled)
        #expect(transfers.archivePasswords.pending == nil)
        #expect(!FileManager.default.fileExists(atPath: temporary.appending(path: "protected.txt").path))
    }

    @Test func archiveMetadataChangesDoNotInvalidateTheRemainingDeletionSnapshots() async throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let archive = try archiveFixture(.zip, in: temporary)
        let provider = try ArchiveFileSystem(archive: archive, backend: archiveBackend)
        let folder = provider.root.appending(component: "Папка", directoryHint: .isDirectory)
        let first = try await provider.snapshot(FileReference(folder.appending(component: "one #.txt")))
        let second = try await provider.snapshot(FileReference(folder.appending(component: "two.txt")))
        try await provider.delete(first)

        let before = try CopiedFileVersion.metadata(at: archive)
        try #require(touchArchiveMetadata(archive) == 0)
        let after = try CopiedFileVersion.metadata(at: archive)
        #expect(after.modified == before.modified)
        #expect(after.changed != before.changed)

        try await provider.delete(second)
        #expect(try archiveBackend.index(at: archive).children[["Папка"]]?.map(\.path) == [["Папка", ".hidden"]])
    }

    @Test func copyingIntoAnArchiveToleratesAnExtendedAttributeChangeDuringRewrite() async throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let archive = try archiveFixture(.zip, in: temporary)
        let provider = try ArchiveFileSystem(archive: archive, backend: archiveBackend)
        let systems = FileSystems(additional: [provider])
        let file = temporary.appending(path: "small.txt")
        try Data([1]).write(to: file)

        try await TransferStageProgress.$report.withValue({ phase in
            if phase?.fraction == 0 { #expect(touchArchiveMetadata(archive) == 0) }
        }) {
            try await systems.transfer(file, into: provider.root, move: false)
        }
        #expect(try archiveBackend.index(at: archive).entries[[file.lastPathComponent]]?.size == 1)
    }

    @Test(arguments: [ArchiveFixtureFormat.zip, .gzip], [2, 100])
    func addsAndDeletesFilesInOneOperation(format: ArchiveFixtureFormat, count: Int) async throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let archive = try archiveFixture(format, in: temporary)
        let provider = try ArchiveFileSystem(archive: archive, backend: archiveBackend)
        let systems = FileSystems(additional: [provider])
        let folder = provider.root.appending(component: "Папка", directoryHint: .isDirectory)
        let inputs = (1...count).map { temporary.appending(component: "item \($0) #.txt") }
        for input in inputs { try Data(input.lastPathComponent.utf8).write(to: input) }

        let engine = TransferEngine(fileSystems: systems, move: false, control: TransferControl()) { _ in
            ConflictAnswer(choice: .stop, applyToAll: false)
        }
        let errors = await engine.run(items: inputs.map { ($0, folder) })
        #expect(errors.isEmpty, "\(errors)")
        let added = try archiveBackend.index(at: archive)
        for input in inputs {
            let entry = added.entries[["Папка", input.lastPathComponent]]
            #expect(entry?.size == Int64(input.lastPathComponent.utf8.count))
        }

        // The confirmation dialog snapshots the entire selection before deleting any entry.
        var selected: [FileMutationItem] = []
        for input in inputs {
            selected.append(try await systems.snapshot(folder.appending(component: input.lastPathComponent), for: .delete))
        }
        let updates = ArchiveUpdates()
        try await TransferStageProgress.$report.withValue({ updates.append($0) }) {
            try await provider.delete(selected)
        }
        #expect(updates.values.filter { $0?.fraction == 0 }.count == 1)
        let remaining = try archiveBackend.index(at: archive)
        #expect(Set(remaining.children[["Папка"], default: []].compactMap { $0.path.last }) == ["one #.txt", "two.txt", ".hidden"])
    }

    @Test(arguments: [ConflictChoice.replace, .keepBoth, .skip, .stop])
    func resolvesConflictsBeforeApplyingAnArchiveBatch(choice: ConflictChoice) async throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let archive = try archiveFixture(.zip, in: temporary)
        let original = try Data(contentsOf: archive)
        let provider = try ArchiveFileSystem(archive: archive, backend: archiveBackend)
        let systems = FileSystems(additional: [provider])
        let folder = provider.root.appending(component: "Папка", directoryHint: .isDirectory)
        let first = temporary.appending(path: "new.txt")
        let second = temporary.appending(path: "two.txt")
        try Data("new".utf8).write(to: first)
        try Data("replacement".utf8).write(to: second)
        let control = TransferControl()
        let engine = TransferEngine(fileSystems: systems, move: true, control: control) { conflict in
            #expect(conflict.canReplace)
            #expect(FileManager.default.fileExists(atPath: first.path))
            #expect((try? Data(contentsOf: archive)) == original)
            return ConflictAnswer(choice: choice, applyToAll: false)
        }

        #expect(await engine.run(items: [(first, folder), (second, folder)]).isEmpty)
        if case .stop = choice {
            #expect(control.cancelled)
            #expect(try Data(contentsOf: archive) == original)
            #expect(FileManager.default.fileExists(atPath: first.path))
            #expect(FileManager.default.fileExists(atPath: second.path))
        } else {
            let entries = try archiveBackend.index(at: archive).entries
            #expect(entries[["Папка", "new.txt"]]?.size == 3)
            #expect(!FileManager.default.fileExists(atPath: first.path))
            switch choice {
            case .replace:
                #expect(entries[["Папка", "two.txt"]]?.size == 11)
                #expect(!FileManager.default.fileExists(atPath: second.path))
            case .keepBoth:
                #expect(entries[["Папка", "two.txt"]]?.size == 6)
                #expect(entries[["Папка", "two 2.txt"]]?.size == 11)
                #expect(!FileManager.default.fileExists(atPath: second.path))
            case .skip:
                #expect(entries[["Папка", "two.txt"]]?.size == 6)
                #expect(FileManager.default.fileExists(atPath: second.path))
            default: Issue.record("Unexpected choice")
            }
        }
    }

    @Test func cancellingTheArchiveRewriteLeavesItsOriginalContents() async throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let archive = try archiveFixture(.zip, in: temporary)
        let original = try Data(contentsOf: archive)
        let provider = try ArchiveFileSystem(archive: archive, backend: archiveBackend)
        let systems = FileSystems(additional: [provider])
        let folder = temporary.appending(path: "Folder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data([1]).write(to: folder.appending(path: "file"))
        let batch = try await systems.beginWriteBatch(at: provider.root)
        try await systems.transfer(folder, into: provider.root, move: false, writeBatch: batch)
        #expect(try Data(contentsOf: archive) == original)

        let task = Task {
            try await TransferStageProgress.$report.withValue({ stage in
                if let fraction = stage?.fraction, fraction > 0 {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }) {
                try await batch.commit()
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try Data(contentsOf: archive) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: temporary.path).allSatisfy { !$0.hasPrefix(".crossbelt-archive-") })
    }

    @Test func copyingIntoAnArchiveReportsRewriteProgressBeforeCommit() async throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let archive = try archiveFixture(.zip, in: temporary)
        let provider = try ArchiveFileSystem(archive: archive, backend: archiveBackend)
        let systems = FileSystems(additional: [provider])
        let file = temporary.appending(path: "small.txt")
        try Data([1]).write(to: file)
        let updates = ArchiveUpdates()
        try await TransferStageProgress.$report.withValue({ updates.append($0) }) {
            try await systems.transfer(file, into: provider.root, move: false)
        }

        let phases = updates.values
        let fractions = phases.compactMap { $0?.fraction }
        #expect(fractions.first == 0)
        #expect(fractions.contains { $0 > 0 && $0 < 1 })
        #expect(fractions.last == 1)
        #expect(phases.contains { $0?.title.contains(archive.lastPathComponent) == true && $0?.fraction == nil })
        #expect(phases.last.flatMap { $0 } == nil)
    }

    @Test @MainActor func changingOnlyAnExportedFilesTimestampDoesNotRewriteTheArchive() async throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let archive = try archiveFixture(.zip, in: temporary)
        let provider = try ArchiveFileSystem(archive: archive, backend: archiveBackend)
        let systems = FileSystems(additional: [provider])
        let item = try await systems.item(at: provider.root.appending(path: "Папка/two.txt"))
        let workspace = LocalFileWorkspace(root: temporary.appending(path: "workspace", directoryHint: .isDirectory))
        let copies = RemoteFileCopies(workspace: workspace)
        let original = try #require(FileObjectIdentity(at: archive))
        var saved = false
        var errors: [String] = []
        let copy = try await copies.copy(for: item, using: systems, saved: { _ in saved = true }, report: { errors.append($0) })
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: copy.url.path)
        await copies.finishAll()

        #expect(errors.isEmpty)
        #expect(!saved)
        #expect(FileObjectIdentity(at: archive) == original)
    }

    @Test(arguments: ArchiveFixtureFormat.allCases)
    func browsesAndExtractsTheSupportedArchiveFormats(format: ArchiveFixtureFormat) async throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let archive = try archiveFixture(format, in: temporary)
        let provider = try ArchiveFileSystem(archive: archive, backend: ArchiveBackendRouter())
        let systems = FileSystems()
        #expect(systems.register(provider, backedBy: archive))
        #expect(systems.backingItem(for: provider.root) == archive)
        #expect(systems.containerRoot(backedBy: archive) == provider.root)
        #expect(systems.containerPresentation(at: provider.root)?.icon == "archivebox")
        #expect(systems.allows(.createFile, at: provider.root) == format.writable)

        let rows = try #require(await systems.list(provider.root, hidden: false))
        let file: FileItem
        if format == .rar {
            file = try #require(rows.items.first)
            #expect(file.name == "helloworld.txt")
        } else {
            let folder = try #require(rows.items.first)
            #expect(folder.name == "Папка")
            #expect(folder.isDirectory)
            let contents = try #require(await systems.list(folder.url, hidden: false))
            #expect(Set(contents.items.map(\.name)) == ["one #.txt", "two.txt"])
            let allContents = try #require(await systems.list(folder.url, hidden: true))
            #expect(allContents.items.contains { $0.name == ".hidden" })
            file = try #require(contents.items.first { $0.name == "one #.txt" })
        }

        #expect(systems.canOpen(file))
        #expect((systems.remoteEditor(for: file) != nil) == format.writable)
        let copied = try #require(await systems.transfer(file.url, into: temporary, move: false))
        let expected = format == .rar ? "hello libarchive test suite!\n" : "examined"
        #expect(try String(contentsOf: copied, encoding: .utf8) == expected)
        if file.modified != .distantPast {
            let copiedDate = try #require(copied.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            // Foundation may round sub-microsecond timestamps when setting file attributes.
            #expect(abs(copiedDate.timeIntervalSince(file.modified)) < 0.000002)
        }
    }

    @Test(arguments: ArchiveFixtureFormat.allCases.filter(\.writable))
    func writesAndDeletesEntriesInSupportedLocalArchives(format: ArchiveFixtureFormat) async throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let archive = try archiveFixture(format, in: temporary)
        let provider = try ArchiveFileSystem(archive: archive, backend: archiveBackend)
        let systems = FileSystems(additional: [provider])
        let from = temporary.appending(path: "new.txt")
        try Data("added".utf8).write(to: from)

        let createdFolder = try await systems.create(in: provider.root, folder: true)
        let written = try #require(await systems.transfer(from, into: createdFolder.url, move: false))
        let snapshot = try await systems.snapshot(written, for: .delete)
        let stillOpen = try await systems.item(at: written)
        #expect(stillOpen.size == 5)

        let reopened = try archiveBackend.index(at: archive)
        #expect(reopened.entries[[createdFolder.url.lastPathComponent, "new.txt"]]?.size == 5)
        let existingFolder = try #require(reopened.entries[["Папка"]])
        #expect(existingFolder.isDirectory)
        #expect(reopened.entries[["Папка", ".hidden"]] != nil)

        try await systems.delete(snapshot)
        #expect(try archiveBackend.index(at: archive).entries[[createdFolder.url.lastPathComponent, "new.txt"]] == nil)
        try await systems.delete(try await systems.snapshot(createdFolder.url, for: .delete))
        #expect(try archiveBackend.index(at: archive).entries[[createdFolder.url.lastPathComponent]] == nil)
        let originalFolder = provider.root.appending(component: "Папка", directoryHint: .isDirectory)
        try await systems.delete(try await systems.snapshot(originalFolder, for: .delete))
        let empty = try #require(await systems.list(provider.root, hidden: true))
        #expect(empty.items.isEmpty)
    }

    @Test @MainActor func archiveEditorWritesBackAndKeepsOtherExportedEntriesValid() async throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let archive = try archiveFixture(.zip, in: temporary)
        let provider = try ArchiveFileSystem(archive: archive, backend: archiveBackend)
        let systems = FileSystems(additional: [provider])
        let entries = provider.root.appending(component: "Папка", directoryHint: .isDirectory)
        let first = try await systems.item(at: entries.appending(component: "one #.txt"))
        let second = try await systems.item(at: entries.appending(component: "two.txt"))

        let workspace = LocalFileWorkspace(root: temporary.appending(path: "workspace", directoryHint: .isDirectory))
        let copies = RemoteFileCopies(workspace: workspace)
        var errors: [String] = []
        let firstCopy = try await copies.copy(for: first, using: systems, saved: { _ in }, report: { errors.append($0) })
        let secondCopy = try await copies.copy(for: second, using: systems, saved: { _ in }, report: { errors.append($0) })
        try Data("changed".utf8).write(to: firstCopy.url, options: .atomic)
        try Data("also changed".utf8).write(to: secondCopy.url, options: .atomic)
        await copies.finishAll()
        #expect(errors.isEmpty)

        for (name, expected) in [("one #.txt", "changed"), ("two.txt", "also changed")] {
            let export = temporary.appending(path: name)
            try archiveBackend.extract(["Папка", name], from: archive, to: export, reportBytes: nil)
            #expect(try String(contentsOf: export, encoding: .utf8) == expected)
        }
    }

    @Test(arguments: [false, true])
    @MainActor func archiveEditorSavesSuccessiveChangesToTheSameEntry(atomic: Bool) async throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let archive = try archiveFixture(.zip, in: temporary)
        let provider = try ArchiveFileSystem(archive: archive, backend: ArchiveBackendRouter())
        let systems = FileSystems(additional: [provider])
        let item = try await systems.item(at: provider.root.appending(path: "Папка/two.txt"))
        let workspace = LocalFileWorkspace(root: temporary.appending(path: "workspace", directoryHint: .isDirectory))
        let copies = RemoteFileCopies(workspace: workspace)
        var savedCount = 0
        var errors: [String] = []
        let copy = try await copies.copy(for: item, using: systems, saved: { _ in savedCount += 1 },
                                         report: { errors.append($0) })

        for (index, text) in ["First edit", "A longer second edit", "Short", ""].enumerated() {
            try Data(text.utf8).write(to: copy.url, options: atomic ? .atomic : [])
            try #require(await waitForPane { savedCount > index || !errors.isEmpty })
            try #require(errors.isEmpty)
            let exported = temporary.appending(path: "saved-\(index).txt")
            try archiveBackend.extract(["Папка", "two.txt"], from: archive, to: exported, reportBytes: nil)
            #expect(try String(contentsOf: exported, encoding: .utf8) == text)
        }
        await copies.finishAll()
    }

    @Test func refusesToWriteBackAnEditAfterExternalArchiveReplacement() async throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let archive = try archiveFixture(.zip, in: temporary)
        let provider = try ArchiveFileSystem(archive: archive, backend: archiveBackend)
        let file = provider.root.appending(path: "Папка/two.txt")
        let staged = temporary.appending(path: "editing.txt")
        let snapshot = try await provider.export(FileReference(file), to: staged, reportBytes: nil)
        let replacement = temporary.appending(path: "replacement.zip")
        let changes = ArchiveChanges(entries: [["Папка", "two.txt"]: .remove])
        try archiveBackend.write(changes, from: archive, index: archiveBackend.index(at: archive),
                                 to: replacement, reportProgress: { _ in })
        try FileManager.default.removeItem(at: archive)
        try FileManager.default.moveItem(at: replacement, to: archive)
        let current = try Data(contentsOf: archive)
        try Data("edited copy".utf8).write(to: staged)
        let version = try CopiedFileVersion(at: staged)

        await #expect(throws: (any Error).self) { try await provider.replaceFile(snapshot, with: staged, version: version) }
        #expect(try Data(contentsOf: archive) == current)
        #expect(try String(contentsOf: staged, encoding: .utf8) == "edited copy")
    }

    @Test func archiveFromAnotherProviderIsReadableWithoutWritingBackToItsBackingFile() async throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let archive = try archiveFixture(.zip, in: temporary)
        let remote = MemoryProvider("archive-server")
        let source = await remote.seed("sample.zip", data: try Data(contentsOf: archive))
        let systems = FileSystems(additional: [remote])
        let workspace = LocalFileWorkspace(root: temporary.appending(path: "workspace", directoryHint: .isDirectory))
        let (copy, _) = try await systems.stageRemoteFile(systems.item(at: source), in: workspace)
        let provider = try ArchiveFileSystem(archive: copy.url, exportedCopy: copy, backend: archiveBackend)
        #expect(systems.register(provider, backedBy: source))

        let entry = try await systems.item(at: provider.root.appending(path: "Папка/two.txt"))
        #expect(systems.canOpen(entry))
        #expect(systems.remoteEditor(for: entry) == nil)
        #expect(!systems.allows(.delete, at: entry.url))
        let copied = try #require(await systems.transfer(entry.url, into: temporary, move: false))
        #expect(try String(contentsOf: copied, encoding: .utf8) == "second")
    }

    @Test @MainActor func longArchiveOperationsAppearInTransfersUntilTheyFinish() async throws {
        let transfers = TransferManager(fileSystems: FileSystems())
        let operation = Task {
            try await transfers.trackOperation("Opening sample.zip") {
                try await Task.sleep(for: .seconds(5))
            }
        }
        defer { operation.cancel() }
        for _ in 0..<100 where transfers.visibleJobs.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        let job = try #require(transfers.visibleJobs.first)
        #expect(job.title == "Opening sample.zip")
        #expect(job.indeterminate)
        operation.cancel()
        _ = await operation.result
        #expect(transfers.jobs.isEmpty)
    }

    @Test func deletingAnEntryKeepsOtherHardLinksValid() async throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let original = temporary.appending(path: "original.txt")
        let link = temporary.appending(path: "linked.txt")
        try Data("shared contents".utf8).write(to: original)
        try FileManager.default.linkItem(at: original, to: link)
        let archive = temporary.appending(path: "links.tar")
        try makeArchive(archive, from: temporary, entries: ["original.txt", "linked.txt"])
        let provider = try ArchiveFileSystem(archive: archive, backend: archiveBackend)
        let source = FileReference(provider.root.appending(path: "original.txt"))
        let snapshot = try await provider.snapshot(source)

        await #expect(throws: ArchiveFailure.self) { try await provider.delete(snapshot) }
        #expect(try archiveBackend.index(at: archive).hardLinks[["linked.txt"]] == ["original.txt"])
        try await provider.delete(try await provider.snapshot(FileReference(provider.root.appending(path: "linked.txt"))))
        try await provider.delete(snapshot)
        #expect(try archiveBackend.index(at: archive).entries.isEmpty)
    }
}

private struct PlainFileArchiveBackend: ArchiveBackend {
    private let path = ["folder", "entry.txt"]

    func index(at url: URL, password: String?) throws -> ArchiveIndex {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let entry = ArchiveEntry(path: path, kind: .file, size: Int64(size))
        return ArchiveIndex(format: .zip, entries: [path: entry], hardLinks: [:],
                            canRewrite: true, canReadEncryptedEntries: false)
    }

    func extract(_ path: [String], from url: URL, to output: URL, password: String?,
                 reportBytes: (@Sendable (Int64) -> Void)?) throws -> Data {
        guard path == self.path else { throw CocoaError(.fileReadNoSuchFile) }
        try FileManager.default.copyItem(at: url, to: output)
        return try CopiedFileVersion(at: output).checksum
    }

    func write(_ changes: ArchiveChanges, from url: URL, index: ArchiveIndex, to output: URL,
               reportProgress: (Double) -> Void) throws {
        guard changes.entries.count == 1, case .replace(let edited)? = changes.entries[path] else {
            throw CocoaError(.featureUnsupported)
        }
        try FileManager.default.copyItem(at: edited, to: output)
        reportProgress(1)
    }
}

private final class ArchiveUpdates: @unchecked Sendable {
    private let lock = NSLock()
    private var updates: [TransferStageProgress?] = []

    func append(_ value: TransferStageProgress?) { lock.withLock { updates.append(value) } }
    var values: [TransferStageProgress?] { lock.withLock { updates } }
}
