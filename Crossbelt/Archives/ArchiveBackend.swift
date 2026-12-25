import Crypto
import Darwin
import Foundation

nonisolated protocol ArchiveBackend: Sendable {
    func index(at url: URL, password: String?) throws -> ArchiveIndex

    /// Writes a regular entry to a fresh local path and returns its SHA-256 checksum.
    func extract(_ path: [String], from url: URL, to output: URL, password: String?,
                 reportBytes: (@Sendable (Int64) -> Void)?) throws -> Data

    /// Writes a complete archive to a separate path. The caller publishes it after validation.
    func write(_ changes: ArchiveChanges, from url: URL, index: ArchiveIndex, to output: URL,
               reportProgress: (Double) -> Void) throws
}

extension ArchiveBackend {
    nonisolated func index(at url: URL) throws -> ArchiveIndex { try index(at: url, password: nil) }
}

nonisolated func writeExtractedEntry(to output: URL, reportBytes: (@Sendable (Int64) -> Void)?,
                                     read: ((_ consume: (Data) throws -> Void) throws -> Date?)) throws -> Data {
    let fd = output.path.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600) }
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var complete = false
    defer {
        try? handle.close()
        if !complete { try? FileManager.default.removeItem(at: output) }
    }

    var checksum = SHA256()
    var written: Int64 = 0
    let modified = try read { data in
        try Task.checkCancellation()
        try handle.write(contentsOf: data)
        checksum.update(data: data)
        written += Int64(data.count)
        reportBytes?(written)
    }
    try handle.close()
    if let modified {
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: output.path)
    }
    complete = true
    return Data(checksum.finalize())
}

nonisolated enum ArchiveFormat: Equatable, Sendable {
    enum TarCompression: Equatable, Sendable { case none, gzip, bzip2, xz }

    case zip, tar(TarCompression), sevenZip, rar
}

nonisolated struct ArchiveEntry: Sendable {
    enum Kind: Sendable { case file, directory, link, other }

    let path: [String]
    let kind: Kind
    let size: Int64
    let modified: Date?
    let encrypted: Bool

    init(path: [String], kind: Kind, size: Int64 = 0, modified: Date? = nil, encrypted: Bool = false) {
        self.path = path
        self.kind = kind
        self.size = size
        self.modified = modified
        self.encrypted = encrypted
    }

    var isDirectory: Bool { kind == .directory }

    // Validate the archive's namespace before constructing URLs or exporting anything.
    static func pathComponents(_ name: String) -> [String]? {
        guard !name.hasPrefix("/"), !name.contains("\0") else { return nil }
        let parts = name.split(separator: "/").map(String.init)
        guard !parts.contains("..") else { return nil }
        return parts.filter { $0 != "." }
    }
}

nonisolated struct ArchiveIndex: Sendable {
    let format: ArchiveFormat
    let entries: [[String]: ArchiveEntry]
    let children: [[String]: [ArchiveEntry]]
    let hardLinks: [[String]: [String]]
    let canRewrite: Bool
    let canReadEncryptedEntries: Bool
    let requiresPasswordForIndex: Bool

    init(format: ArchiveFormat, entries: [[String]: ArchiveEntry], hardLinks: [[String]: [String]],
         canRewrite: Bool, canReadEncryptedEntries: Bool, requiresPasswordForIndex: Bool = false) {
        var catalog = entries
        var writable = canRewrite
        for entry in entries.values where entry.path.count > 1 {
            for count in 1..<entry.path.count {
                let parent = Array(entry.path.prefix(count))
                if let existing = catalog[parent] {
                    if !existing.isDirectory { writable = false }
                } else {
                    catalog[parent] = ArchiveEntry(path: parent, kind: .directory)
                }
            }
        }
        self.format = format
        self.entries = catalog
        self.children = Dictionary(grouping: catalog.values) { Array($0.path.dropLast()) }
        self.hardLinks = hardLinks
        self.canRewrite = writable
        self.canReadEncryptedEntries = canReadEncryptedEntries
        self.requiresPasswordForIndex = requiresPasswordForIndex
    }

    func canExport(_ entry: ArchiveEntry) -> Bool {
        entry.kind == .file && (!entry.encrypted || canReadEncryptedEntries)
    }
}

nonisolated struct ArchiveChanges: Sendable {
    enum Change: Sendable {
        case add(directory: Bool, file: URL?)
        case replace(URL)
        case remove

        var inputFile: URL? {
            switch self {
            case .add(_, let file): file
            case .replace(let file): file
            case .remove: nil
            }
        }
    }

    let entries: [[String]: Change]
    private let removedPaths: Set<[String]>

    init(entries: [[String]: Change]) {
        self.entries = entries
        removedPaths = Set(entries.compactMap { path, change in
            if case .remove = change { return path }
            return nil
        })
    }

    func omission(for path: [String]) -> Change? {
        switch entries[path] {
        case .replace, .remove: return entries[path]
        case .add, nil: break
        }
        guard !removedPaths.isEmpty else { return nil }
        for count in path.indices where removedPaths.contains(Array(path.prefix(count))) { return .remove }
        return nil
    }
}

nonisolated enum ArchiveFailure: LocalizedError {
    case cannotReadEntry, passwordRequired, incorrectPassword, changed, linkedEntry, library(String), unsupported(String)

    var errorDescription: String? {
        switch self {
        case .cannotReadEntry: L10n.text("This archive entry cannot be opened.")
        case .passwordRequired: L10n.text("This archive requires a password.")
        case .incorrectPassword: L10n.text("Incorrect password. Try again.")
        case .changed: L10n.text("The archive changed before the operation could finish.")
        case .linkedEntry: L10n.text("Another entry in the archive depends on the item being deleted.")
        case .library(let message), .unsupported(let message): message
        }
    }
}
