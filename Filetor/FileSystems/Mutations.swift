import Foundation
import Darwin
import CryptoKit

nonisolated struct FileErrorItem: Sendable {
    let url: URL
    let iconURL: URL?
    let isDirectory: Bool
    let size: Int?
    let modified: Date?

    init(_ url: URL, reading location: URL? = nil, expected: FileObjectIdentity? = nil) {
        self.url = url
        let location = location ?? url
        let attributes: URLResourceValues?
        if location.isFileURL, expected == nil || FileObjectIdentity(at: location) == expected {
            let freshURL = URL(fileURLWithPath: location.path)
            attributes = try? freshURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        } else {
            attributes = nil
        }
        iconURL = attributes == nil ? nil : location
        isDirectory = attributes?.isDirectory ?? url.hasDirectoryPath
        size = isDirectory ? nil : attributes?.fileSize
        modified = attributes?.contentModificationDate
    }
}

nonisolated struct FileUndoWork: Sendable {
    nonisolated struct Operation {
        var describe: ((Bool) -> FileErrorItem)? = nil
        let undo: () -> String?
        let redo: () -> String?
    }

    nonisolated final class Action: @unchecked Sendable {
        private let operation: Operation
        private let lock: NSLock

        fileprivate init(_ operation: Operation, lock: NSLock) {
            self.operation = operation
            self.lock = lock
        }

        func perform(undoing: Bool) -> String? {
            lock.lock()
            defer { lock.unlock() }
            return undoing ? operation.undo() : operation.redo()
        }

        func describe(undoing: Bool) -> FileErrorItem? {
            lock.lock()
            defer { lock.unlock() }
            return operation.describe?(undoing)
        }
    }

    let actions: [Action]

    init(undo: @escaping () -> String?, redo: @escaping () -> String?) {
        self.init(operations: [Operation(undo: undo, redo: redo)])
    }

    init(operations: [Operation]) {
        // Actions from the same transfer can share receipts, including after a partial stop.
        let lock = NSLock()
        self.actions = operations.map { Action($0, lock: lock) }
    }

    init(actions: [Action]) {
        self.actions = actions
    }

    func perform(undoing: Bool) -> String? {
        for action in undoing ? Array(actions.reversed()) : actions {
            if let error = action.perform(undoing: undoing) { return error }
        }
        return nil
    }
}

nonisolated struct FileObjectIdentity: Equatable, Codable, Sendable {
    private let volume: dev_t
    private let inode: ino_t
    private let birthSeconds: Int
    private let birthNanoseconds: Int

    init?(at url: URL) {
        var attributes = stat()
        guard url.isFileURL, url.path.withCString({ lstat($0, &attributes) }) == 0 else { return nil }
        self.init(attributes: attributes)
    }

    init?(attributes: stat) {
        guard attributes.st_ino != 0 else { return nil }
        volume = attributes.st_dev
        inode = attributes.st_ino
        birthSeconds = attributes.st_birthtimespec.tv_sec
        birthNanoseconds = attributes.st_birthtimespec.tv_nsec
    }

    static func require(_ expected: Self?, at url: URL, message: String? = nil) throws {
        guard let expected, Self(at: url) == expected else {
            throw NSError(domain: "Filetor.FileIdentity", code: 1, userInfo: [
                NSLocalizedDescriptionKey: message ?? "The original item at \(url.path) could not be verified."
            ])
        }
    }
}

/// A metadata snapshot of a local file or tree. Directory links are leaf entries.
nonisolated struct LocalFileTreeVersion: Sendable {
    nonisolated struct Timestamp: Codable, Equatable, Sendable {
        let seconds: Int
        let nanoseconds: Int

        init(_ value: timespec) {
            seconds = value.tv_sec
            nanoseconds = value.tv_nsec
        }
    }

    nonisolated private struct Entry: Codable, Equatable, Sendable {
        let identity: FileObjectIdentity
        let mode: mode_t
        let size: off_t
        let modified: Timestamp
        var changed: Timestamp?
    }

    private let entries: [Data: Entry]

    var rootChange: Timestamp? { entries[Data()]?.changed }

    init(at url: URL, cancelled: () -> Bool = { false }) throws {
        var entries: [Data: Entry] = [:]
        try Self.capture(url, path: "", into: &entries, cancelled: cancelled)
        self.entries = entries
    }

    private static func capture(_ url: URL, path: String, into entries: inout [Data: Entry], cancelled: () -> Bool) throws {
        guard !cancelled() else { throw CancellationError() }
        try Task.checkCancellation()
        var attributes = stat()
        guard url.isFileURL, url.path.withCString({ lstat($0, &attributes) }) == 0,
              let identity = FileObjectIdentity(attributes: attributes) else { throw CocoaError(.fileReadUnknown) }
        let entry = Entry(identity: identity, mode: attributes.st_mode, size: attributes.st_size,
                          modified: Timestamp(attributes.st_mtimespec), changed: Timestamp(attributes.st_ctimespec))
        entries[Data(path.utf8)] = entry
        if attributes.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) {
            let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [])
            for child in children {
                try capture(child, path: path + "/" + child.lastPathComponent, into: &entries, cancelled: cancelled)
            }
        }
    }

    func verify(at url: URL, renamed: Bool = false, cancelled: () -> Bool = { false }) throws {
        var actual = try Self(at: url, cancelled: cancelled).entries
        if renamed {
            // Renaming the root changes its status timestamp, but not that of descendants.
            actual[Data()]?.changed = entries[Data()]?.changed
        }
        guard actual == entries else {
            throw NSError(domain: "Filetor.ChangedItem", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "\(url.lastPathComponent) changed during the operation."
            ])
        }
    }

    /// Keep a fixed-size signature in the journal even when the item is a large directory.
    func recoveryFingerprint() throws -> Data {
        var digest = SHA256()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for path in entries.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            guard var metadata = entries[path] else { continue }
            if path.isEmpty { metadata.changed = nil }
            digest.update(data: try encoder.encode(path))
            digest.update(data: try encoder.encode(metadata))
        }
        return Data(digest.finalize())
    }
}

nonisolated struct FileMutationItem: Sendable {
    let url: URL
    let identity: FileObjectIdentity?

    /// Opaque provider version for conditional deletion. During a portable
    /// move, a local inode can survive an in-place edit while the upload runs.
    let version: String?

    init(_ url: URL) {
        self.url = url
        identity = FileObjectIdentity(at: url)
        version = nil
    }

    init(exporting url: URL) throws {
        self.url = url
        identity = FileObjectIdentity(at: url)
        version = try Self.localVersion(at: url)
    }

    private static func localVersion(at url: URL) throws -> String {
        var attributes = stat()
        guard url.isFileURL, url.path.withCString({ lstat($0, &attributes) }) == 0 else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let modified = attributes.st_mtimespec
        return "\(attributes.st_size):\(modified.tv_sec):\(modified.tv_nsec)"
    }

    init(url: URL, version: String) {
        self.url = url
        self.version = version
        identity = nil
    }

    func verify(at path: URL? = nil) throws {
        let target = path ?? url
        try FileObjectIdentity.require(identity, at: target)
        if let version, try Self.localVersion(at: target) != version {
            throw NSError(domain: "Filetor.SourceChanged", code: 1, userInfo: [NSLocalizedDescriptionKey: "The source changed during transfer."])
        }
    }
}

nonisolated struct BatchRenamePlan: Sendable {
    private struct Move: Sendable {
        let from: URL
        let to: URL
        let identity: FileObjectIdentity?

        var reversed: Move { Move(from: to, to: from, identity: identity) }
    }

    private struct InvalidPlan: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private let groups: [[Move]]

    func undoWork() -> FileUndoWork {
        guard groups.count == 1, let siblings = groups.first, siblings.count == 1, let move = siblings.first else {
            return FileUndoWork(undo: { perform(undo: true) }, redo: { perform() })
        }
        let details: (Bool) -> FileErrorItem = { undoing in
            FileErrorItem(undoing ? move.to : move.from, expected: move.identity)
        }
        return FileUndoWork(operations: [.init(describe: details, undo: { perform(undo: true) }, redo: { perform() })])
    }

    static func nameProblem(in pairs: [(URL, String)]) -> String? {
        var destinations = Set<String>()
        for (url, name) in pairs {
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "A name cannot be empty." }
            if name == "." || name == ".." || name.contains("/") || name.contains("\0") { return "\"\(name)\" is not a valid name." }
            let directory = url.deletingLastPathComponent()
            let key = directory.isFileURL ? directory.standardizedFileURL.path : directory.absoluteString
            if !destinations.insert(key + "/" + name).inserted {
                return "Two items in the same folder would get the name \"\(name)\"."
            }
        }
        return nil
    }

    init(_ pairs: [(URL, String)]) throws {
        if let message = Self.nameProblem(in: pairs) { throw InvalidPlan(message: message) }
        let changes = pairs.compactMap { url, name -> Move? in
            guard name != url.lastPathComponent else { return nil }
            let directory = url.deletingLastPathComponent().resolvingSymlinksInPath()
            let source = directory.appending(path: url.lastPathComponent, directoryHint: .notDirectory)
            return Move(from: source, to: directory.appending(path: name, directoryHint: .notDirectory),
                        identity: FileObjectIdentity(at: source))
        }
        let groups = Dictionary(grouping: changes) { $0.from.deletingLastPathComponent() }
        // Finish descendants before moving their parent. Undo reverses these exact moves.
        let directories = groups.keys.sorted(by: {
            ($0.pathComponents.count, $0.path) > ($1.pathComponents.count, $1.path)
        })
        self.groups = try directories.compactMap { directory in
            guard let siblings = groups[directory] else { return nil }
            try Self.validate(siblings, in: directory)
            return siblings
        }
    }

    private static func validate(_ siblings: [Move], in directory: URL) throws {
        let sources = Set(siblings.map { $0.from.lastPathComponent })
        let destinations = Set(siblings.map { $0.to.lastPathComponent })
        guard sources.count == siblings.count, destinations.count == siblings.count else {
            throw InvalidPlan(message: "The rename contains duplicate paths in \(directory.path).")
        }
        for move in siblings {
            try FileObjectIdentity.require(move.identity, at: move.from)
            guard LocalFileSystem.exists(move.to), !sources.contains(move.to.lastPathComponent) else { continue }
            // A differently cased destination can refer to an existing source on a case-insensitive volume.
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            let matching = names.filter { $0.caseInsensitiveCompare(move.to.lastPathComponent) == .orderedSame }
            if matching.count != 1 || !matching.allSatisfy(sources.contains) {
                throw InvalidPlan(message: "\(move.to.path) already exists.")
            }
        }
    }

    func perform(undo: Bool = false) -> String? {
        do {
            let workspace = LocalFileWorkspace.shared
            let operation = try workspace.begin()
            defer { operation.end() }
            let work = undo ? groups.reversed().map { $0.reversed().map(\.reversed) } : groups
            do {
                for siblings in work {
                    if let first = siblings.first, !workspace.supportsWorkspace(at: first.from.deletingLastPathComponent()) {
                        // Without staging, a rename must go directly to a free target.
                        guard siblings.allSatisfy({ !LocalFileSystem.exists($0.to) }) else {
                            throw InvalidPlan(message: "This rename needs temporary names on the destination volume. Rename the items separately.")
                        }
                        for move in siblings {
                            try operation.move(move.from, to: move.to, expected: move.identity)
                        }
                        continue
                    }
                    let finalMoves = try siblings.map { move in
                        let temporary = try operation.temporary(near: move.from)
                        try FileObjectIdentity.require(move.identity, at: move.from)
                        try operation.move(move.from, to: temporary, expected: move.identity)
                        return Move(from: temporary, to: move.to, identity: move.identity)
                    }
                    for move in finalMoves {
                        try operation.move(move.from, to: move.to, expected: move.identity)
                    }
                }
                try operation.commit()
                return nil
            } catch {
                return operation.rollback(error).localizedDescription
            }
        } catch {
            return error.localizedDescription
        }
    }
}
