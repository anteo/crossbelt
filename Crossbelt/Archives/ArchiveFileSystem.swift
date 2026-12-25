import Darwin
import Foundation

actor ArchiveFileSystem: RemoteFileEditor, BatchWritingProvider, BatchDeletingProvider {
    nonisolated static let scheme = "crossbelt-archive"
    nonisolated let root: URL
    nonisolated let isConnected = true
    nonisolated private let initiallyWritable: Bool
    private let archive: URL
    private let backend: any ArchiveBackend
    private let exportedArchive: LocalFileWorkspace.ExportedCopy?
    private var archiveIndex: ArchiveIndex
    private var sourceVersion: SourceVersion
    private var password: String?
    private var entryVersions: [[String]: String] = [:]
    private var revision = 0

    private struct SourceVersion: Equatable {
        let identity: FileObjectIdentity
        let metadata: CopiedFileVersion.Metadata

        init(_ url: URL) throws {
            guard let identity = FileObjectIdentity(at: url) else { throw CocoaError(.fileReadNoSuchFile) }
            self.identity = identity
            metadata = try CopiedFileVersion.metadata(at: url)
        }

        static func == (left: Self, right: Self) -> Bool {
            // Finder can update extended attributes after a replacement without changing archive data.
            left.identity == right.identity && left.metadata.size == right.metadata.size
                && left.metadata.modified == right.metadata.modified && left.metadata.mode == right.metadata.mode
        }
    }

    init(archive: URL, exportedCopy: LocalFileWorkspace.ExportedCopy? = nil,
         backend: any ArchiveBackend, password: String? = nil) throws {
        self.archive = archive
        self.backend = backend
        self.password = password
        exportedArchive = exportedCopy
        let before = try SourceVersion(archive)
        let index = try backend.index(at: archive, password: password)
        guard try SourceVersion(archive) == before else { throw ArchiveFailure.changed }
        archiveIndex = index
        sourceVersion = before
        initiallyWritable = exportedCopy == nil && index.canRewrite
            && FileManager.default.isWritableFile(atPath: archive.path)
            && FileManager.default.isWritableFile(atPath: archive.deletingLastPathComponent().path)
        root = URL(string: "\(Self.scheme)://\(UUID().uuidString.lowercased())/")!
    }

    nonisolated func capabilities(at reference: FileReference) -> Set<FileOperation> {
        guard reference.root == root else { return [] }
        var operations: Set<FileOperation> = [.list, .read, .copy]
        if initiallyWritable {
            operations.formUnion([.write, .createFile, .createDirectory])
            if reference.path != "/" { operations.insert(.delete) }
        }
        return operations
    }

    nonisolated var containerPresentation: FileSystemContainerPresentation? {
        .init(icon: "archivebox", closeTitle: L10n.text("Close Archive"), readOnlyTitle: L10n.text("Read-only archive"),
              deleteEntryFormat: "“%@” will be permanently deleted from the archive “%@”.")
    }

    nonisolated func stagedFilePresentation(at reference: FileReference) -> StagedFilePresentation {
        let name = reference.url.lastPathComponent
        return .init(opensReadOnly: true, prepareTitle: L10n.format("Extracting %@", name),
                     saveTitle: L10n.format("Saving %@ to archive", name),
                     saveFailureFormat: "Couldn’t save %@ to the archive. %@ The local copy is at %@.")
    }

    nonisolated func canEditStagedFile(at reference: FileReference) -> Bool {
        capabilities(at: reference).contains(.write)
    }

    func disconnect() async { password = nil }

    func list(_ directory: FileReference, hidden: Bool, unlessUnchanged: Int?) async throws -> FolderListing? {
        try refreshIndex()
        let path = try path(of: directory)
        guard path.isEmpty || archiveIndex.entries[path]?.isDirectory == true else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let signature = revision
        guard unlessUnchanged != signature else { return nil }
        let children = archiveIndex.children[path] ?? []
        let items = children.filter { hidden || $0.path.last?.hasPrefix(".") == false }.map(makeItem)
        return FolderListing(items: items, signature: signature)
    }

    func item(_ reference: FileReference) async throws -> FileItem {
        try refreshIndex()
        return makeItem(try entry(at: reference))
    }

    func export(_ reference: FileReference, to staged: URL, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        try refreshIndex()
        let entry = try entry(at: reference)
        guard archiveIndex.canExport(entry) else { throw ArchiveFailure.cannotReadEntry }
        let version = sourceVersion
        let needsPassword = entry.encrypted || archiveIndex.requiresPasswordForIndex
        var candidate = needsPassword ? password : nil
        var retry = false
        while true {
            if needsPassword, candidate == nil {
                guard let prompts = ArchivePasswords.prompts else {
                    throw ArchiveFailure.passwordRequired
                }
                candidate = try await prompts.ask(root: root, name: archive.lastPathComponent, retry: retry)
                try Task.checkCancellation()
                guard try SourceVersion(archive) == version else { throw ArchiveFailure.changed }
            }
            do {
                let checksum = try backend.extract(entry.path, from: archive, to: staged, password: candidate, reportBytes: reportBytes)
                guard try SourceVersion(archive) == version else {
                    try? FileManager.default.removeItem(at: staged)
                    throw ArchiveFailure.changed
                }
                if needsPassword { password = candidate }
                return receipt(for: entry, checksum: checksum)
            } catch ArchiveFailure.incorrectPassword {
                if password == candidate { password = nil }
                candidate = nil
                retry = true
            }
        }
    }

    func create(_ target: FileReference, directory: Bool, contentsOf staged: URL?, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        try prepareWrite()
        let path = try path(of: target)
        guard !path.isEmpty else { throw CocoaError(.fileWriteFileExists) }
        guard archiveIndex.entries[path] == nil else { throw CocoaError(.fileWriteFileExists) }
        let parent = Array(path.dropLast())
        guard parent.isEmpty || archiveIndex.entries[parent]?.isDirectory == true else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        try publish([path: .add(directory: directory, file: staged)])
        guard let added = archiveIndex.entries[path] else { throw CocoaError(.fileWriteUnknown) }
        if staged != nil { reportBytes?(added.size) }
        return receipt(for: added)
    }

    func snapshot(_ reference: FileReference) async throws -> FileMutationItem {
        try refreshIndex()
        return receipt(for: try entry(at: reference))
    }

    func replacementSnapshot(_ target: FileReference) async throws -> FileMutationItem? {
        try refreshIndex()
        guard initiallyWritable, archiveIndex.canRewrite, let entry = try? entry(at: target), archiveIndex.canExport(entry) else {
            return nil
        }
        return receipt(for: entry)
    }

    func replace(_ target: FileMutationItem, contentsOf staged: URL, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        try replaceEntry(target, with: staged, reportBytes: reportBytes)
    }

    func replaceFile(_ snapshot: FileMutationItem, with local: URL, version: CopiedFileVersion) async throws -> FileMutationItem {
        try replaceEntry(snapshot, with: local, version: version)
    }

    func delete(_ item: FileMutationItem) async throws {
        try delete([item])
    }

    func delete(_ items: [FileMutationItem]) throws {
        try prepareWrite()
        let paths = Set(try items.map { try checkedEntry($0).path })
        let changes = ArchiveChanges(entries: Dictionary(uniqueKeysWithValues: paths.map { ($0, .remove) }))
        guard !archiveIndex.hardLinks.contains(where: { link, target in
            changes.omission(for: link) == nil && changes.omission(for: target) != nil
        }) else { throw ArchiveFailure.linkedEntry }
        try publish(changes.entries)
    }

    func beginWriteBatch() throws -> any FileWriteBatch {
        try prepareWrite()
        return WriteBatch(archive: self, revision: revision)
    }

    private func commit(_ changes: [[String]: ArchiveChanges.Change], at expectedRevision: Int) throws {
        guard !changes.isEmpty else { return }
        try prepareWrite()
        guard revision == expectedRevision else { throw ArchiveFailure.changed }
        try publish(changes)
    }

    private func replaceEntry(_ target: FileMutationItem, with staged: URL,
                              version: CopiedFileVersion? = nil, reportBytes: TransferByteReport? = nil) throws -> FileMutationItem {
        try prepareWrite()
        let entry = try checkedEntry(target)
        guard archiveIndex.canExport(entry) else { throw ArchiveFailure.cannotReadEntry }
        try publish([entry.path: .replace(staged)], verifying: version.map { (staged, $0.metadata) })
        guard let updated = archiveIndex.entries[entry.path] else { throw CocoaError(.fileWriteUnknown) }
        reportBytes?(updated.size)
        return receipt(for: updated, checksum: version?.checksum)
    }

    private func refreshIndex() throws {
        let version = try SourceVersion(archive)
        guard version != sourceVersion else { return }
        password = nil
        let updated = try backend.index(at: archive)
        guard try SourceVersion(archive) == version else { throw ArchiveFailure.changed }
        archiveIndex = updated
        sourceVersion = version
        entryVersions.removeAll()
        revision += 1
    }

    private func prepareWrite() throws {
        try refreshIndex()
        guard initiallyWritable && archiveIndex.canRewrite else { throw CocoaError(.fileWriteNoPermission) }
    }

    private func publish(_ entries: [[String]: ArchiveChanges.Change], verifying input: (URL, CopiedFileVersion.Metadata)? = nil) throws {
        guard !entries.isEmpty else { return }
        let changes = ArchiveChanges(entries: entries)
        let parent = archive.deletingLastPathComponent()
        let directory = parent.appending(path: ".crossbelt-archive-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appending(path: archive.lastPathComponent, directoryHint: .notDirectory)
        let report = TransferStageProgress.report
        let name = archive.lastPathComponent
        let updating = L10n.format("Updating %@…", "\(name)")
        defer { report?(nil) }
        report?(TransferStageProgress(title: updating, fraction: 0))
        try backend.write(changes, from: archive, index: archiveIndex, to: output) { fraction in
            report?(TransferStageProgress(title: updating, fraction: fraction))
        }
        report?(TransferStageProgress(title: L10n.format("Finishing %@…", "\(name)"), fraction: nil))
        let updated = try backend.index(at: output)
        let permissions = NSNumber(value: sourceVersion.metadata.mode & 0o777)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: output.path)
        if let (url, metadata) = input, try CopiedFileVersion.metadata(at: url) != metadata {
            throw ArchiveFailure.changed
        }
        try Task.checkCancellation()
        guard try SourceVersion(archive) == sourceVersion else { throw ArchiveFailure.changed }
        let renamed = output.path.withCString { source in archive.path.withCString { Darwin.rename(source, $0) } }
        guard renamed == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        sourceVersion = try SourceVersion(archive)
        archiveIndex = updated
        let affected = Set(entries.keys.flatMap { path in (1...path.count).map { Array(path.prefix($0)) } })
        entryVersions = entryVersions.filter { path, _ in !affected.contains(path) && changes.omission(for: path) == nil }
        revision += 1
    }

    nonisolated private func path(of reference: FileReference) throws -> [String] {
        guard reference.root == root, let path = FileReference.relativePath(of: reference.url, under: root) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return path
    }

    private func entry(at reference: FileReference) throws -> ArchiveEntry {
        let path = try path(of: reference)
        if path.isEmpty { return ArchiveEntry(path: [], kind: .directory) }
        guard let entry = archiveIndex.entries[path] else { throw CocoaError(.fileReadNoSuchFile) }
        return entry
    }

    private func checkedEntry(_ item: FileMutationItem) throws -> ArchiveEntry {
        let entry = try entry(at: FileReference(item.url))
        guard !entry.path.isEmpty, let version = entryVersions[entry.path],
              item.version?.split(separator: "|").first == Substring(version)
        else { throw ArchiveFailure.changed }
        return entry
    }

    private func url(for entry: ArchiveEntry) -> URL {
        var url = root
        for (index, name) in entry.path.enumerated() {
            let directory = index < entry.path.count - 1 || entry.isDirectory
            url = url.appending(component: name, directoryHint: directory ? .isDirectory : .notDirectory)
        }
        return url
    }

    private func makeItem(_ entry: ArchiveEntry) -> FileItem {
        FileItem(reference: FileReference(url(for: entry)), isDirectory: entry.isDirectory,
                 isLink: entry.kind != .directory && !archiveIndex.canExport(entry), size: entry.size,
                 modified: entry.modified ?? .distantPast)
    }

    private func receipt(for entry: ArchiveEntry, checksum: Data? = nil) -> FileMutationItem {
        let token = entryVersions[entry.path] ?? UUID().uuidString
        entryVersions[entry.path] = token
        let version = checksum.map { "\(token)|\($0.base64EncodedString())" } ?? token
        return FileMutationItem(url: url(for: entry), version: version)
    }
}

extension ArchiveFileSystem {
    actor WriteBatch: FileWriteBatch {
        private let archive: ArchiveFileSystem
        private let revision: Int
        private var changes: [[String]: ArchiveChanges.Change] = [:]
        private var stagedItems: [[String]: FileItem] = [:]
        private var copies: [LocalFileWorkspace.ExportedCopy] = []
        private(set) var moveSources: [URL: FileMutationItem] = [:]

        fileprivate init(archive: ArchiveFileSystem, revision: Int) {
            self.archive = archive
            self.revision = revision
        }

        func item(_ reference: FileReference) async throws -> FileItem {
            if let staged = stagedItems[try archive.path(of: reference)] { return staged }
            return try await archive.item(reference)
        }

        func create(_ target: FileReference, directory: Bool, contentsOf file: URL?, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
            let path = try archive.path(of: target)
            do {
                _ = try await item(target)
                throw CocoaError(.fileWriteFileExists)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {}
            let parent = try await item(FileReference(target.parentDirectory))
            guard parent.isDirectory else { throw CocoaError(.fileReadNoSuchFile) }
            changes[path] = .add(directory: directory, file: file)
            return try stage(target, path: path, directory: directory, file: file, reportBytes: reportBytes)
        }

        func replacementSnapshot(_ target: FileReference) async throws -> FileMutationItem? {
            if let staged = stagedItems[try archive.path(of: target)], !staged.isDirectory {
                return FileMutationItem(staged.url)
            }
            return try await archive.replacementSnapshot(target)
        }

        func replace(_ target: FileMutationItem, contentsOf file: URL, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
            let reference = FileReference(target.url)
            let path = try archive.path(of: reference)
            if case .add? = changes[path] {
                changes[path] = .add(directory: false, file: file)
            } else {
                changes[path] = .replace(file)
            }
            return try stage(reference, path: path, directory: false, file: file, reportBytes: reportBytes)
        }

        private func stage(_ target: FileReference, path: [String], directory: Bool, file: URL?,
                           reportBytes: TransferByteReport?) throws -> FileMutationItem {
            let values = try file?.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            stagedItems[path] = FileItem(reference: target, isDirectory: directory, size: size, modified: values?.contentModificationDate ?? .now)
            reportBytes?(size)
            return FileMutationItem(target.url)
        }

        func retain(_ copy: LocalFileWorkspace.ExportedCopy, moving source: FileMutationItem?) {
            copies.append(copy)
            if let source { moveSources[source.url] = source }
        }

        func commit() async throws {
            defer { copies.removeAll() }
            try await archive.commit(changes, at: revision)
        }
    }
}
