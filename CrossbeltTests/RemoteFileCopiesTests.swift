import CryptoKit
import Foundation
import Testing
@testable import Crossbelt

private actor EditableFileProvider: RemoteFileEditor {
    nonisolated let root = URL(string: "memory://\(UUID().uuidString.lowercased())/")!
    nonisolated let isConnected = true
    nonisolated var file: URL { root.appending(path: "note with spaces.txt", directoryHint: .notDirectory) }
    private(set) var contents = Data("original".utf8)
    private(set) var exports = 0
    private(set) var uploads: [Data] = []
    private(set) var rejectedUploads = 0
    private var revision = 0

    nonisolated func capabilities(at reference: FileReference) -> Set<FileOperation> {
        reference.url == root ? [.list] : [.read]
    }

    func item(_ reference: FileReference) throws -> FileItem {
        guard reference.url == file else { throw CocoaError(.fileReadNoSuchFile) }
        return FileItem(reference: reference, isDirectory: false, size: Int64(contents.count))
    }

    func list(_ directory: FileReference, hidden: Bool, unlessUnchanged: Int?) throws -> FolderListing? {
        guard directory.url == root else { throw CocoaError(.fileReadNoSuchFile) }
        return FolderListing(items: [try item(FileReference(file))], signature: revision)
    }

    func export(_ reference: FileReference, to staged: URL, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        guard reference.url == file else { throw CocoaError(.fileReadNoSuchFile) }
        exports += 1
        try contents.write(to: staged, options: .withoutOverwriting)
        reportBytes?(Int64(contents.count))
        return currentSnapshot()
    }

    func replaceFile(_ snapshot: FileMutationItem, with local: URL, version: CopiedFileVersion) async throws -> FileMutationItem {
        guard snapshot.url == file, snapshot.version == currentSnapshot().version else {
            rejectedUploads += 1
            throw ConnectionError("The remote file changed.")
        }
        let updated = try Data(contentsOf: local)
        guard Data(SHA256.hash(data: updated)) == version.checksum else { throw CocoaError(.fileReadCorruptFile) }
        uploads.append(updated)
        changeOnServer(to: updated)
        return currentSnapshot()
    }

    func changeOnServer(to updated: Data) {
        contents = updated
        revision += 1
    }

    func disconnect() async {}

    private func currentSnapshot() -> FileMutationItem {
        let digest = Data(SHA256.hash(data: contents)).base64EncodedString()
        return FileMutationItem(url: file, version: "\(revision)|\(digest)")
    }
}

@MainActor
private final class RemoteCopyFixture {
    let server = EditableFileProvider()
    let directory: URL
    let workspace: LocalFileWorkspace
    let systems: FileSystems
    let copies: RemoteFileCopies
    private(set) var saved: [URL] = []
    private(set) var reports: [String] = []

    init(in directory: URL) {
        self.directory = directory
        workspace = LocalFileWorkspace(root: directory.appending(path: "Operations", directoryHint: .isDirectory)) { _ in true }
        systems = FileSystems(additional: [server])
        copies = RemoteFileCopies(workspace: workspace)
    }

    func localCopy() async throws -> LocalFileWorkspace.ExportedCopy {
        let item = try await systems.item(at: server.file)
        return try await copies.copy(for: item, using: systems, saved: { [weak self] in
            self?.saved.append($0)
        }, report: { [weak self] in
            self?.reports.append($0)
        })
    }

    func disconnect() async {
        _ = systems.unregister(server.root)
        await copies.finish(at: server.root)?.value
        await server.disconnect()
    }
}

@MainActor
private func withRemoteCopyFixture(_ body: (RemoteCopyFixture) async throws -> Void) async throws {
    let directory = try temporaryDirectory().resolvingSymlinksInPath()
    let fixture = RemoteCopyFixture(in: directory)
    defer {
        fixture.workspace.finishSession()
        try? FileManager.default.removeItem(at: directory)
    }
    do { try await body(fixture) }
    catch {
        await fixture.copies.finishAll()
        throw error
    }
    await fixture.copies.finishAll()
}

@Test @MainActor func remoteOpenAndQuickLookReuseOneNamedCopy() async throws {
    try await withRemoteCopyFixture { fixture in
        let item = try await fixture.systems.item(at: fixture.server.file)
        #expect(fixture.systems.canOpen(item))
        #expect(fixture.systems.canPreview(item))

        let open = Task { try await fixture.localCopy() }
        let quickLook = Task { try await fixture.localCopy() }
        let opened = try await open.value
        let preview = try await quickLook.value
        let reopened = try await fixture.localCopy()
        #expect(opened === preview)
        #expect(preview === reopened)
        #expect(opened.url.lastPathComponent == fixture.server.file.lastPathComponent)
        #expect(try Data(contentsOf: opened.url) == Data("original".utf8))
        let exports = await fixture.server.exports
        #expect(exports == 1)

        await fixture.disconnect()
        await #expect(throws: CocoaError.self) { try await fixture.localCopy() }
    }
}

@Test @MainActor func successiveEditorSavesUploadAgainstTheLatestServerVersion() async throws {
    try await withRemoteCopyFixture { fixture in
        let copy = try await fixture.localCopy()
        let first = Data("first edit".utf8)
        let second = Data("later edit".utf8)

        // Editors commonly replace the file atomically instead of writing to its original inode.
        try first.write(to: copy.url, options: .atomic)
        let firstSaved = try await waitForPane { fixture.saved.count == 1 }
        try #require(firstSaved)
        try second.write(to: copy.url, options: .atomic)
        let secondSaved = try await waitForPane { fixture.saved.count == 2 }
        try #require(secondSaved)

        let uploads = await fixture.server.uploads
        let serverContents = await fixture.server.contents
        #expect(uploads == [first, second])
        #expect(serverContents == second)
        #expect(fixture.saved == [fixture.server.file, fixture.server.file])
        #expect(fixture.reports.isEmpty)
    }
}

@Test @MainActor func disconnectFlushesAnEditBeforeTheWatcherNoticesIt() async throws {
    try await withRemoteCopyFixture { fixture in
        let copy = try await fixture.localCopy()
        let edited = Data("last save before disconnect".utf8)
        try edited.write(to: copy.url, options: .atomic)
        await fixture.disconnect()

        let uploads = await fixture.server.uploads
        #expect(uploads == [edited])
        #expect(fixture.saved == [fixture.server.file])
        #expect(fixture.reports.isEmpty)
    }
}

@Test @MainActor func disconnectRecoversTheLocalEditsWhenTheServerRejectsThem() async throws {
    try await withRemoteCopyFixture { fixture in
        let copy = try await fixture.localCopy()
        let serverEdit = Data("edited on the server".utf8)
        let localEdit = Data("edited locally".utf8)
        await fixture.server.changeOnServer(to: serverEdit)
        try localEdit.write(to: copy.url, options: .atomic)

        await fixture.disconnect()

        let serverContents = await fixture.server.contents
        let rejectedUploads = await fixture.server.rejectedUploads
        #expect(serverContents == serverEdit)
        #expect(rejectedUploads == 1)
        #expect(fixture.saved.isEmpty)
        let recovery = fixture.directory.appending(path: "Unsynced Remote Files", directoryHint: .isDirectory)
        let folders = try FileManager.default.contentsOfDirectory(at: recovery, includingPropertiesForKeys: nil)
        try #require(folders.count == 1)
        let recovered = try #require(folders.first).appending(path: fixture.server.file.lastPathComponent)
        #expect(try Data(contentsOf: recovered) == localEdit)
        let recoveryReport = try #require(fixture.reports.last)
        let marker = try #require(recoveryReport.range(of: "were saved locally at "))
        let reportedPath = String(recoveryReport[marker.upperBound...].dropLast())
        let reported = URL(filePath: reportedPath).resolvingSymlinksInPath()
        #expect(reported.path == recovered.resolvingSymlinksInPath().path)
    }
}

@Test @MainActor func replacingOnlyLocalMetadataDoesNotUploadTheFile() async throws {
    try await withRemoteCopyFixture { fixture in
        let copy = try await fixture.localCopy()
        let original = try Data(contentsOf: copy.url)
        try original.write(to: copy.url, options: .atomic)
        await fixture.disconnect()

        let uploads = await fixture.server.uploads
        #expect(uploads.isEmpty)
        #expect(fixture.saved.isEmpty)
        #expect(fixture.reports.isEmpty)
    }
}
