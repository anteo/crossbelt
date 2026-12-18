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
    case list, read, write, createFile, createDirectory, rename, delete, trash, copy, move
}

/// The destination may already contain data from this attempt.
nonisolated struct PartialTransferError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Capabilities must be cheap to query from menus. Providers enforce their
/// actual access rights again during I/O. Directory URLs carry a trailing slash.
nonisolated protocol FileSystemProvider: Sendable {
    var root: URL { get }
    func capabilities(at reference: FileReference) -> Set<FileOperation>
    func list(_ directory: FileReference, hidden: Bool, unlessUnchanged: Int?) async throws -> FolderListing?
    func item(_ reference: FileReference) async throws -> FileItem

    /// Create a new node exclusively. An existing destination must never be replaced.
    func create(_ target: FileReference, directory: Bool, contentsOf staged: URL?) async throws -> FileMutationItem
    func rename(_ pairs: [(URL, String)]) async throws -> FileUndoWork?
    func snapshot(_ reference: FileReference) async throws -> FileMutationItem
    func trash(_ item: FileMutationItem) async throws -> FileMutationItem?
    func delete(_ item: FileMutationItem) async throws

    /// Export a regular file to a fresh local path and return the source version
    /// that was read. A move must condition deletion on that version.
    func export(_ reference: FileReference, to staged: URL) async throws -> FileMutationItem
}

extension FileSystemProvider {
    func snapshot(_ reference: FileReference) async throws -> FileMutationItem { throw CocoaError(.featureUnsupported) }
    func create(_ target: FileReference, directory: Bool, contentsOf staged: URL?) async throws -> FileMutationItem {
        throw CocoaError(.featureUnsupported)
    }
    func rename(_ pairs: [(URL, String)]) async throws -> FileUndoWork? { throw CocoaError(.featureUnsupported) }
    func trash(_ item: FileMutationItem) async throws -> FileMutationItem? { throw CocoaError(.featureUnsupported) }
    func delete(_ item: FileMutationItem) async throws { throw CocoaError(.featureUnsupported) }
    func export(_ reference: FileReference, to staged: URL) async throws -> FileMutationItem {
        throw CocoaError(.featureUnsupported)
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

    func backingItem(for url: URL) -> URL? { registration(for: url)?.backingItem }

    func handles(_ url: URL) -> Bool { provider(for: url) != nil }

    func allows(_ operation: FileOperation, at url: URL) -> Bool {
        provider(for: url)?.capabilities(at: FileReference(url)).contains(operation) == true
    }

    func canDeleteWithoutTrash(_ urls: Set<URL>) -> Bool {
        !urls.isEmpty && urls.allSatisfy { !allows(.trash, at: $0) && allows(.delete, at: $0) }
    }

    func canOpen(_ item: FileItem) -> Bool {
        if item.isDirectory { return allows(.list, at: item.url) }
        return item.url.isFileURL ? allows(.read, at: item.url) : remoteEditor(for: item) != nil
    }

    func canPreview(_ item: FileItem) -> Bool {
        item.url.isFileURL || (!item.isDirectory && Self.canStage(item) && allows(.read, at: item.url))
    }

    func remoteEditor(for item: FileItem) -> (any RemoteFileEditor)? {
        guard !item.isDirectory, Self.canStage(item), let provider = provider(for: item.url) as? any RemoteFileEditor,
              provider.isConnected else { return nil }
        return provider
    }

    func stageRemoteFile(_ item: FileItem, in workspace: LocalFileWorkspace) async throws -> (LocalFileWorkspace.ExportedCopy, FileMutationItem) {
        guard !item.url.isFileURL, canPreview(item), Self.validName(item.name) else {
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
            (item.url.isFileURL && directory?.isFileURL != false) || Self.canStage(item)
        }) else { return false }
        return urls.allSatisfy { url in
            guard allows(.read, at: url), allows(move ? .move : .copy, at: url),
                  !move || allows(.delete, at: url) else { return false }
            if url.hasDirectoryPath {
                guard allows(.list, at: url) else { return false }
                // A portable directory move needs a conditional tree delete.
                if move && (!url.isFileURL || directory?.isFileURL == false) { return false }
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
        if let listing, !directory.isFileURL {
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

    func item(at url: URL) async throws -> FileItem {
        guard let provider = provider(for: url) else { throw CocoaError(.featureUnsupported) }
        let item = try await provider.item(FileReference(url))
        guard item.reference.sameLocation(as: url) else { throw CocoaError(.fileReadCorruptFile) }
        guard allows(item.isDirectory ? .list : .read, at: item.url) else { throw CocoaError(.fileReadNoPermission) }
        return item
    }

    private static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    func create(in directory: URL, folder: Bool) async throws -> FileMutationItem {
        let provider = try require(folder ? .createDirectory : .createFile, at: directory)
        let base = folder ? "Untitled Folder" : "untitled"
        var suffix = 1
        while true {
            try Task.checkCancellation()
            let stem = suffix == 1 ? base : "\(base) \(suffix)"
            let name = folder ? stem : stem + ".txt"
            let target = directory.appending(path: name, directoryHint: folder ? .isDirectory : .notDirectory)
            do {
                let created = try await provider.create(FileReference(target), directory: folder, contentsOf: nil)
                guard created.url == target else { throw CocoaError(.fileWriteUnknown) }
                return created
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                suffix += 1
            }
        }
    }

    func rename(_ pairs: [(URL, String)]) async throws -> FileUndoWork? {
        guard let first = pairs.first else { return nil }
        let provider = try require(.rename, at: first.0)
        guard pairs.allSatisfy({ FileReference($0.0).root == provider.root && allows(.rename, at: $0.0) }) else {
            throw CocoaError(.featureUnsupported)
        }
        guard pairs.allSatisfy({ Self.validName($0.1) }) else { throw CocoaError(.fileWriteInvalidFileName) }
        return try await provider.rename(pairs)
    }

    func snapshot(_ url: URL, for operation: FileOperation) async throws -> FileMutationItem {
        let item = try await require(operation, at: url).snapshot(FileReference(url))
        guard item.url == url, url.isFileURL || item.version != nil else { throw CocoaError(.fileReadCorruptFile) }
        return item
    }

    func trash(_ item: FileMutationItem) async throws -> FileMutationItem? {
        try await require(.trash, at: item.url).trash(item)
    }

    func delete(_ item: FileMutationItem) async throws {
        try await require(.delete, at: item.url).delete(item)
    }

    private func writeTransferTarget(_ target: URL, duplicating: Bool, cancelled: @Sendable () -> Bool,
                                     write: (URL) async throws -> FileMutationItem) async throws -> FileMutationItem {
        let parent = target.deletingLastPathComponent()
        let stem = target.deletingPathExtension().lastPathComponent
        let ext = target.pathExtension
        var suffix = 2
        while true {
            guard !cancelled(), handles(target) else { throw CancellationError() }
            try Task.checkCancellation()
            let name = ext.isEmpty ? "\(stem) \(suffix)" : "\(stem) \(suffix).\(ext)"
            let candidate = duplicating ? parent.appending(path: name, directoryHint: target.hasDirectoryPath ? .isDirectory : .notDirectory) : target
            do {
                let written = try await write(candidate)
                guard written.url == candidate else { throw CocoaError(.fileWriteUnknown) }
                return written
            } catch let error as CocoaError where duplicating && error.code == .fileWriteFileExists {
                suffix += 1
            }
        }
    }

    /// The local-to-local fast path uses TransferEngine for conflict UI, metadata and undo.
    /// Other providers only need to exchange one staged file at a time.
    @concurrent
    func transfer(_ source: URL, into directory: URL, move: Bool,
                  cancelled: @Sendable () -> Bool = { false }) async throws {
        guard !cancelled() else { throw CancellationError() }
        try Task.checkCancellation()
        let workspace = LocalFileWorkspace.shared
        guard !workspace.isInsideServiceDirectory(source) else {
            throw CocoaError(.featureUnsupported)
        }
        guard allowsTransfer([source], to: directory, move: move),
              let reader = provider(for: source), let writer = provider(for: directory),
              Self.validName(source.lastPathComponent) else { throw CocoaError(.featureUnsupported) }
        let item = try await reader.item(FileReference(source))
        guard item.url == source, item.name == source.lastPathComponent, Self.canStage(item),
              !item.isDirectory || !move,
              allows(item.isDirectory ? .createDirectory : .createFile, at: directory) else {
            throw CocoaError(.featureUnsupported)
        }
        let target = directory.appending(path: source.lastPathComponent, directoryHint: item.isDirectory ? .isDirectory : .notDirectory)
        let duplicating = !move && FileReference(source.deletingLastPathComponent()).sameLocation(as: directory)
        if item.isDirectory {
            guard let children = try await list(source, hidden: true), children.error == nil else {
                throw CocoaError(.fileReadUnknown)
            }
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
                for child in children.items where !workspace.isServiceDirectory(child.url) {
                    try await transfer(child.url, into: created.url, move: false, cancelled: cancelled)
                }
                if stageLocally {
                    try created.verify()
                    _ = try await writeTransferTarget(target, duplicating: duplicating, cancelled: cancelled) { output in
                        try FileManager.default.moveItem(at: created.url, to: output)
                        return FileMutationItem(output)
                    }
                }
            } catch {
                if stageLocally {
                    if let identity = created.identity { workspace.discard(created.url, expected: identity) }
                    throw error
                }
                let message = "\(error.localizedDescription) A partial folder may remain at \(created.url.absoluteString)."
                throw PartialTransferError(message: message)
            }
            return
        }

        let operation = try workspace.beginExport()
        defer { operation.end() }
        let staged = try operation.exportFile()
        defer { workspace.discard(staged) }
        let snapshot = try await reader.export(item.reference, to: staged)
        guard snapshot.url == source, !move || source.isFileURL || snapshot.version != nil else { throw CocoaError(.fileReadCorruptFile) }
        guard handles(source) else { throw CancellationError() }
        _ = try await writeTransferTarget(target, duplicating: duplicating, cancelled: cancelled) { output in
            try await writer.create(FileReference(output), directory: false, contentsOf: staged)
        }
        if move {
            let path = target.isFileURL ? target.path : target.absoluteString
            guard !cancelled(), !Task.isCancelled else {
                throw PartialTransferError(message: "Copied to \(path). The move stopped before removing the source.")
            }
            do {
                try await delete(snapshot)
            } catch {
                throw PartialTransferError(message: "Copied to \(path). Source deletion could not be confirmed. \(error.localizedDescription)")
            }
        }
    }
}
