import Darwin
import Foundation

nonisolated enum LocalLinkKind: Sendable {
    case alias, symlink

    var nameSuffix: String { self == .alias ? "alias" : "link" }
}

nonisolated extension FileItem {
    static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isAliasFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .localizedTypeDescriptionKey,
        .creationDateKey, .addedToDirectoryDateKey, .contentAccessDateKey, .tagNamesKey
    ]

    init(url: URL) {
        self.init(url: url, access: url.isFileURL && FileAccessMetadata.needsLocalRead ? LocalFileSystem.access(for: url) : nil)
    }

    init(url: URL, access: FileAccessMetadata?) {
        let v = url.isFileURL ? (try? url.resourceValues(forKeys: Set(Self.keys))) : nil
        self.init(reference: FileReference(url), isDirectory: v?.isDirectory ?? false,
                  isPackage: v?.isPackage ?? false, isLink: v?.isAliasFile == true || v?.isSymbolicLink == true,
                  size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate ?? .distantPast,
                  kind: v?.localizedTypeDescription ?? "", created: v?.creationDate ?? .distantPast,
                  added: v?.addedToDirectoryDate ?? .distantPast, lastOpened: v?.contentAccessDate ?? .distantPast,
                  tags: v?.tagNames ?? [], access: access)
    }

    var localLinkDestination: URL? {
        guard isLink, url.isFileURL else { return nil }
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            return url.resolvingSymlinksInPath()
        }
        return try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting])
    }
}

nonisolated struct LocalFileSystem: FileMetadataProvider {
    nonisolated private static let signatureKeys: [URLResourceKey] = [
        .contentModificationDateKey, .fileSizeKey, .creationDateKey, .tagNamesKey,
        .isDirectoryKey, .isPackageKey, .isAliasFileKey, .isSymbolicLinkKey
    ]

    nonisolated private static func signature(of urls: [URL], access: [URL: FileAccessMetadata]) -> Int {
        var hasher = Hasher()
        let keys = Set(signatureKeys)
        for url in urls.sorted(by: { $0.path < $1.path }) {
            let v = try? url.resourceValues(forKeys: keys)
            hasher.combine(url.path)
            hasher.combine(v?.contentModificationDate)
            hasher.combine(v?.fileSize)
            hasher.combine(v?.creationDate)
            hasher.combine(v?.tagNames)
            hasher.combine(v?.isDirectory)
            hasher.combine(v?.isPackage)
            hasher.combine(v?.isAliasFile)
            hasher.combine(v?.isSymbolicLink)
            hasher.combine(access[url])
        }
        return hasher.finalize()
    }

    static let rootURL = URL(filePath: "/", directoryHint: .isDirectory)
    var root: URL { Self.rootURL }
    var searchFeatures: FileSearchFeatures { .indexed }
    var synchronizationFeatures: SynchronizationFeatures { [.nativeTransfers, .directoryScan, .suggestDateOnlyUpdates] }
    private static let operations = Set(FileOperation.allCases)

    func nativeURL(at reference: FileReference) -> URL? { reference.url.isFileURL ? reference.url : nil }

    func metadataSource(at reference: FileReference) -> BuiltInMetadataSource? {
        LocalMediaMetadata.source(at: reference.url)
    }

    @concurrent
    func readFileMetadata(at reference: FileReference, source: BuiltInMetadataSource) async -> FileContentMetadata? {
        await LocalMediaMetadata.read(at: reference.url, source: source)
    }

    func synchronizationIdentity(at reference: FileReference) -> SyncFolderIdentity? {
        nativeURL(at: reference).flatMap(SyncFolderIdentity.forVolume)
    }

    @concurrent
    func scanForComparison(_ directory: FileReference, scope: FolderScanScope) async throws -> FolderAnalysis.ComparisonListing? {
        guard scope.includesSubfolders else {
            return FolderAnalysis.ComparisonListing(files: try FolderAnalysis.scan(directory.url, scope: scope))
        }
        var folders: Set<String> = []
        let files = try FolderAnalysis.scan(directory.url, scope: scope) { folders.insert($0) }
        return FolderAnalysis.ComparisonListing(files: files, folders: folders)
    }

    func isComparableFile(_ item: FileItem) throws -> Bool {
        try item.url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
    }

    @concurrent
    func makeLink(to source: URL, in directory: FileReference, kind: LocalLinkKind, useSuffix: Bool) async throws -> FileMutationItem {
        try await Self.makeLink(to: source, in: directory.url, kind: kind, useSuffix: useSuffix)
    }

    @MainActor
    func search(_ query: SavedSearch, at directory: FileReference, using fileSystems: FileSystems,
                showHidden: Bool, filesOnly: Bool) -> AsyncStream<FileSearchBatch> {
        query.results(showHidden: showHidden, filesOnly: filesOnly)
    }

    // Avoid synchronous volume probes during menu validation. FileManager is
    // authoritative for permissions and whether a mounted volume has Trash.
    func capabilities(at reference: FileReference) -> Set<FileOperation> {
        reference.url.isFileURL ? Self.operations : []
    }

    static func exists(_ url: URL) -> Bool {
        url.isFileURL && (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    fileprivate static func access(for url: URL) -> FileAccessMetadata? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let owner = attributes[.ownerAccountName] as? String ?? (attributes[.ownerAccountID] as? NSNumber)?.stringValue
        let group = attributes[.groupOwnerAccountName] as? String ?? (attributes[.groupOwnerAccountID] as? NSNumber)?.stringValue
        return FileAccessMetadata(mode: attributes[.posixPermissions] as? Int, owner: owner, group: group)
    }

    @concurrent
    static func makeLink(to source: URL, in directory: URL, kind: LocalLinkKind, useSuffix: Bool) async throws -> FileMutationItem {
        guard source.isFileURL, directory.isFileURL else { throw CocoaError(.featureUnsupported) }
        guard FileObjectIdentity(at: source) != nil else { throw CocoaError(.fileReadNoSuchFile) }

        var proposed = directory.appending(path: source.lastPathComponent, directoryHint: .notDirectory)
        if useSuffix {
            let ext = source.hasDirectoryPath ? "" : source.pathExtension
            let stem = ext.isEmpty ? source.lastPathComponent : source.deletingPathExtension().lastPathComponent
            let name = "\(stem) \(kind.nameSuffix)"
            proposed = directory.appending(path: ext.isEmpty ? name : "\(name).\(ext)", directoryHint: .notDirectory)
        }

        let fm = FileManager.default
        var stagingFolder: URL?
        defer { if let stagingFolder { try? fm.removeItem(at: stagingFolder) } }
        var stagedAlias: URL?
        if kind == .alias {
            let bookmark = try source.bookmarkData(options: [.suitableForBookmarkFile], includingResourceValuesForKeys: nil, relativeTo: nil)
            let staging = directory.appending(path: ".crossbelt-\(UUID().uuidString)", directoryHint: .isDirectory)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            stagingFolder = staging
            let alias = staging.appending(path: "link.alias", directoryHint: .notDirectory)
            try URL.writeBookmarkData(bookmark, to: alias)
            stagedAlias = alias
        }

        while true {
            try Task.checkCancellation()
            let target = FileTools.unique(proposed)
            do {
                // Bookmark writes can overwrite; publish the staged alias with an exclusive move.
                if let stagedAlias { try LocalFileWorkspace.renameExclusively(stagedAlias, to: target) }
                else { try fm.createSymbolicLink(at: target, withDestinationURL: source) }
                return FileMutationItem(target)
            } catch let error as POSIXError where error.code == .EEXIST && Self.exists(target) {
                continue
            } catch let error as CocoaError where error.code == .fileWriteFileExists && Self.exists(target) {
                continue
            }
        }
    }

    @concurrent
    func list(_ directory: FileReference, hidden: Bool, unlessUnchanged: Int?) async throws -> FolderListing? {
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory.url, includingPropertiesForKeys: FileItem.keys, options: hidden ? [] : [.skipsHiddenFiles]
        )
        var access: [URL: FileAccessMetadata] = [:]
        if FileAccessMetadata.needsLocalRead {
            for url in urls { access[url] = Self.access(for: url) }
        }
        let signature = Self.signature(of: urls, access: access)
        guard signature != unlessUnchanged else { return nil }
        return FolderListing(items: urls.map { FileItem(url: $0, access: access[$0]) }, signature: signature)
    }

    @concurrent
    func item(_ reference: FileReference) async throws -> FileItem {
        guard Self.exists(reference.url) else { throw CocoaError(.fileReadNoSuchFile) }
        return FileItem(url: reference.url)
    }

    @concurrent
    func create(_ target: FileReference, directory: Bool, contentsOf staged: URL?, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        let url = target.url
        if directory {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        } else if let staged {
            let workspace = LocalFileWorkspace.shared
            if workspace.supportsWorkspace(at: url.deletingLastPathComponent()) {
                let operation = try workspace.begin()
                defer { operation.end() }
                let temporary = try operation.temporary(near: url)
                defer { workspace.discard(temporary) }
                try Self.copy(staged, to: temporary, reportBytes: reportBytes)
                try FileManager.default.moveItem(at: temporary, to: url)
            } else {
                try Self.copy(staged, to: url, reportBytes: reportBytes)
            }
        } else {
            try Data().write(to: url, options: .withoutOverwriting)
        }
        return FileMutationItem(url)
    }

    @concurrent
    func replacementSnapshot(_ target: FileReference) async throws -> FileMutationItem? {
        let properties = try target.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true else { return nil }
        return try FileMutationItem(exporting: target.url)
    }

    @concurrent
    func replace(_ target: FileMutationItem, contentsOf staged: URL, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        let url = target.url
        let folder = url.deletingLastPathComponent().appending(path: ".crossbelt-\(UUID().uuidString)", directoryHint: .isDirectory)
        try target.verify()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let replacement = folder.appending(path: "replacement", directoryHint: .notDirectory)
        try Self.copy(staged, to: replacement, reportBytes: reportBytes)
        try Task.checkCancellation()
        try target.verify()
        let result = replacement.path.withCString { source in url.path.withCString { Darwin.rename(source, $0) } }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return FileMutationItem(url)
    }

    @concurrent
    func rename(_ pairs: [(URL, String)]) async throws -> FileUndoWork? {
        let plan = try BatchRenamePlan(pairs)
        if let message = plan.perform() {
            throw NSError(domain: "Crossbelt.Rename", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return plan.undoWork()
    }

    @concurrent
    func snapshot(_ reference: FileReference) async throws -> FileMutationItem {
        let item = FileMutationItem(reference.url)
        try item.verify()
        return item
    }

    @concurrent
    func trash(_ item: FileMutationItem) async throws -> FileMutationItem? {
        try item.verify()
        var result: NSURL?
        try FileManager.default.trashItem(at: item.url, resultingItemURL: &result)
        return (result as URL?).map { FileMutationItem($0) }
    }

    @concurrent
    func delete(_ item: FileMutationItem) async throws {
        let workspace = LocalFileWorkspace.shared
        try item.verify()
        guard workspace.supportsWorkspace(at: item.url.deletingLastPathComponent()) else {
            try FileManager.default.removeItem(at: item.url)
            return
        }
        let operation = try workspace.begin()
        defer { operation.end() }
        let staged = try operation.temporary(near: item.url)
        do {
            try operation.move(item.url, to: staged, expected: item.identity, completesWhenRemoved: true)
            try item.verify(at: staged)
            try FileManager.default.removeItem(at: staged)
            try operation.commit()
        } catch {
            throw operation.rollback(error)
        }
    }

    @concurrent
    func export(_ reference: FileReference, to staged: URL, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        let source = try FileMutationItem(exporting: reference.url)
        try source.verify()
        let properties = try source.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true else { throw CocoaError(.featureUnsupported) }
        try Self.copy(source.url, to: staged, reportBytes: reportBytes)
        try source.verify()
        return source
    }

    private static func copy(_ source: URL, to destination: URL, reportBytes: TransferByteReport?) throws {
        if let reportBytes {
            try TransferEngine.copyRegularFile(source, to: destination, workspace: .shared, cancelled: { Task.isCancelled }) { total, _ in
                reportBytes(total)
            }
        } else {
            try FileManager.default.copyItem(at: source, to: destination)
        }
    }
}
