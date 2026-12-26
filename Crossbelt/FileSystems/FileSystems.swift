import Foundation

/// A provider owns one URL authority, e.g. memory://workspace/. Never resolve a
/// path without its provider, including when coalescing directory reads.
nonisolated struct FileReference: Hashable, Sendable {
    let url: URL

    init(_ url: URL) { self.url = url }

    var root: URL? {
        if url.isFileURL { return LocalFileSystem.rootURL }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              parts.scheme != nil, parts.host != nil, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path.hasPrefix("/") else { return nil }
        parts.path = "/"
        return parts.url
    }

    var path: String {
        if url.isFileURL { return url.standardizedFileURL.path }
        let path = url.path
        if path.isEmpty { return "/" }
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    var displayPath: String { url.isFileURL ? url.path : url.absoluteString }

    var directoryURL: URL {
        guard !url.isFileURL, !url.hasDirectoryPath, var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        parts.percentEncodedPath += "/"
        return parts.url ?? url
    }

    var parentDirectory: URL { FileReference(url.deletingLastPathComponent()).directoryURL }

    func sameLocation(as other: URL) -> Bool {
        guard let root, root == FileReference(other).root else { return false }
        return path == FileReference(other).path
    }
}

nonisolated enum FileOperation: CaseIterable, Sendable {
    case list, listTree, read, write, createFile, createDirectory, createLink, rename, renameBatch, delete, trash, copy, move
}

nonisolated struct SynchronizationFeatures: OptionSet, Sendable {
    let rawValue: Int

    static let nativeTransfers = Self(rawValue: 1 << 0)
    static let directoryScan = Self(rawValue: 1 << 1)
    static let suggestDateOnlyUpdates = Self(rawValue: 1 << 2)
}

/// Cumulative bytes transferred by one read or write operation.
typealias TransferByteReport = @Sendable (Int64) -> Void

nonisolated struct FileTransferProgress: Sendable {
    let planFolder: @Sendable (Int64) -> Void
    let adjustSize: @Sendable (Int64) -> Void
    let advance: @Sendable (Int64) -> Void
}

nonisolated struct ReviewedFileCopy: Sendable {
    struct Metadata: Codable, Sendable {
        let size: Int64
        let modified: Date
        let providerVersion: String?

        func matches(_ item: FileItem) -> Bool {
            guard !item.isDirectory, !item.isLink, !item.isPackage, item.size == size else { return false }
            if let providerVersion {
                // S3 listings and HTTP headers can use different timestamp precision.
                return providerVersion == item.providerVersion
                    && floor(modified.timeIntervalSince1970) == floor(item.modified.timeIntervalSince1970)
            }
            return item.modified == modified
        }

        func matchesHistory(_ other: Self) -> Bool {
            guard size == other.size, modified != .distantPast, other.modified != .distantPast,
                  providerVersion == other.providerVersion else { return false }
            if providerVersion != nil {
                return floor(modified.timeIntervalSince1970) == floor(other.modified.timeIntervalSince1970)
            }
            return modified == other.modified
        }

        init(size: Int64, modified: Date, providerVersion: String?) {
            self.size = size
            self.modified = modified
            self.providerVersion = providerVersion
        }

        init(_ item: FileItem) {
            self.init(size: item.size, modified: item.modified, providerVersion: item.providerVersion)
        }
    }

    let source: URL
    let sourceMetadata: Metadata
    let destination: URL
    let destinationRoot: URL
    let destinationMetadata: Metadata?
    var history: SyncHistory.Copy? = nil
    var destinationDirectory: URL { FileReference(destination).parentDirectory }
}

nonisolated struct ReviewedCopyConflict: LocalizedError {
    var errorDescription: String? { L10n.text("This file or its counterpart changed after comparison.") }
}

/// A staged file accounts for its logical size once across the read and write.
nonisolated private final class StagedFileProgress: @unchecked Sendable {
    private let lock = NSLock()
    private let report: FileTransferProgress
    private let countsRead: Bool
    private let countsWrite: Bool
    private var size: Int64
    private var done: Int64 = 0

    init(size: Int64, reservedSize: Int64, countsRead: Bool, countsWrite: Bool, report: FileTransferProgress) {
        self.size = max(0, size)
        self.countsRead = countsRead
        self.countsWrite = countsWrite
        self.report = report
        report.adjustSize(self.size - reservedSize)
    }

    func downloaded(_ bytes: Int64) {
        guard countsRead else { return }
        lock.withLock {
            if bytes > size { resize(to: bytes) }
            advance(to: countsWrite ? bytes / 2 : bytes)
        }
    }

    func beginWrite(size actualSize: Int64) {
        lock.withLock {
            resize(to: actualSize)
            if countsRead { advance(to: countsWrite ? size / 2 : size) }
        }
    }

    func uploaded(_ bytes: Int64) {
        guard countsWrite else { return }
        lock.withLock {
            let written = max(0, min(bytes, size))
            advance(to: countsRead ? size / 2 + (written - written / 2) : written)
        }
    }

    func finish() {
        lock.withLock { advance(to: size) }
    }

    private func resize(to value: Int64) {
        guard size != value else { return }
        report.adjustSize(value - size)
        size = value
    }

    private func advance(to value: Int64) {
        guard value > done else { return }
        report.advance(value - done)
        done = value
    }
}

/// The destination may already contain data from this attempt.
nonisolated struct PartialTransferError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

nonisolated struct DirectoryWalkError: LocalizedError {
    let directory: URL
    let relativePath: String
    let reason: String
    var errorDescription: String? {
        L10n.format("Could not read folder “%@”. %@", FileReference(directory).path, reason)
    }
}

nonisolated protocol TransferWriter: Sendable {
    func item(_ reference: FileReference) async throws -> FileItem

    /// Create a new node exclusively. An existing destination must never be replaced.
    func create(_ target: FileReference, directory: Bool, contentsOf staged: URL?, reportBytes: TransferByteReport?) async throws -> FileMutationItem
    func replacementSnapshot(_ target: FileReference) async throws -> FileMutationItem?
    func replace(_ target: FileMutationItem, contentsOf staged: URL, reportBytes: TransferByteReport?) async throws -> FileMutationItem
    func confirmsPublishedVersion(_ written: FileMutationItem, of item: FileItem) async throws -> Bool
}

nonisolated protocol FileWriteBatch: TransferWriter {
    var moveSources: [URL: FileMutationItem] { get async }
    func retain(_ copy: LocalFileWorkspace.ExportedCopy, moving source: FileMutationItem?) async
    func commit() async throws
}

nonisolated protocol BatchWritingProvider: FileSystemProvider {
    func beginWriteBatch() async throws -> any FileWriteBatch
}

nonisolated protocol BatchDeletingProvider: FileSystemProvider {
    func delete(_ items: [FileMutationItem]) async throws
}

nonisolated struct FileSystemContainerPresentation: Sendable {
    let icon: String
    let closeTitle: String
    let readOnlyTitle: String
    let deleteEntryFormat: String
}

nonisolated struct StagedFilePresentation: Sendable {
    var opensReadOnly = false
    var prepareTitle: String?
    var saveTitle: String?
    var saveFailureFormat = "Couldn’t upload %@. %@ The local copy is at %@."
}

/// Capabilities must be cheap to query from menus. Providers enforce their
/// actual access rights again during I/O. Directory URLs carry a trailing slash.
nonisolated protocol FileSystemProvider: TransferWriter {
    var root: URL { get }
    func capabilities(at reference: FileReference) -> Set<FileOperation>
    func list(_ directory: FileReference, hidden: Bool, unlessUnchanged: Int?) async throws -> FolderListing?
    var searchFeatures: FileSearchFeatures { get }
    @MainActor func search(_ query: SavedSearch, at directory: FileReference, using fileSystems: FileSystems,
                           showHidden: Bool, filesOnly: Bool) -> AsyncStream<FileSearchBatch>
    var synchronizationFeatures: SynchronizationFeatures { get }
    func synchronizationIdentity(at reference: FileReference) -> SyncFolderIdentity?
    func nativeURL(at reference: FileReference) -> URL?
    func scanForComparison(_ directory: FileReference, scope: FolderScanScope) async throws -> FolderAnalysis.ComparisonListing?
    func isComparableFile(_ item: FileItem) throws -> Bool
    func makeLink(to source: URL, in directory: FileReference, kind: LocalLinkKind, useSuffix: Bool) async throws -> FileMutationItem
    var containerPresentation: FileSystemContainerPresentation? { get }
    func stagedFilePresentation(at reference: FileReference) -> StagedFilePresentation
    func rename(_ pairs: [(URL, String)]) async throws -> FileUndoWork?
    func snapshot(_ reference: FileReference) async throws -> FileMutationItem
    func trash(_ item: FileMutationItem) async throws -> FileMutationItem?
    func delete(_ item: FileMutationItem) async throws

    /// Export a regular file to a fresh local path and return the source version
    /// that was read. A move must condition deletion on that version.
    func export(_ reference: FileReference, to staged: URL, reportBytes: TransferByteReport?) async throws -> FileMutationItem
}

extension FileSystemProvider {
    nonisolated var searchFeatures: FileSearchFeatures { [.name, .subfolders] }
    @MainActor func search(_ query: SavedSearch, at directory: FileReference, using fileSystems: FileSystems,
                           showHidden: Bool, filesOnly: Bool) -> AsyncStream<FileSearchBatch> {
        query.listedResults(in: directory.url, using: fileSystems, showHidden: showHidden, filesOnly: filesOnly)
    }

    nonisolated var synchronizationFeatures: SynchronizationFeatures { [] }
    nonisolated func synchronizationIdentity(at reference: FileReference) -> SyncFolderIdentity? { nil }
    nonisolated func nativeURL(at reference: FileReference) -> URL? { nil }
    nonisolated func scanForComparison(_ directory: FileReference, scope: FolderScanScope) async throws
        -> FolderAnalysis.ComparisonListing? { nil }
    nonisolated func isComparableFile(_ item: FileItem) throws -> Bool { !item.isDirectory && !item.isLink }
    nonisolated func makeLink(to source: URL, in directory: FileReference, kind: LocalLinkKind,
                              useSuffix: Bool) async throws -> FileMutationItem { throw CocoaError(.featureUnsupported) }
    nonisolated var containerPresentation: FileSystemContainerPresentation? { nil }
    nonisolated func stagedFilePresentation(at reference: FileReference) -> StagedFilePresentation { .init() }

    func replacementSnapshot(_ target: FileReference) async throws -> FileMutationItem? { nil }
    func replace(_ target: FileMutationItem, contentsOf staged: URL, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        throw CocoaError(.featureUnsupported)
    }
    func snapshot(_ reference: FileReference) async throws -> FileMutationItem { throw CocoaError(.featureUnsupported) }
    func create(_ target: FileReference, directory: Bool, contentsOf staged: URL?, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        throw CocoaError(.featureUnsupported)
    }
    func rename(_ pairs: [(URL, String)]) async throws -> FileUndoWork? { throw CocoaError(.featureUnsupported) }
    func trash(_ item: FileMutationItem) async throws -> FileMutationItem? { throw CocoaError(.featureUnsupported) }
    func delete(_ item: FileMutationItem) async throws { throw CocoaError(.featureUnsupported) }
    func export(_ reference: FileReference, to staged: URL) async throws -> FileMutationItem {
        try await export(reference, to: staged, reportBytes: nil)
    }
    func export(_ reference: FileReference, to staged: URL, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        throw CocoaError(.featureUnsupported)
    }
}

extension TransferWriter {
    nonisolated func confirmsPublishedVersion(_ written: FileMutationItem, of item: FileItem) async throws -> Bool {
        guard let version = item.providerVersion else { return true }
        return version == written.version
    }

    func create(_ target: FileReference, directory: Bool, contentsOf staged: URL?) async throws -> FileMutationItem {
        try await create(target, directory: directory, contentsOf: staged, reportBytes: nil)
    }
}

nonisolated final class FileSystems: @unchecked Sendable {
    nonisolated private struct Registration: Sendable {
        let provider: any FileSystemProvider
        let backingItem: URL?
    }

    static let shared = FileSystems()
    private let lock = NSLock()
    private var providers: [URL: Registration] = [LocalFileSystem.rootURL: Registration(provider: LocalFileSystem(), backingItem: nil)]
    // Queued commands carry the source URL. A later connection must get a fresh authority.
    private var retiredRoots: Set<URL> = []
    let reads = FolderReadCoordinator()
    private let fileMetadataCache = FileMetadataCache()

    init(additional: [any FileSystemProvider] = []) {
        for provider in additional {
            let registered = register(provider)
            precondition(registered)
        }
    }

    func register(_ provider: any FileSystemProvider, backedBy item: URL? = nil) -> Bool {
        let root = provider.root
        guard !root.isFileURL, root == FileReference(root).root else { return false }
        let backingRoot = item.flatMap { FileReference($0).root }
        lock.lock()
        defer { lock.unlock() }
        guard providers[root] == nil, !retiredRoots.contains(root) else { return false }
        if item != nil {
            guard let backingRoot, providers[backingRoot] != nil else { return false }
        }
        providers[root] = Registration(provider: provider, backingItem: item)
        return true
    }

    func unregister(_ root: URL) -> Bool {
        guard !root.isFileURL else { return false }
        lock.lock()
        let removed = providers.removeValue(forKey: root)
        if removed != nil { retiredRoots.insert(root) }
        lock.unlock()
        return removed != nil
    }

    private func registration(for url: URL) -> Registration? {
        guard let root = FileReference(url).root else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return providers[root]
    }

    private func provider(for url: URL) -> (any FileSystemProvider)? { registration(for: url)?.provider }

    func nativeURL(at url: URL) -> URL? {
        provider(for: url)?.nativeURL(at: FileReference(url))
    }

    func fileMetadata(for item: FileItem, requiring fields: Set<FileMetadataField>,
                      priority: FileMetadataPriority = .background) async -> FileContentMetadata {
        await fileMetadata(for: [item], requiring: fields, priority: priority)[item.url] ?? [:]
    }

    func fileMetadata(for items: [FileItem], requiring fields: Set<FileMetadataField>,
                      priority: FileMetadataPriority = .background) async -> [URL: FileContentMetadata] {
        guard !fields.isEmpty else { return [:] }
        let requests = items.compactMap { item -> NativeMetadataRequest? in
            guard !item.isDirectory, !item.isLink,
                  let provider = provider(for: item.url) as? any FileMetadataProvider,
                  let source = provider.metadataSource(at: item.reference),
                  !source.fields.isDisjoint(with: fields) else { return nil }
            return NativeMetadataRequest(item: item, provider: provider, source: source)
        }
        let batches = Dictionary(grouping: requests, by: \.sourceID)
        return await withTaskGroup(of: [URL: FileContentMetadata].self) { tasks in
            for (id, batch) in batches {
                guard let request = batch.first else { continue }
                let extractor = FileMetadataExtractor(id: id) { items, emit in
                    for item in items {
                        guard let fields = await request.provider.readFileMetadata(at: item.reference, source: request.source)
                        else { continue }
                        await emit((item.url, Dictionary(uniqueKeysWithValues: fields.map { ($0.key.rawValue, $0.value) })))
                    }
                }
                tasks.addTask {
                    let results = await self.fileMetadataCache.metadata(for: batch.map(\.item), using: extractor,
                                                                         priority: priority)
                    return results.mapValues { fields in
                        let pairs = fields.compactMap { name, value in FileMetadataField(rawValue: name).map { ($0, value) } }
                        return Dictionary(uniqueKeysWithValues: pairs)
                    }
                }
            }
            var results: [URL: FileContentMetadata] = [:]
            for await batch in tasks { results.merge(batch) { _, latest in latest } }
            return results
        }
    }

    private struct NativeMetadataRequest: Sendable {
        let item: FileItem
        let provider: any FileMetadataProvider
        let source: BuiltInMetadataSource

        var sourceID: FileMetadataExtractor.ID { .native(root: provider.root, source: source) }
    }

    func fileMetadata(for items: [FileItem], using source: MetadataSourceDefinition, helpers: String,
                      priority: FileMetadataPriority = .background) async -> FileMetadataExtractor.Results {
        var results: FileMetadataExtractor.Results = [:]
        for await update in await fileMetadataUpdates(for: items, using: source, helpers: helpers, priority: priority) {
            results[update.url] = update.fields
        }
        return Task.isCancelled ? [:] : results
    }

    func readyFileMetadata(for item: FileItem, source: FileMetadataExtractor.ID) -> FileMetadataExtractor.Fields? {
        fileMetadataCache.readyFields(for: item, source: source)
    }

    func fileMetadataUpdates(for items: [FileItem], using source: MetadataSourceDefinition, helpers: String,
                             priority: FileMetadataPriority, debounceMisses: Bool = false,
                             cancelUnsharedReads: Bool = false,
                             activity: AsyncStream<Void>.Continuation? = nil) async -> AsyncStream<FileMetadataExtractor.Update> {
        let localFiles = items.filter { $0.url.isFileURL && !$0.isDirectory && !$0.isLink }
        return await fileMetadataCache.updates(for: localFiles, using: MetadataSourceScript.extractor(for: source, helpers: helpers),
                                               priority: priority, debounceMisses: debounceMisses,
                                               cancelUnsharedReads: cancelUnsharedReads, activity: activity)
    }

    func invalidateFileMetadata(at urls: Set<URL>) async {
        await fileMetadataCache.invalidate(urls)
    }

    func nativeURLs(for urls: some Sequence<URL>) -> [URL]? {
        var result: [URL] = []
        for url in urls {
            guard let native = nativeURL(at: url) else { return nil }
            result.append(native)
        }
        return result
    }

    func makeLink(to source: URL, in directory: URL, kind: LocalLinkKind, useSuffix: Bool) async throws -> FileMutationItem {
        guard let native = nativeURL(at: source) else { throw CocoaError(.featureUnsupported) }
        return try await require(.createLink, at: directory).makeLink(to: native, in: FileReference(directory), kind: kind, useSuffix: useSuffix)
    }

    func prepareNativeTransferDirectory(_ directory: URL) throws {
        guard let native = nativeURL(at: directory) else { throw CocoaError(.featureUnsupported) }
        try FileManager.default.createDirectory(at: native, withIntermediateDirectories: true)
    }

    func synchronizationFeatures(at url: URL) -> SynchronizationFeatures {
        provider(for: url)?.synchronizationFeatures ?? []
    }

    func usesNativeTransfer(from source: URL, to destination: URL) -> Bool {
        synchronizationFeatures(at: source).contains(.nativeTransfers)
            && synchronizationFeatures(at: destination).contains(.nativeTransfers)
    }

    func synchronizationIdentity(at url: URL) -> SyncFolderIdentity? {
        provider(for: url)?.synchronizationIdentity(at: FileReference(url))
    }

    func comparisonListing(at root: URL, scope: FolderScanScope, preferScan: Bool) async throws
        -> FolderAnalysis.ComparisonListing {
        let provider = try require(.listTree, at: root)
        if preferScan, let result = try await provider.scanForComparison(FileReference(root), scope: scope) {
            return result
        }
        var result = FolderAnalysis.ComparisonListing()
        try await walkDirectory(root, recursive: scope.includesSubfolders, hidden: scope.includesHidden,
                                onUnreadableDirectory: { result.readErrors[$0.relativePath] = $0 }) { folder, items in
            let prefix = folder.isEmpty ? "" : folder + "/"
            for item in items {
                try Task.checkCancellation()
                let path = prefix + item.name
                if item.isDirectory {
                    if scope.includesSubfolders { result.folders.insert(path) }
                } else if try provider.isComparableFile(item) {
                    result.files[path] = .init(url: item.url, size: item.size, date: item.modified, providerVersion: item.providerVersion)
                }
            }
            return true
        }
        return result
    }

    func searchFeatures(at url: URL) -> FileSearchFeatures {
        guard let provider = provider(for: url), provider.capabilities(at: FileReference(url)).contains(.listTree) else {
            return []
        }
        return provider.searchFeatures
    }

    @MainActor
    func search(_ query: SavedSearch, in root: URL, showHidden: Bool,
                filesOnly: Bool = false, metadata context: MetadataSearch.Context? = nil) -> AsyncStream<FileSearchBatch> {
        let features = searchFeatures(at: root)
        guard !features.isEmpty, let provider = provider(for: root) else {
            return AsyncStream { continuation in
                continuation.yield(FileSearchBatch(items: [], folders: 0, error: CocoaError(.featureUnsupported).localizedDescription))
                continuation.finish()
            }
        }
        let query = query.using(features)
        if query.metadataFilters.isEmpty {
            return provider.search(query, at: FileReference(root), using: self, showHidden: showHidden, filesOnly: filesOnly)
        }
        if features.contains(.metadata), !query.searchesWholeMac, let context,
           let metadata = MetadataSearch(conditions: query.metadataFilters, context: context, fileSystems: self) {
            return query.results(showHidden: showHidden, metadata: metadata, filesOnly: filesOnly)
        }
        let message = features.contains(.metadata) && !query.searchesWholeMac
            ? L10n.text("A metadata condition is incomplete or its field is unavailable.")
            : L10n.text("Metadata filters are available for folder searches on mounted file systems.")
        return AsyncStream { continuation in
            continuation.yield(FileSearchBatch(items: [], folders: 0, error: message))
            continuation.finish()
        }
    }

    func backingItem(for url: URL) -> URL? { registration(for: url)?.backingItem }

    func containerRoot(backedBy item: URL) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        return providers.first { _, registration in
            registration.provider.containerPresentation != nil
                && registration.backingItem.map(FileReference.init)?.sameLocation(as: item) == true
        }?.key
    }

    func containerPresentation(at url: URL) -> FileSystemContainerPresentation? {
        guard let registration = registration(for: url), registration.backingItem != nil else { return nil }
        return registration.provider.containerPresentation
    }

    func stagedFilePresentation(at url: URL) -> StagedFilePresentation {
        provider(for: url)?.stagedFilePresentation(at: FileReference(url)) ?? .init()
    }

    func connectedProvider(at url: URL) -> (any RemoteConnectionProvider)? {
        provider(for: url) as? any RemoteConnectionProvider
    }

    func writeBatchRoot(at url: URL) -> URL? {
        (provider(for: url) as? any BatchWritingProvider)?.root
    }

    func deletionBatchRoot(at url: URL) -> URL? {
        (provider(for: url) as? any BatchDeletingProvider)?.root
    }

    func beginWriteBatch(at url: URL) async throws -> any FileWriteBatch {
        guard let provider = try require(.write, at: url) as? any BatchWritingProvider else {
            throw CocoaError(.featureUnsupported)
        }
        return try await provider.beginWriteBatch()
    }

    func handles(_ url: URL) -> Bool { provider(for: url) != nil }

    func allows(_ operation: FileOperation, at url: URL) -> Bool {
        provider(for: url)?.capabilities(at: FileReference(url)).contains(operation) == true
    }

    func canDeleteWithoutTrash(_ urls: Set<URL>) -> Bool {
        !urls.isEmpty && urls.allSatisfy { !allows(.trash, at: $0) && allows(.delete, at: $0) }
    }

    func canOpen(_ item: FileItem) -> Bool {
        if item.isDirectory { return allows(.list, at: item.url) }
        if nativeURL(at: item.url) != nil { return allows(.read, at: item.url) }
        return remoteEditor(for: item) != nil || (stagedFilePresentation(at: item.url).opensReadOnly && canPreview(item))
    }

    func canOpenInApplication(_ items: [FileItem]) -> Bool {
        !items.isEmpty && items.allSatisfy {
            (!$0.isDirectory || nativeURL(at: $0.url) != nil) && canOpen($0)
        }
    }

    func canPreview(_ item: FileItem) -> Bool {
        allows(.read, at: item.url) && (nativeURL(at: item.url) != nil || (!item.isDirectory && Self.canStage(item)))
    }

    func remoteEditor(for item: FileItem) -> (any RemoteFileEditor)? {
        guard !item.isDirectory, Self.canStage(item), let provider = provider(for: item.url) as? any RemoteFileEditor,
              provider.isConnected, provider.canEditStagedFile(at: item.reference) else { return nil }
        return provider
    }

    func stageRemoteFile(_ item: FileItem, in workspace: LocalFileWorkspace) async throws -> (LocalFileWorkspace.ExportedCopy, FileMutationItem) {
        guard nativeURL(at: item.url) == nil, canPreview(item), Self.validName(item.name) else {
            throw CocoaError(.featureUnsupported)
        }
        let provider = try require(.read, at: item.url)
        let operation = try workspace.beginExport()
        defer { operation.end() }
        let copy = LocalFileWorkspace.ExportedCopy(url: try operation.exportFile(named: item.name), owner: workspace)
        let snapshot = try await provider.export(item.reference, to: copy.url)
        try Task.checkCancellation()
        guard snapshot.url == item.url, handles(item.url) else { throw CocoaError(.fileReadNoSuchFile) }
        return (copy, snapshot)
    }

    func allowsTransfer(_ urls: [URL], to directory: URL?, move: Bool, knownItems: [FileItem] = []) -> Bool {
        guard !urls.isEmpty else { return false }
        if let directory, !allows(.write, at: directory) { return false }
        guard knownItems.allSatisfy({ item in
            (nativeURL(at: item.url) != nil && (directory.map { nativeURL(at: $0) != nil } ?? true)) || Self.canStage(item)
        }) else { return false }
        return urls.allSatisfy { url in
            guard allows(.read, at: url), allows(move ? .move : .copy, at: url),
                  !move || allows(.delete, at: url) else { return false }
            if url.hasDirectoryPath {
                guard allows(.list, at: url) else { return false }
                // A portable directory move needs a conditional tree delete.
                if move && (nativeURL(at: url) == nil || directory.map { nativeURL(at: $0) == nil } == true) { return false }
            }
            guard let directory else { return true }
            guard allows(url.hasDirectoryPath ? .createDirectory : .createFile, at: directory) else { return false }
            if FileReference(url).root == FileReference(directory).root {
                let source = FileReference(url).path
                let destination = FileReference(directory).path
                if source == "/" || destination == source || destination.hasPrefix(source + "/") { return false }
                if move && FileReference(url.deletingLastPathComponent()).sameLocation(as: directory) { return false }
            }
            return true
        }
    }

    private static func canStage(_ item: FileItem) -> Bool { !item.isLink && !item.isPackage }

    private func require(_ operation: FileOperation, at url: URL) throws -> any FileSystemProvider {
        guard let provider = provider(for: url), allows(operation, at: url) else { throw CocoaError(.featureUnsupported) }
        return provider
    }

    func list(_ directory: URL, hidden: Bool, unlessUnchanged: Int? = nil) async throws -> FolderListing? {
        let provider = try require(.list, at: directory)
        let listing = try await provider.list(FileReference(directory), hidden: hidden, unlessUnchanged: unlessUnchanged)
        guard handles(directory) else { throw CocoaError(.featureUnsupported) }
        if let listing, nativeURL(at: directory) == nil {
            // Validate child identities before any UI command or recursive copy can act on them.
            for item in listing.items {
                guard item.isDirectory == item.url.hasDirectoryPath,
                      Self.validName(item.name),
                      FileReference(item.url.deletingLastPathComponent()).sameLocation(as: directory) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
        }
        return listing
    }

    /// Walks directory listings in depth-first order without following links.
    /// The visitor receives the path of each listed directory relative to the root.
    func walkDirectory(_ root: URL, recursive: Bool, hidden: Bool,
                       onUnreadableDirectory: ((DirectoryWalkError) -> Void)? = nil,
                       visit: (String, [FileItem]) throws -> Bool) async throws {
        guard allows(.listTree, at: root) else { throw CocoaError(.featureUnsupported) }
        var pending: [(url: URL, path: String)] = [(FileReference(root).directoryURL, "")]
        while let directory = pending.popLast() {
            try Task.checkCancellation()
            let listing: FolderListing
            do {
                guard let result = try await list(directory.url, hidden: hidden) else {
                    throw CocoaError(.fileReadUnknown)
                }
                if let error = result.error {
                    throw DirectoryWalkError(directory: directory.url, relativePath: directory.path, reason: error)
                }
                listing = result
            } catch {
                try Task.checkCancellation()
                let reason = (error as? CocoaError)?.code == .fileReadNoPermission
                    ? L10n.text("Permission denied.") : error.localizedDescription
                let failure = error as? DirectoryWalkError
                    ?? DirectoryWalkError(directory: directory.url, relativePath: directory.path, reason: reason)
                guard !directory.path.isEmpty, let onUnreadableDirectory else { throw failure }
                onUnreadableDirectory(failure)
                continue
            }
            try Task.checkCancellation()
            guard try visit(directory.path, listing.items) else { return }
            if recursive {
                let prefix = directory.path.isEmpty ? "" : directory.path + "/"
                for item in listing.items.reversed() where item.expandable && !item.isLink {
                    pending.append((item.url, prefix + item.name))
                }
            }
        }
        try Task.checkCancellation()
    }

    func item(at url: URL) async throws -> FileItem {
        guard let provider = provider(for: url) else { throw CocoaError(.featureUnsupported) }
        let item = try await provider.item(FileReference(url))
        guard item.reference.sameLocation(as: url) else { throw CocoaError(.fileReadCorruptFile) }
        guard allows(item.isDirectory ? .list : .read, at: item.url) else { throw CocoaError(.fileReadNoPermission) }
        return item
    }

    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    private static var defaultFolderName: String { L10n.text("Untitled Folder") }

    func canRenameNewFolder(in directory: URL) -> Bool {
        allows(.rename, at: directory.appending(path: Self.defaultFolderName, directoryHint: .isDirectory))
    }

    func create(in directory: URL, folder: Bool, named name: String? = nil) async throws -> FileMutationItem {
        if let name, !Self.validName(name) { throw CocoaError(.fileWriteInvalidFileName) }
        let provider = try require(folder ? .createDirectory : .createFile, at: directory)
        let base = folder ? Self.defaultFolderName : "untitled"
        var suffix = 1
        while true {
            try Task.checkCancellation()
            let stem = suffix == 1 ? base : "\(base) \(suffix)"
            let fileName = name ?? (folder ? stem : stem + ".txt")
            let target = directory.appending(path: fileName, directoryHint: folder ? .isDirectory : .notDirectory)
            do {
                let created = try await provider.create(FileReference(target), directory: folder, contentsOf: nil)
                guard created.url == target else { throw CocoaError(.fileWriteUnknown) }
                return created
            } catch let error as CocoaError where error.code == .fileWriteFileExists && name == nil {
                suffix += 1
            }
        }
    }

    func rename(_ pairs: [(URL, String)]) async throws -> FileUndoWork? {
        guard let first = pairs.first else { return nil }
        let provider = try require(.rename, at: first.0)
        guard pairs.allSatisfy({ FileReference($0.0).root == provider.root && allows(.rename, at: $0.0)
            && (pairs.count == 1 || allows(.renameBatch, at: $0.0)) }) else {
            throw CocoaError(.featureUnsupported)
        }
        guard pairs.allSatisfy({ Self.validName($0.1) }) else { throw CocoaError(.fileWriteInvalidFileName) }
        return try await provider.rename(pairs)
    }

    func snapshot(_ url: URL, for operation: FileOperation) async throws -> FileMutationItem {
        let item = try await require(operation, at: url).snapshot(FileReference(url))
        guard item.url == url, nativeURL(at: url) != nil || item.version != nil else { throw CocoaError(.fileReadCorruptFile) }
        return item
    }

    func trash(_ item: FileMutationItem) async throws -> FileMutationItem? {
        try await require(.trash, at: item.url).trash(item)
    }

    func delete(_ item: FileMutationItem) async throws {
        try await require(.delete, at: item.url).delete(item)
    }

    func deleteBatch(_ items: [FileMutationItem]) async throws {
        guard let first = items.first,
              let provider = try require(.delete, at: first.url) as? any BatchDeletingProvider,
              items.allSatisfy({ FileReference($0.url).root == provider.root && allows(.delete, at: $0.url) }) else {
            throw CocoaError(.featureUnsupported)
        }
        try await provider.delete(items)
    }

    private func writeTransferTarget(_ target: URL, duplicating: Bool, cancelled: @Sendable () -> Bool,
                                     write: (URL) async throws -> FileMutationItem) async throws -> FileMutationItem {
        var suffix = 2
        while true {
            guard !cancelled(), handles(target) else { throw CancellationError() }
            try Task.checkCancellation()
            let candidate = duplicating ? sibling(of: target, suffix: suffix) : target
            do {
                let written = try await write(candidate)
                guard written.url == candidate else { throw CocoaError(.fileWriteUnknown) }
                return written
            } catch let error as CocoaError where duplicating && error.code == .fileWriteFileExists {
                suffix += 1
            }
        }
    }

    private func sibling(of target: URL, suffix: Int) -> URL {
        let parent = target.deletingLastPathComponent()
        let stem = target.deletingPathExtension().lastPathComponent
        let ext = target.pathExtension
        let name = ext.isEmpty ? "\(stem) \(suffix)" : "\(stem) \(suffix).\(ext)"
        return parent.appending(path: name, directoryHint: target.hasDirectoryPath ? .isDirectory : .notDirectory)
    }

    private enum TransferDestination {
        case create(URL, duplicate: Bool)
        case replace(FileMutationItem)
        case merge(URL)
        case skip
    }

    private struct TransferPlan {
        let url: URL
        let size: Int64
        let children: [TransferPlan]?
    }

    @concurrent
    func folderSize(at url: URL) async throws -> Int64 {
        if let native = nativeURL(at: url) { return FileTools.size(of: native) }
        let folder = FileItem(reference: FileReference(url), isDirectory: true)
        return try await scanFolderTree(of: folder, workspace: .shared, keepingCopyPlan: false, cancelled: { false }).size
    }

    private func scanFolderTree(of item: FileItem, workspace: LocalFileWorkspace, keepingCopyPlan: Bool,
                                cancelled: @Sendable () -> Bool) async throws -> TransferPlan {
        guard !cancelled() else { throw CancellationError() }
        try Task.checkCancellation()
        if keepingCopyPlan, !Self.canStage(item) || !Self.validName(item.name) { throw CocoaError(.featureUnsupported) }
        guard item.isDirectory else { return TransferPlan(url: item.url, size: max(0, item.size), children: nil) }
        guard let listing = try await list(item.url, hidden: true), listing.error == nil else {
            throw CocoaError(.fileReadUnknown)
        }
        var children: [TransferPlan] = []
        var size: Int64 = 0
        for child in listing.items where !workspace.isServiceDirectory(child.url) {
            if !keepingCopyPlan && child.isLink { continue }
            let plan = try await scanFolderTree(of: child, workspace: workspace, keepingCopyPlan: keepingCopyPlan, cancelled: cancelled)
            let (total, overflow) = size.addingReportingOverflow(plan.size)
            guard !overflow else { throw CocoaError(.fileReadCorruptFile) }
            size = total
            if keepingCopyPlan { children.append(plan) }
        }
        return TransferPlan(url: item.url, size: size, children: keepingCopyPlan ? children : nil)
    }

    private func existingItem(at url: URL, using writer: any TransferWriter) async throws -> FileItem? {
        do { return try await writer.item(FileReference(url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return nil }
    }

    private func chooseDestination(for item: FileItem, at target: URL, using writer: any TransferWriter, duplicating: Bool,
                                   resolveConflict: (@Sendable (ConflictInfo) async -> ConflictChoice)?) async throws -> TransferDestination {
        if duplicating { return .create(target, duplicate: true) }
        guard let resolveConflict, let existing = try await existingItem(at: target, using: writer) else {
            return .create(target, duplicate: false)
        }
        let replacement: FileMutationItem?
        if !item.isDirectory, Self.canStage(existing), !existing.isDirectory {
            replacement = try? await writer.replacementSnapshot(existing.reference)
        } else {
            replacement = nil
        }
        try Task.checkCancellation()
        let info = ConflictInfo(src: item.url, dst: existing.url, srcIsDir: item.isDirectory, dstIsDir: existing.isDirectory,
                                srcSize: item.size, dstSize: existing.size, srcDate: item.modified, dstDate: existing.modified,
                                replacementIsUndoable: false, canReplace: replacement != nil)
        let choice = await resolveConflict(info)
        try Task.checkCancellation()
        switch choice {
        case .replace:
            guard let replacement else { throw CocoaError(.featureUnsupported) }
            return .replace(replacement)
        case .keepBoth:
            var suffix = 2
            while true {
                try Task.checkCancellation()
                let candidate = sibling(of: target, suffix: suffix)
                if try await existingItem(at: candidate, using: writer) == nil { return .create(candidate, duplicate: false) }
                suffix += 1
            }
        case .merge:
            guard item.isDirectory, existing.isDirectory, Self.canStage(existing) else { throw CocoaError(.featureUnsupported) }
            return .merge(existing.reference.directoryURL)
        case .skip: return .skip
        case .stop: throw CancellationError()
        }
    }

    private func publishFile(_ staged: URL, from item: FileItem, destination: TransferDestination, using writer: any TransferWriter,
                             resolveConflict: (@Sendable (ConflictInfo) async -> ConflictChoice)?,
                             cancelled: @Sendable () -> Bool, reportBytes: TransferByteReport?) async throws -> FileMutationItem? {
        var next = destination
        while true {
            guard !cancelled() else { throw CancellationError() }
            try Task.checkCancellation()
            switch next {
            case .create(let target, let duplicate):
                do {
                    let written = try await writeTransferTarget(target, duplicating: duplicate, cancelled: cancelled) { output in
                        try await writer.create(FileReference(output), directory: false, contentsOf: staged, reportBytes: reportBytes)
                    }
                    return written
                } catch let error as CocoaError where error.code == .fileWriteFileExists && resolveConflict != nil {
                    next = try await chooseDestination(for: item, at: target, using: writer, duplicating: false,
                                                       resolveConflict: resolveConflict)
                    if case .create(let candidate, _) = next, candidate == target { throw error }
                }
            case .replace(let existing):
                guard handles(existing.url) else { throw CancellationError() }
                let written = try await writer.replace(existing, contentsOf: staged, reportBytes: reportBytes)
                guard written.url == existing.url else { throw CocoaError(.fileWriteUnknown) }
                return written
            case .skip: return nil
            case .merge: throw CocoaError(.featureUnsupported)
            }
        }
    }

    func verifyLocalReviewedCopy(_ copy: ReviewedFileCopy) throws {
        let source = URL(fileURLWithPath: copy.source.path)
        let destination = URL(fileURLWithPath: copy.destination.path)
        guard copy.sourceMetadata.matches(FileItem(url: source, access: nil)),
              try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw ReviewedCopyConflict() }
        do {
            let values = try destination.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true, let expected = copy.destinationMetadata,
                  expected.matches(FileItem(url: destination, access: nil)) else { throw ReviewedCopyConflict() }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            guard copy.destinationMetadata == nil else { throw ReviewedCopyConflict() }
        }
    }

    @concurrent
    func recordReviewedCopy(_ copy: ReviewedFileCopy, written: FileMutationItem, checksumURL: URL,
                            verified: CopiedFileVersion? = nil, cancelled: @Sendable () -> Bool) async {
        guard let history = copy.history, written.url == copy.destination,
              copy.sourceMetadata.modified != .distantPast, !cancelled(), !Task.isCancelled,
              let writer = provider(for: written.url) else { return }
        let observed = Date()
        do {
            if let identity = written.identity {
                try FileObjectIdentity.require(identity, at: written.url)
            }
            let localURL = writer.nativeURL(at: FileReference(written.url))
            let localDestination = try localURL.map { try CopiedFileVersion.metadata(at: $0) }
            guard let item = try await existingItem(at: written.url, using: writer),
                  !item.isDirectory, !item.isLink, !item.isPackage, item.size == copy.sourceMetadata.size,
                  item.modified != .distantPast else { return }
            guard try await writer.confirmsPublishedVersion(written, of: item) else { return }
            let version = try verified ?? CopiedFileVersion(at: checksumURL, cancelled: { cancelled() || Task.isCancelled })
            guard version.metadata.size == item.size else { return }
            if let localURL, let localDestination {
                guard try CopiedFileVersion.metadata(at: localURL) == localDestination,
                      checksumURL != localURL || version.metadata == localDestination else { return }
            }
            if !cancelled(), !Task.isCancelled {
                await history.save(source: copy.sourceMetadata, destination: .init(item),
                                   checksum: version.checksum, observed: observed)
            }
        } catch {
            // A missing or changed destination cannot become a synchronization baseline.
        }
    }

    /// The local-to-local fast path uses TransferEngine for conflict UI, metadata and undo.
    /// Other providers only need to exchange one staged file at a time.
    @concurrent
    @discardableResult
    func transfer(_ source: URL, into directory: URL, move: Bool, progress: FileTransferProgress? = nil,
                  writeBatch: (any FileWriteBatch)? = nil,
                  resolveConflict: (@Sendable (ConflictInfo) async -> ConflictChoice)? = nil,
                  cancelled: @Sendable () -> Bool = { false }) async throws -> URL? {
        try await transfer(source, into: directory, move: move, plan: nil, progress: progress,
                           writeBatch: writeBatch, resolveConflict: resolveConflict, cancelled: cancelled)
    }

    @concurrent
    func transferReviewedCopy(_ copy: ReviewedFileCopy, progress: FileTransferProgress? = nil,
                              cancelled: @escaping @Sendable () -> Bool = { false }) async throws -> URL? {
        guard !cancelled() else { throw CancellationError() }
        try Task.checkCancellation()
        guard allowsTransfer([copy.source], to: copy.destinationDirectory, move: false),
              let reader = provider(for: copy.source), let writer = provider(for: copy.destinationRoot),
              FileReference(copy.destinationRoot).root == FileReference(copy.destination).root,
              !FileReference(copy.source).sameLocation(as: copy.destination),
              Self.validName(copy.destination.lastPathComponent),
              !LocalFileWorkspace.shared.isInsideServiceDirectory(copy.source),
              !LocalFileWorkspace.shared.isInsideServiceDirectory(copy.destination) else {
            throw CocoaError(.featureUnsupported)
        }
        guard let item = try await existingItem(at: copy.source, using: reader),
              item.url == copy.source, copy.sourceMetadata.matches(item) else { throw ReviewedCopyConflict() }

        do {
            return try await copyStagedFile(item, into: copy.destinationDirectory, using: reader, writer: writer,
                                            move: false, reservedSize: 0, progress: progress, writeBatch: nil,
                                            resolveConflict: nil, cancelled: cancelled, didWrite: { staged, written in
                await self.recordReviewedCopy(copy, written: written, checksumURL: staged, cancelled: cancelled)
            }) { exported in
                guard !cancelled() else { throw CancellationError() }
                try Task.checkCancellation()
                if let version = copy.sourceMetadata.providerVersion, exported.version != version {
                    throw ReviewedCopyConflict()
                }
                guard let latest = try await self.existingItem(at: copy.source, using: reader),
                      latest.url == copy.source, copy.sourceMetadata.matches(latest) else { throw ReviewedCopyConflict() }
                try await self.prepareReviewedDirectory(copy.destinationDirectory, under: copy.destinationRoot,
                                                         using: writer, createMissing: copy.destinationMetadata == nil)
                guard !cancelled(), self.handles(copy.destination) else { throw CancellationError() }
                let existing = try await self.existingItem(at: copy.destination, using: writer)
                guard let expected = copy.destinationMetadata else {
                    guard existing == nil else { throw ReviewedCopyConflict() }
                    return .create(copy.destination, duplicate: false)
                }
                guard let existing, existing.url == copy.destination, expected.matches(existing),
                      let snapshot = try await writer.replacementSnapshot(existing.reference), snapshot.url == copy.destination,
                      expected.providerVersion == nil || snapshot.version == expected.providerVersion,
                      let verified = try await self.existingItem(at: copy.destination, using: writer),
                      verified.url == copy.destination, expected.matches(verified) else { throw ReviewedCopyConflict() }
                return .replace(snapshot)
            }
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            throw ReviewedCopyConflict()
        }
    }

    private func prepareReviewedDirectory(_ directory: URL, under root: URL, using writer: any FileSystemProvider,
                                          createMissing: Bool) async throws {
        guard let path = FileReference.relativePath(of: directory, under: root) else { throw CocoaError(.featureUnsupported) }
        let start = FileReference(root).directoryURL
        var parents = [start]
        var current = start
        for component in path {
            current = current.appending(path: component, directoryHint: .isDirectory)
            parents.append(current)
        }
        for parent in parents {
            try Task.checkCancellation()
            if let item = try await existingItem(at: parent, using: writer) {
                guard item.reference.sameLocation(as: parent), item.expandable, !item.isLink else { throw ReviewedCopyConflict() }
                continue
            }
            guard createMissing, parent != start, allows(.createDirectory, at: FileReference(parent).parentDirectory) else {
                throw ReviewedCopyConflict()
            }
            do {
                let created = try await writer.create(FileReference(parent), directory: true, contentsOf: nil)
                guard FileReference(created.url).sameLocation(as: parent) else { throw CocoaError(.fileWriteUnknown) }
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                guard let item = try await existingItem(at: parent, using: writer),
                      item.reference.sameLocation(as: parent), item.expandable, !item.isLink else { throw ReviewedCopyConflict() }
            }
        }
    }

    @discardableResult
    private func transfer(_ source: URL, into directory: URL, move: Bool, plan: TransferPlan?, progress: FileTransferProgress?,
                          writeBatch: (any FileWriteBatch)?,
                          resolveConflict: (@Sendable (ConflictInfo) async -> ConflictChoice)?,
                          cancelled: @Sendable () -> Bool) async throws -> URL? {
        guard !cancelled() else { throw CancellationError() }
        try Task.checkCancellation()
        let workspace = LocalFileWorkspace.shared
        guard !workspace.isInsideServiceDirectory(source) else {
            throw CocoaError(.featureUnsupported)
        }
        guard allowsTransfer([source], to: directory, move: move),
              let reader = provider(for: source), let destinationProvider = provider(for: directory),
              Self.validName(source.lastPathComponent) else { throw CocoaError(.featureUnsupported) }
        let writer: any TransferWriter = writeBatch.map { $0 as any TransferWriter } ?? destinationProvider
        let item = try await reader.item(FileReference(source))
        guard item.url == source, item.name == source.lastPathComponent, Self.canStage(item),
              !item.isDirectory || !move,
              allows(item.isDirectory ? .createDirectory : .createFile, at: directory) else {
            throw CocoaError(.featureUnsupported)
        }
        if let plan, item.isDirectory != (plan.children != nil) {
            throw CocoaError(.fileReadCorruptFile)
        }
        let target = directory.appending(path: source.lastPathComponent, directoryHint: item.isDirectory ? .isDirectory : .notDirectory)
        let duplicating = !move && FileReference(source.deletingLastPathComponent()).sameLocation(as: directory)
        let destination = try await chooseDestination(for: item, at: target, using: writer, duplicating: duplicating,
                                                      resolveConflict: resolveConflict)
        if case .skip = destination {
            if let plan { progress?.adjustSize(-plan.size) }
            return nil
        }
        guard !cancelled() else { throw CancellationError() }
        if item.isDirectory {
            let folderPlan: TransferPlan
            if let plan { folderPlan = plan }
            else {
                folderPlan = try await scanFolderTree(of: item, workspace: workspace, keepingCopyPlan: true, cancelled: cancelled)
                progress?.planFolder(folderPlan.size)
            }
            guard let children = folderPlan.children else { throw CocoaError(.fileReadCorruptFile) }
            if case .merge(let existing) = destination {
                var merged = false
                for child in children {
                    if try await transfer(child.url, into: existing, move: false, plan: child, progress: progress,
                                          writeBatch: writeBatch, resolveConflict: resolveConflict, cancelled: cancelled) != nil {
                        merged = true
                    }
                }
                return merged ? existing : nil
            }
            guard case .create(let target, let duplicating) = destination else { throw CocoaError(.featureUnsupported) }
            // On a local destination, publish the complete tree in one rename.
            // A provider with create-only access may retain a partial tree.
            let stageLocally = workspace.supportsWorkspace(at: directory)
            let operation = try (stageLocally ? workspace.begin() : nil)
            defer { operation?.end() }
            let initialTarget = try operation?.temporary(near: target, directory: true) ?? target
            let created = try await writeTransferTarget(initialTarget, duplicating: duplicating && !stageLocally, cancelled: cancelled) { output in
                try await writer.create(FileReference(output), directory: true, contentsOf: nil)
            }
            do {
                for child in children {
                    try await transfer(child.url, into: created.url, move: false, plan: child, progress: progress,
                                       writeBatch: writeBatch, resolveConflict: resolveConflict, cancelled: cancelled)
                }
                if stageLocally {
                    try created.verify()
                    let published = try await writeTransferTarget(target, duplicating: duplicating, cancelled: cancelled) { output in
                        try FileManager.default.moveItem(at: created.url, to: output)
                        return FileMutationItem(output)
                    }
                    return published.url
                }
                return created.url
            } catch {
                if writeBatch != nil { throw error }
                if stageLocally {
                    if let identity = created.identity { workspace.discard(created.url, expected: identity) }
                    throw error
                }
                let message = L10n.format("%@ A partial folder may remain at %@.", "\(error.localizedDescription)", "\(created.url.absoluteString)")
                throw PartialTransferError(message: message)
            }
        }

        return try await copyStagedFile(item, into: directory, using: reader, writer: writer, move: move,
                                        reservedSize: plan?.size ?? 0, progress: progress, writeBatch: writeBatch,
                                        resolveConflict: resolveConflict, cancelled: cancelled) { _ in destination }
    }

    private func copyStagedFile(_ item: FileItem, into directory: URL, using reader: any FileSystemProvider,
                                writer: any TransferWriter, move: Bool, reservedSize: Int64, progress: FileTransferProgress?,
                                writeBatch: (any FileWriteBatch)?,
                                resolveConflict: (@Sendable (ConflictInfo) async -> ConflictChoice)?,
                                cancelled: @Sendable () -> Bool,
                                didWrite: ((URL, FileMutationItem) async -> Void)? = nil,
                                selectDestination: (FileMutationItem) async throws -> TransferDestination) async throws -> URL? {
        let source = item.url
        let workspace = LocalFileWorkspace.shared
        let operation = try workspace.beginExport()
        defer { operation.end() }
        let staged = try operation.exportFile()
        let copy = writeBatch.map { _ in LocalFileWorkspace.ExportedCopy(url: staged, owner: workspace) }
        defer { if copy == nil { workspace.discard(staged) } }
        let countsRead = nativeURL(at: source) == nil
        let countsWrite = nativeURL(at: directory) == nil || !countsRead
        let meter = progress.map {
            StagedFileProgress(size: item.size, reservedSize: reservedSize, countsRead: countsRead, countsWrite: countsWrite, report: $0)
        }
        let reportRead = countsRead ? meter.map { meter -> TransferByteReport in { meter.downloaded($0) } } : nil
        let reportWrite = countsWrite ? meter.map { meter -> TransferByteReport in { meter.uploaded($0) } } : nil
        let snapshot = try await reader.export(item.reference, to: staged, reportBytes: reportRead)
        guard snapshot.url == source, !move || !countsRead || snapshot.version != nil else { throw CocoaError(.fileReadCorruptFile) }
        guard handles(source) else { throw CancellationError() }
        let destination = try await selectDestination(snapshot)
        if let meter {
            let size = try staged.resourceValues(forKeys: [.fileSizeKey]).fileSize
            meter.beginWrite(size: max(0, size.map { Int64($0) } ?? item.size))
        }
        guard let written = try await publishFile(staged, from: item, destination: destination, using: writer,
                                                  resolveConflict: resolveConflict, cancelled: cancelled,
                                                  reportBytes: reportWrite) else { return nil }
        if let didWrite { await didWrite(staged, written) }
        meter?.finish()
        if let writeBatch, let copy {
            await writeBatch.retain(copy, moving: move ? snapshot : nil)
        } else if move {
            try await completeMove(snapshot, to: written.url, cancelled: cancelled)
        }
        return written.url
    }

    func completeMove(_ source: FileMutationItem, to destination: URL, cancelled: @Sendable () -> Bool) async throws {
        let path = destination.isFileURL ? destination.path : destination.absoluteString
        guard !cancelled(), !Task.isCancelled else {
            throw PartialTransferError(message: L10n.format("Copied to %@. The move stopped before removing the source.", "\(path)"))
        }
        do {
            try await delete(source)
        } catch {
            throw PartialTransferError(message: L10n.format("Copied to %@. Source deletion could not be confirmed. %@", "\(path)", "\(error.localizedDescription)"))
        }
    }
}
