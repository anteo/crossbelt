import Foundation
import Testing
@testable import Crossbelt

// Archive fixtures come from libarchive v3.8.11, libarchive/test/test_read_format_* (BSD).
private final class ArchiveFixtureBundle {}

struct XADArchiveTests {
    private func fixture(_ name: String) throws -> URL {
        try #require(Bundle(for: ArchiveFixtureBundle.self).url(forResource: name, withExtension: nil))
    }

    @Test(arguments: [
        ("7zip_encryption_header.7z", "12345678", "bar.txt", "foo\n"),
        ("rar4_solid_encrypted_filenames.rar", "password", "d.txt", "This is from d.txt"),
        ("rar5_solid_encrypted_filenames.rar", "password", "d.txt", "This is from d.txt"),
    ])
    @MainActor func encryptedCatalogRequestsPasswordBeforeNavigation(
        name: String, password: String, member: String, expected: String
    ) async throws {
        let archive = try fixture(name)
        let app = AppModel(fileSystems: FileSystems())
        let pane = app.active
        let start = pane.currentURL
        let item = try await app.fileSystems.item(at: archive)
        let prompts = app.transfers.archivePasswords
        defer { prompts.cancel() }

        app.openArchive(item, in: pane)
        try #require(await waitForPane { prompts.pending != nil })
        let first = try #require(prompts.pending)
        #expect(!first.retry)
        #expect(pane.currentURL == start)
        prompts.answer(first, password: nil)
        try #require(await waitForPane { app.transfers.jobs.isEmpty })
        #expect(pane.currentURL == start)
        #expect(app.alert == nil)

        app.openArchive(item, in: pane)
        try #require(await waitForPane { prompts.pending != nil })
        prompts.answer(try #require(prompts.pending), password: "wrong test password")
        try #require(await waitForPane { prompts.pending?.retry == true || app.alert != nil })
        try #require(app.alert == nil)
        prompts.answer(try #require(prompts.pending), password: password)
        try #require(await waitForPane { pane.items.contains { $0.name == member } || app.alert != nil })
        try #require(app.alert == nil)
        let file = try #require(pane.items.first { $0.name == member })
        #expect(!app.fileSystems.allows(.write, at: pane.currentURL))
        let (opened, _) = try await app.fileSystems.stageRemoteFile(file, in: .shared)
        #expect(try String(contentsOf: opened.url, encoding: .utf8) == expected)
        #expect(prompts.pending == nil)
    }

    @Test(arguments: [
        ("7zip_encryption.7z", "12345678", "bar.txt", "foo\n"),
        ("rar5_encrypted.rar", "password", "b.txt", "This is from b.txt"),
    ])
    @MainActor func encryptedEntryUsesTheTransferPasswordPrompt(
        name: String, password: String, member: String, expected: String
    ) async throws {
        let archive = try fixture(name)
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let provider = try ArchiveFileSystem(archive: archive, backend: ArchiveBackendRouter())
        let systems = FileSystems(additional: [provider])
        let transfers = TransferManager(fileSystems: systems)
        let file = provider.root.appending(component: member)
        let destination = temporary.appending(path: member)
        let prompts = transfers.archivePasswords
        defer { prompts.cancel() }

        transfers.start(items: [(file, temporary)], move: false)
        try #require(await waitForPane { prompts.pending != nil })
        let first = try #require(prompts.pending)
        #expect(!first.retry)
        prompts.answer(first, password: nil)
        let cancelled = try #require(transfers.jobs.first)
        try #require(await waitForPane { cancelled.isFinished })
        #expect(cancelled.wasCancelled)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        transfers.dismiss(cancelled)

        transfers.start(items: [(file, temporary)], move: false)
        try #require(await waitForPane { prompts.pending != nil })
        prompts.answer(try #require(prompts.pending), password: "wrong test password")
        try #require(await waitForPane { prompts.pending?.retry == true })
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        prompts.answer(try #require(prompts.pending), password: password)
        let copied = try #require(transfers.jobs.first)
        try #require(await waitForPane { copied.isFinished })
        #expect(copied.failedFiles.isEmpty)
        #expect(try String(contentsOf: destination, encoding: .utf8) == expected)
    }
}
