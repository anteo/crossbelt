import Foundation
import Darwin

/// Both directions can update the same file identities and progress. Run them under one lock.
nonisolated final class FileUndoWork: @unchecked Sendable {
    private let lock = NSLock()
    private let undo: () -> String?
    private let redo: () -> String?

    init(undo: @escaping () -> String?, redo: @escaping () -> String?) {
        self.undo = undo
        self.redo = redo
    }

    func perform(undoing: Bool) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return undoing ? undo() : redo()
    }
}

nonisolated struct FileObjectIdentity: Equatable, Sendable {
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

    static func require(_ expected: Self?, at url: URL) throws {
        guard let expected, Self(at: url) == expected else {
            throw NSError(domain: "Filetor.FileIdentity", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The original item at \(url.path) could not be verified."
            ])
        }
    }
}

/// A metadata snapshot of a local file or tree. Directory links are leaf entries.
nonisolated struct LocalFileTreeVersion: Sendable {
    private struct Timestamp: Equatable, Sendable {
        let seconds: Int
        let nanoseconds: Int

        init(_ value: timespec) {
            seconds = value.tv_sec
            nanoseconds = value.tv_nsec
        }
    }

    private struct Entry: Equatable, Sendable {
        let identity: FileObjectIdentity
        let mode: mode_t
        let size: off_t
        let modified: Timestamp
        var changed: Timestamp?
    }

    private let entries: [Data: Entry]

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
        var expected = entries
        var actual = try Self(at: url, cancelled: cancelled).entries
        if renamed {
            // Renaming the root changes its status timestamp, but not that of descendants.
            expected[Data()]?.changed = nil
            actual[Data()]?.changed = nil
        }
        guard actual == expected else {
            throw NSError(domain: "Filetor.ChangedItem", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "\(url.lastPathComponent) changed during the operation."
            ])
        }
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

    private let steps: [Move]

    func undoWork() -> FileUndoWork {
        FileUndoWork(undo: { perform(undo: true) }, redo: { perform() })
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
        var steps: [Move] = []

        // Finish descendants before moving their parent. Undo reverses these exact moves.
        for directory in groups.keys.sorted(by: {
            ($0.pathComponents.count, $0.path) > ($1.pathComponents.count, $1.path)
        }) {
            guard let siblings = groups[directory] else { continue }
            try Self.validate(siblings, in: directory)
            var finalMoves: [Move] = []
            for move in siblings {
                let temporary = directory.appending(path: ".filetor-\(UUID().uuidString)", directoryHint: .notDirectory)
                steps.append(Move(from: move.from, to: temporary, identity: move.identity))
                finalMoves.append(Move(from: temporary, to: move.to, identity: move.identity))
            }
            steps.append(contentsOf: finalMoves)
        }
        self.steps = steps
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
        let manager = FileManager.default
        let moves = undo ? steps.reversed().map(\.reversed) : steps
        var completed: [Move] = []
        for move in moves {
            do {
                try FileObjectIdentity.require(move.identity, at: move.from)
                try manager.moveItem(at: move.from, to: move.to)
                completed.append(move)
            } catch {
                var failures = ["\(move.from.path) → \(move.to.path): \(error.localizedDescription)"]
                for completedMove in completed.reversed() {
                    do {
                        try FileObjectIdentity.require(completedMove.identity, at: completedMove.to)
                        try manager.moveItem(at: completedMove.to, to: completedMove.from)
                    }
                    catch {
                        failures.append("Could not restore \(completedMove.from.path) from \(completedMove.to.path): \(error.localizedDescription)")
                    }
                }
                return failures.joined(separator: "\n")
            }
        }
        return nil
    }
}
