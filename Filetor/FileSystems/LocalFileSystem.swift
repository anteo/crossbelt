import Foundation

nonisolated extension FileItem {
    static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isAliasFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .localizedTypeDescriptionKey,
        .creationDateKey, .addedToDirectoryDateKey, .contentAccessDateKey, .tagNamesKey
    ]

    init(url: URL) {
        let v = url.isFileURL ? (try? url.resourceValues(forKeys: Set(Self.keys))) : nil
        self.init(reference: FileReference(url), isDirectory: v?.isDirectory ?? false,
                  isPackage: v?.isPackage ?? false, isLink: v?.isAliasFile == true || v?.isSymbolicLink == true,
                  size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate ?? .distantPast,
                  kind: v?.localizedTypeDescription ?? "", created: v?.creationDate ?? .distantPast,
                  added: v?.addedToDirectoryDate ?? .distantPast, lastOpened: v?.contentAccessDate ?? .distantPast,
                  tags: v?.tagNames ?? [])
    }
}

nonisolated struct LocalFileSystem: FileSystemProvider {
    nonisolated private static let signatureKeys: [URLResourceKey] = [
        .contentModificationDateKey, .fileSizeKey, .creationDateKey, .tagNamesKey,
        .isDirectoryKey, .isPackageKey, .isAliasFileKey, .isSymbolicLinkKey
    ]

    nonisolated private static func signature(of urls: [URL]) -> Int {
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
        }
        return hasher.finalize()
    }

    static let rootURL = URL(filePath: "/", directoryHint: .isDirectory)
    var root: URL { Self.rootURL }
    private static let operations = Set(FileOperation.allCases)

    // Avoid synchronous volume probes during menu validation. FileManager is
    // authoritative for permissions and whether a mounted volume has Trash.
    func capabilities(at reference: FileReference) -> Set<FileOperation> {
        reference.url.isFileURL ? Self.operations : []
    }

    static func exists(_ url: URL) -> Bool {
        url.isFileURL && (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    @concurrent
    func list(_ directory: FileReference, hidden: Bool, unlessUnchanged: Int?) async throws -> FolderListing? {
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory.url, includingPropertiesForKeys: FileItem.keys, options: hidden ? [] : [.skipsHiddenFiles]
        )
        let signature = Self.signature(of: urls)
        guard signature != unlessUnchanged else { return nil }
        return FolderListing(items: urls.map { FileItem(url: $0) }, signature: signature)
    }

    @concurrent
    func item(_ reference: FileReference) async throws -> FileItem {
        guard Self.exists(reference.url) else { throw CocoaError(.fileReadNoSuchFile) }
        return FileItem(url: reference.url)
    }

    @concurrent
    func create(_ target: FileReference, directory: Bool, contentsOf staged: URL?) async throws -> FileMutationItem {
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
                try FileManager.default.copyItem(at: staged, to: temporary)
                try FileManager.default.moveItem(at: temporary, to: url)
            } else {
                try FileManager.default.copyItem(at: staged, to: url)
            }
        } else {
            try Data().write(to: url, options: .withoutOverwriting)
        }
        return FileMutationItem(url)
    }

    @concurrent
    func rename(_ pairs: [(URL, String)]) async throws -> FileUndoWork? {
        let plan = try BatchRenamePlan(pairs)
        if let message = plan.perform() {
            throw NSError(domain: "Filetor.Rename", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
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
    func export(_ reference: FileReference, to staged: URL) async throws -> FileMutationItem {
        let source = try FileMutationItem(exporting: reference.url)
        try source.verify()
        let properties = try source.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true else { throw CocoaError(.featureUnsupported) }
        try FileManager.default.copyItem(at: source.url, to: staged)
        try source.verify()
        return source
    }
}
