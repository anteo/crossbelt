import Foundation
import Darwin

// MARK: - Shared value types (no actor isolation, used from background work)

nonisolated struct ConflictInfo: Sendable {
    let src: URL
    let dst: URL
    let srcIsDir: Bool
    let dstIsDir: Bool
    let srcSize: Int64
    let dstSize: Int64
    let srcDate: Date?
    let dstDate: Date?
    let replacementIsUndoable: Bool
    var canReplace = true

    var name: String { src.lastPathComponent }
}

nonisolated enum ConflictChoice: Sendable {
    case replace, keepBoth, merge, skip, stop
}

nonisolated struct ConflictAnswer: Sendable {
    let choice: ConflictChoice
    let applyToAll: Bool
}

/// One top-level item of a transfer (a file or a folder) and how far it got.
nonisolated struct TransferFile: Identifiable, Equatable, Sendable {
    enum State: Sendable { case waiting, active, done, failed, cancelled }
    let id: Int
    let source: URL
    var size: Int64
    var sizeIsEstimated = false
    var done: Int64 = 0
    var state: State = .waiting
    var destination: URL?
    var message: String?
    var failureCanRetry = true

    var name: String { source.lastPathComponent }
}

nonisolated struct TransferStageProgress: Equatable, Sendable {
    @TaskLocal static var report: (@Sendable (TransferStageProgress?) -> Void)?

    let title: String
    let fraction: Double?
    var itemCount: Int? = nil
}

nonisolated struct TransferSnapshot: Sendable {
    var done: Int64
    var total: Int64
    var name: String
    var files: [TransferFile]
    var activeFile: TransferFile?
    var stageProgress: TransferStageProgress?
}

/// Thread-safe state shared between the background engine and the UI.
nonisolated final class TransferControl: @unchecked Sendable {
    private let lock = NSLock()
    private var _cancelled = false
    private var _done: Int64 = 0
    private var _total: Int64 = 0
    private var _name = ""
    private var _files: [TransferFile] = []
    private var _current = -1
    private var stageProgress: TransferStageProgress?

    var cancelled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _cancelled }
        set { lock.lock(); _cancelled = newValue; lock.unlock() }
    }
    func add(_ delta: Int64) {
        lock.lock()
        _done += delta
        if _files.indices.contains(_current) {
            _files[_current].done = min(_files[_current].done + delta, max(_files[_current].size, _files[_current].done))
        }
        lock.unlock()
    }
    func setTotal(_ v: Int64) { lock.withLock { _total = v } }
    func adjustSize(_ delta: Int64) {
        lock.withLock {
            guard _files.indices.contains(_current) else { return }
            _files[_current].size += delta
            _total += delta
        }
    }
    func planFolder(_ size: Int64) {
        lock.withLock {
            guard _files.indices.contains(_current) else { return }
            _total += size - _files[_current].size
            _files[_current].size = size
            _files[_current].sizeIsEstimated = false
        }
    }
    func setName(_ n: String) { lock.lock(); _name = n; lock.unlock() }
    func setStageProgress(_ value: TransferStageProgress?) { lock.withLock { stageProgress = value } }
    func setFiles(_ f: [TransferFile]) { lock.lock(); _files = f; lock.unlock() }
    func begin(_ i: Int) {
        lock.lock()
        _current = i
        if _files.indices.contains(i) { _files[i].state = .active }
        lock.unlock()
    }
    func finish(_ i: Int, _ state: TransferFile.State, destination: URL? = nil,
                message: String? = nil, failureCanRetry: Bool = true) {
        lock.lock()
        if _files.indices.contains(i) {
            _files[i].state = state
            _files[i].destination = destination
            _files[i].message = message
            _files[i].failureCanRetry = failureCanRetry
            if state == .done { _files[i].done = _files[i].size }
        }
        lock.unlock()
    }
    /// Items that never started, or were stopped halfway, when the transfer was cancelled.
    func cancelRemaining() {
        lock.lock()
        for i in _files.indices where _files[i].state == .waiting || _files[i].state == .active {
            _files[i].state = .cancelled
        }
        lock.unlock()
    }
    var snapshot: TransferSnapshot {
        lock.lock(); defer { lock.unlock() }
        let current = _files.indices.contains(_current) ? _files[_current] : nil
        let active = current?.state == .active ? current : nil
        return TransferSnapshot(done: _done, total: _total, name: _name, files: _files, activeFile: active, stageProgress: stageProgress)
    }
}

nonisolated private final class CopyContext {
    let cancelled: @Sendable () -> Bool
    let progress: @Sendable (Int64, Int64) -> Void
    var last: Int64 = 0
    init(cancelled: @escaping @Sendable () -> Bool, progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.cancelled = cancelled
        self.progress = progress
    }

    func report(_ copied: Int64) {
        guard copied > last else { return }
        let delta = copied - last
        last = copied
        progress(copied, delta)
    }
}

// MARK: - Engine

/// One finished copy or move, kept so it can be undone.
nonisolated struct TransferRecord: Sendable {
    let src: URL
    let dst: URL
    let moved: Bool
    var backup: TransferBackup?
    var sourceIdentity: FileObjectIdentity?
    var destinationIdentity: FileObjectIdentity?
    var copiedFileVersion: CopiedFileVersion? = nil
}

/// Keeps the replaced item on the destination volume while it is needed by undo history.
nonisolated final class TransferBackup: @unchecked Sendable {
    let url: URL
    let identity: FileObjectIdentity?
    let replacementVersion: LocalFileTreeVersion?
    private let lock = NSLock()
    private var neededForRecovery = false

    init(_ url: URL, replacementVersion: LocalFileTreeVersion? = nil) {
        self.url = url
        identity = FileObjectIdentity(at: url)
        self.replacementVersion = replacementVersion
    }

    func keepForRecovery() {
        lock.lock()
        neededForRecovery = true
        lock.unlock()
    }

    deinit {
        guard !neededForRecovery else { return }
        let url = url
        let identity = identity
        DispatchQueue.global(qos: .utility).async {
            guard let identity else { return }
            LocalFileWorkspace.shared.discard(url, expected: identity)
        }
    }
}

nonisolated final class TransferEngine: @unchecked Sendable {
    private let fileSystems: FileSystems
    private let workspace: LocalFileWorkspace
    private let move: Bool
    private let control: TransferControl
    private let needsCopyVersion: @Sendable (URL) -> Bool
    private let ask: @Sendable (ConflictInfo) async -> ConflictAnswer
    private var sticky: ConflictChoice?
    private var stickyReplacementIsUndoable = true
    /// Everything that was copied or moved so far (read after `run` has finished).
    private(set) var records: [TransferRecord] = []
    private let fm = FileManager.default

    init(fileSystems: FileSystems,
         move: Bool,
         control: TransferControl,
         preset: ConflictChoice? = nil,
         workspace: LocalFileWorkspace = .shared,
         needsCopyVersion: @escaping @Sendable (URL) -> Bool = TransferEngine.requiresCopyVersion,
         ask: @escaping @Sendable (ConflictInfo) async -> ConflictAnswer) {
        self.fileSystems = fileSystems
        self.workspace = workspace
        self.sticky = preset
        self.move = move
        self.control = control
        self.needsCopyVersion = needsCopyVersion
        self.ask = ask
    }

    /// Returns a list of human readable failures (empty when everything went fine).
    func run(items: [(src: URL, dstDir: URL)], reviewedCopies: [URL: ReviewedFileCopy] = [:]) async -> [String] {
        var failures: [String] = []
        let sizes = items.map { $0.src.isFileURL && $0.dstDir.isFileURL ? size(of: $0.src) : 0 }
        control.setFiles(items.enumerated().map {
            let (source, destination) = $0.element
            return TransferFile(id: $0.offset, source: source, size: sizes[$0.offset],
                                sizeIsEstimated: source.hasDirectoryPath && (!source.isFileURL || !destination.isFileURL))
        })
        control.setTotal(sizes.reduce(0, +))
        var archiveItems: [URL: [Int]] = [:]
        for (index, item) in items.enumerated() where item.dstDir.scheme == ArchiveFileSystem.scheme {
            if let root = FileReference(item.dstDir).root { archiveItems[root, default: []].append(index) }
        }

        for (i, item) in items.enumerated() {
            if control.cancelled { break }
            if item.dstDir.scheme == ArchiveFileSystem.scheme, let root = FileReference(item.dstDir).root {
                if let indices = archiveItems.removeValue(forKey: root) {
                    failures += await runArchiveBatch(indices, items: items)
                }
                continue
            }
            control.begin(i)
            do {
                guard fileSystems.allowsTransfer([item.src], to: item.dstDir, move: move) else {
                    throw CocoaError(.featureUnsupported)
                }
                let destination: URL?
                if let reviewed = reviewedCopies[item.src] {
                    control.setName(item.src.lastPathComponent)
                    if item.src.isFileURL && item.dstDir.isFileURL {
                        try fileSystems.verifyLocalReviewedCopy(reviewed)
                        destination = try await process(item.src, into: item.dstDir)
                        if let destination, destination == reviewed.destination {
                            let verified = records.last.flatMap { $0.src == item.src && $0.dst == destination ? $0.copiedFileVersion : nil }
                            await fileSystems.recordReviewedCopy(reviewed, written: FileMutationItem(destination),
                                                                 checksumURL: destination, verified: verified) { [control] in
                                control.cancelled
                            }
                        }
                    } else {
                        destination = try await fileSystems.transferReviewedCopy(reviewed, progress: fileProgress) { [control] in
                            control.cancelled
                        }
                    }
                } else if item.src.isFileURL && item.dstDir.isFileURL {
                    destination = try await process(item.src, into: item.dstDir)
                } else {
                    control.setName(item.src.lastPathComponent)
                    destination = try await TransferStageProgress.$report.withValue({ [control] in control.setStageProgress($0) }) {
                        try await fileSystems.transfer(item.src, into: item.dstDir, move: move, progress: fileProgress,
                                                       resolveConflict: { [self] in await resolve($0) }) { [control] in control.cancelled }
                    }
                }
                control.finish(i, .done, destination: destination)
            } catch is CancellationError {
                control.cancelled = true
                control.finish(i, .cancelled)
                break
            } catch {
                let message = friendly(error)
                failures.append("\(item.src.lastPathComponent): \(message)")
                control.finish(i, .failed, message: message,
                               failureCanRetry: !(error is PartialTransferError) && !(error is ReviewedCopyConflict))
            }
        }
        control.cancelRemaining()
        return failures
    }

    private var fileProgress: FileTransferProgress {
        FileTransferProgress(planFolder: { [control] in control.planFolder($0) },
                             adjustSize: { [control] in control.adjustSize($0) },
                             advance: { [control] in control.add($0) })
    }

    private func runArchiveBatch(_ indices: [Int], items: [(src: URL, dstDir: URL)]) async -> [String] {
        var destinations: [Int: URL] = [:]
        var skipped: Set<Int> = []
        var failures: [String] = []
        defer {
            for index in skipped { control.finish(index, .done) }
            control.setStageProgress(nil)
        }
        do {
            let directory = items[indices[0]].dstDir
            guard let archive = fileSystems.archiveProvider(for: directory) else { throw CocoaError(.featureUnsupported) }
            let preparing = L10n.text("Preparing…")
            let count = indices.count
            control.setStageProgress(TransferStageProgress(title: preparing, fraction: 0, itemCount: count))
            let batch = try await archive.beginWriteBatch()
            for (step, index) in indices.enumerated() {
                let item = items[index]
                control.begin(index)
                control.setName(item.src.lastPathComponent)
                let destination = try await fileSystems.transfer(item.src, into: item.dstDir, move: move, progress: fileProgress,
                                                                 archiveBatch: batch, resolveConflict: { [self] in await resolve($0) },
                                                                 cancelled: { [control] in control.cancelled })
                destinations[index] = destination
                if destination == nil { skipped.insert(index) }
                control.setStageProgress(TransferStageProgress(title: preparing, fraction: 0.1 * Double(step + 1) / Double(count),
                                                               itemCount: count))
            }
            guard !control.cancelled, fileSystems.handles(directory) else { throw CancellationError() }
            try await TransferStageProgress.$report.withValue({ [control] stage in
                if let stage {
                    control.setStageProgress(TransferStageProgress(title: stage.title, fraction: stage.fraction.map { 0.1 + 0.9 * $0 },
                                                                   itemCount: count))
                }
            }) {
                try await batch.commit()
            }
            let sources = await batch.moveSources
            for index in indices where !skipped.contains(index) {
                let source = items[index].src
                let destination = destinations[index]
                do {
                    if let destination, let snapshot = sources[source] {
                        try await fileSystems.completeMove(snapshot, to: destination) { [control] in control.cancelled }
                    }
                    control.finish(index, .done, destination: destination)
                } catch {
                    let message = friendly(error)
                    failures.append("\(source.lastPathComponent): \(message)")
                    control.finish(index, .failed, destination: destination, message: message, failureCanRetry: false)
                }
            }
        } catch is CancellationError {
            control.cancelled = true
        } catch {
            let message = friendly(error)
            for index in indices where !skipped.contains(index) {
                failures.append("\(items[index].src.lastPathComponent): \(message)")
                control.finish(index, .failed, message: message)
            }
        }
        return failures
    }

    /// A short reason for the transfer list. A lost network connection is the most common one.
    private func friendly(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain {
            switch Int32(ns.code) {
            case ENOTCONN, EHOSTDOWN, EHOSTUNREACH, ENETDOWN, ENETUNREACH, ETIMEDOUT, ECONNRESET, ECONNABORTED, ESTALE:
                return L10n.text("The connection to the disk was lost")
            case ENOSPC:
                return L10n.text("Not enough free space on the destination")
            case EACCES, EPERM:
                return L10n.text("No permission to write to the destination")
            default:
                break
            }
        }
        return error.localizedDescription
    }

    // MARK: Core logic

    private func process(_ src: URL, into dstDir: URL) async throws -> URL? {
        if control.cancelled { throw CancellationError() }
        guard !workspace.isInsideServiceDirectory(src), !workspace.isInsideServiceDirectory(dstDir),
              !move || !workspace.containsPrimaryServiceDirectory(src) else {
            throw NSError(domain: "Filetor.Transfer", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: L10n.text("Filetor+'s service files cannot be transferred.")])
        }
        let name = src.lastPathComponent
        control.setName(name)
        var dst = dstDir.appending(path: name)

        if dstDir.standardizedFileURL.path.hasPrefix(src.standardizedFileURL.path + "/") {
            throw NSError(domain: "Filetor", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: L10n.text("A folder cannot be copied into itself.")])
        }

        var replacing: FileObjectIdentity?
        if src.standardizedFileURL.path == dst.standardizedFileURL.path {
            // Same place: a copy becomes a duplicate, a move does nothing.
            if move { control.add(size(of: src)); return nil }
            dst = uniqueURL(for: dst)
        } else if exists(dst) {
            let destinationIdentity = FileObjectIdentity(at: dst)
            let choice = await resolve(src: src, dst: dst)
            if control.cancelled { throw CancellationError() }
            switch choice {
            case .skip:
                control.add(size(of: src))
                return nil
            case .stop:
                throw CancellationError()
            case .keepBoth:
                dst = uniqueURL(for: dst)
            case .merge:
                return try await merge(src, into: dst) ? dst : nil
            case .replace:
                try FileObjectIdentity.require(destinationIdentity, at: dst)
                replacing = destinationIdentity
            }
        }
        try transferItem(src, to: dst, replacing: replacing)
        return dst
    }

    private func merge(_ src: URL, into dst: URL) async throws -> Bool {
        let children = try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil, options: [])
        var merged = false
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where !workspace.isServiceDirectory(child) {
            if try await process(child, into: dst) != nil { merged = true }
        }
        if move {
            // Remove the source folder only if everything was moved out of it.
            if (try? fm.contentsOfDirectory(atPath: src.path))?.isEmpty == true {
                try? fm.removeItem(at: src)
            }
        }
        return merged
    }

    private func transferItem(_ src: URL, to dst: URL, replacing: FileObjectIdentity?) throws {
        let original = FileObjectIdentity(at: src)
        let backup: TransferBackup?
        if let replacing {
            if !Self.canUndoReplacement(src, at: dst, move: move, workspace: workspace) {
                try replaceWithoutUndo(src, at: dst, source: original, destination: replacing)
                return
            }
            var copied = false
            backup = try Self.replace(src, at: dst, move: move, workspace: workspace, cancelled: { [control] in control.cancelled }) { source, staged in
                copied = true
                try copyTree(source, to: staged)
            }
            if !copied { control.add(size(of: dst)) }
        } else {
            try doTransfer(src, to: dst)
            backup = nil
        }
        var record = TransferRecord(src: src, dst: dst, moved: move, backup: backup,
                                    sourceIdentity: original, destinationIdentity: FileObjectIdentity(at: dst))
        if !move, backup == nil, needsCopyVersion(dst.deletingLastPathComponent()),
           (try? URL(fileURLWithPath: dst.path).resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            record.copiedFileVersion = try? CopiedFileVersion(at: dst, cancelled: { [control] in control.cancelled })
        }
        records.append(record)
    }

    private func replaceWithoutUndo(_ src: URL, at dst: URL, source: FileObjectIdentity?, destination: FileObjectIdentity) throws {
        guard !workspace.isInsideServiceDirectory(dst), !workspace.containsPrimaryServiceDirectory(dst),
              source != destination, !Self.hasAncestor(destination, at: src) else {
            throw CocoaError(.featureUnsupported)
        }
        try FileObjectIdentity.require(source, at: src)
        try FileObjectIdentity.require(destination, at: dst)
        if control.cancelled { throw CancellationError() }

        if move && Self.sameVolume(src, dst.deletingLastPathComponent()) {
            let result = src.path.withCString { old in dst.path.withCString { new in Darwin.rename(old, new) } }
            if result == 0 {
                control.add(size(of: dst))
                return
            }
            let code = errno
            // Some filesystems reject overwrite renames, including for nonempty directories.
            guard [EEXIST, ENOTEMPTY, EISDIR, ENOTDIR].contains(code) else {
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
        }

        try FileObjectIdentity.require(source, at: src)
        try FileObjectIdentity.require(destination, at: dst)
        if control.cancelled { throw CancellationError() }
        try fm.removeItem(at: dst)
        do { try doTransfer(src, to: dst) }
        catch {
            throw PartialTransferError(message: L10n.format("The previous item at %@ was removed, but replacement did not finish. %@", "\(dst.path)", "\(error.localizedDescription)"))
        }
    }

    private static func hasAncestor(_ identity: FileObjectIdentity, at url: URL) -> Bool {
        var ancestor = url.deletingLastPathComponent().resolvingSymlinksInPath()
        while true {
            if FileObjectIdentity(at: ancestor) == identity { return true }
            let parent = ancestor.deletingLastPathComponent()
            guard !parent.path.isEmpty, parent.path.count < ancestor.path.count else { return false }
            ancestor = parent
        }
    }

    static func replace(_ src: URL, at dst: URL, move: Bool, workspace: LocalFileWorkspace = .shared, cancelled: () -> Bool = { false },
                        copy: (URL, URL) throws -> Void) throws -> TransferBackup {
        guard canUndoReplacement(src, at: dst, move: move, workspace: workspace),
              !workspace.isInsideServiceDirectory(src), !workspace.isInsideServiceDirectory(dst),
              !move || !workspace.containsPrimaryServiceDirectory(src) else { throw CocoaError(.featureUnsupported) }
        if let source = FileObjectIdentity(at: src), source == FileObjectIdentity(at: dst) {
            throw NSError(domain: "Filetor.Transfer", code: 1, userInfo: [
                NSLocalizedDescriptionKey: L10n.text("The source and destination refer to the same item.")
            ])
        }
        let dstFolder = dst.deletingLastPathComponent()
        let inPlace = move && sameVolume(src, dstFolder)
        let operation = try workspace.begin()
        defer { operation.end() }
        let backup = try operation.temporary(near: dst)
        if move && !inPlace {
            try copyAcrossVolumes(src, to: dst, backup: backup, operation: operation, cancelled: cancelled, copy: copy)
            return TransferBackup(backup)
        }
        let staged = try operation.temporary(near: dst)
        let replacementVersion: LocalFileTreeVersion?
        do {
            if inPlace {
                try operation.move(src, to: staged)
                replacementVersion = nil
            } else {
                try copy(src, staged)
                replacementVersion = try LocalFileTreeVersion(at: staged, cancelled: cancelled)
            }
            try operation.move(dst, to: backup)
            try operation.move(staged, to: dst, completesOperation: true, rollbackVersion: replacementVersion)
            try operation.commit()
        } catch {
            throw operation.rollback(error, discarding: inPlace ? nil : staged)
        }
        return TransferBackup(backup, replacementVersion: replacementVersion)
    }

    static func copyAcrossVolumes(_ src: URL, to dst: URL, backup: URL? = nil, workspace: LocalFileWorkspace = .shared,
                                  cancelled: () -> Bool = { false },
                                  copy: (URL, URL) throws -> Void) throws {
        let operation = try workspace.begin()
        defer { operation.end() }
        let canStageSource = workspace.supportsWorkspace(at: src.deletingLastPathComponent())
        let canStageDestination = workspace.supportsWorkspace(at: dst.deletingLastPathComponent())
        if !canStageSource || !canStageDestination {
            guard backup == nil else { throw CocoaError(.featureUnsupported) }
            try moveWithoutRemoteStaging(src, to: dst, operation: operation, canStageSource: canStageSource,
                                  canStageDestination: canStageDestination, cancelled: cancelled, copy: copy)
            return
        }
        try copyAcrossVolumes(src, to: dst, backup: backup, operation: operation, cancelled: cancelled, copy: copy)
    }

    private static func moveWithoutRemoteStaging(_ src: URL, to dst: URL, operation: LocalFileWorkspace.Operation,
                                          canStageSource: Bool, canStageDestination: Bool, cancelled: () -> Bool,
                                          copy: (URL, URL) throws -> Void) throws {
        let source = try LocalFileTreeVersion(at: src, cancelled: cancelled)
        if canStageDestination {
            let staged = try operation.temporary(near: dst)
            do {
                try copy(src, staged)
                try source.verify(at: src, cancelled: cancelled)
                let published = try LocalFileTreeVersion(at: staged, cancelled: cancelled)
                try operation.move(staged, to: dst, completesOperation: true, rollbackVersion: published)
                try operation.commit()
            } catch {
                throw operation.rollback(error, discarding: staged)
            }
        } else {
            try copy(src, dst)
        }

        // The published copy survives a failure or interruption while removing the source.
        do {
            let destination = try LocalFileTreeVersion(at: dst, cancelled: cancelled)
            try source.verify(at: src, cancelled: cancelled)
            if canStageSource {
                let retired = try operation.temporary(near: src)
                try operation.move(src, to: retired, completesWhenRemoved: true)
                try source.verify(at: retired, renamed: true, cancelled: cancelled)
                try destination.verify(at: dst, cancelled: cancelled)
                try FileManager.default.removeItem(at: retired)
                try operation.commit()
            } else {
                try destination.verify(at: dst, cancelled: cancelled)
                try FileManager.default.removeItem(at: src)
            }
        } catch {
            let failure = operation.rollback(error)
            throw PartialTransferError(message: L10n.format("Copied to %@. Could not remove the source. %@", "\(dst.path)", "\(failure.localizedDescription)"))
        }
    }

    private static func copyAcrossVolumes(_ src: URL, to dst: URL, backup: URL?, operation: LocalFileWorkspace.Operation,
                                          cancelled: () -> Bool, copy: (URL, URL) throws -> Void) throws {
        let source = try LocalFileTreeVersion(at: src, cancelled: cancelled)
        let previousDestination = backup.map { _ in FileMutationItem(dst) }
        let staged = try operation.temporary(near: dst)
        let retiredSource = try operation.temporary(near: src)
        do {
            try copy(src, staged)
            let published = try LocalFileTreeVersion(at: staged, cancelled: cancelled)
            try source.verify(at: src, cancelled: cancelled)
            try operation.move(src, to: retiredSource)
            try source.verify(at: retiredSource, renamed: true, cancelled: cancelled)
            if let backup {
                try previousDestination?.verify()
                try operation.move(dst, to: backup)
            }
            try operation.move(staged, to: dst, rollbackVersion: published)
            try source.verify(at: retiredSource, renamed: true, cancelled: cancelled)
            try operation.commit()
        } catch {
            throw operation.rollback(error, discarding: staged)
        }

        do {
            try FileManager.default.removeItem(at: retiredSource)
        } catch {
            var message = L10n.format("Moved to %@. Could not remove the temporary source at %@. %@", "\(dst.path)", "\(retiredSource.path)", "\(error.localizedDescription)")
            if let backup { message += L10n.format(" The replaced item is backed up at %@.", "\(backup.path)") }
            throw PartialTransferError(message: message)
        }
    }

    static func undoReplacement(_ record: TransferRecord, backup: TransferBackup) throws {
        let fm = FileManager.default
        let operation = try LocalFileWorkspace.shared.begin()
        defer { operation.end() }
        let staged = try operation.temporary(near: record.dst)
        let inPlace = record.moved && sameVolume(record.dst, record.src.deletingLastPathComponent())
        let versionToDiscard: LocalFileTreeVersion?
        if record.moved {
            versionToDiscard = inPlace ? nil : try LocalFileTreeVersion(at: record.dst)
        } else {
            guard let version = backup.replacementVersion else { throw CocoaError(.fileReadUnknown) }
            try version.verify(at: record.dst, renamed: true)
            versionToDiscard = version
        }
        var copiedSource: URL?
        do {
            try operation.move(record.dst, to: staged)
            try operation.move(backup.url, to: record.dst, expected: backup.identity)
            if record.moved {
                try fm.createDirectory(at: record.src.deletingLastPathComponent(), withIntermediateDirectories: true)
                if inPlace {
                    try operation.move(staged, to: record.src)
                } else {
                    let temp = try operation.temporary(near: record.src)
                    copiedSource = temp
                    try fm.copyItem(at: staged, to: temp)
                    let published = try LocalFileTreeVersion(at: temp)
                    try operation.move(temp, to: record.src, rollbackVersion: published)
                }
            }
            try versionToDiscard?.verify(at: staged, renamed: true)
            try operation.commit()
        } catch {
            backup.keepForRecovery()
            throw operation.rollback(error, discarding: copiedSource)
        }
        if !inPlace { LocalFileWorkspace.shared.discard(staged) }
    }

    private func doTransfer(_ src: URL, to dst: URL) throws {
        if move {
            if Self.sameVolume(src, dst.deletingLastPathComponent()) {
                let s = size(of: src)
                try fm.moveItem(at: src, to: dst)
                control.add(s)
            } else {
                try Self.copyAcrossVolumes(src, to: dst, workspace: workspace, cancelled: { [control] in control.cancelled }, copy: copyTree)
            }
        } else {
            try copyTree(src, to: dst)
        }
    }

    // MARK: Copying

    private func copyTree(_ src: URL, to dst: URL) throws {
        try Self.copyTree(src, to: dst, moving: move, workspace: workspace, control: control)
    }

    static func copyTree(_ src: URL, to dst: URL, moving: Bool = false,
                         workspace: LocalFileWorkspace = .shared, control: TransferControl = TransferControl()) throws {
        if control.cancelled { throw CancellationError() }
        if workspace.isServiceDirectory(src) { throw CocoaError(.featureUnsupported) }
        let v = try? src.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if v?.isSymbolicLink == true || v?.isDirectory != true {
            try copyFile(src, to: dst, workspace: workspace, control: control)
            return
        }
        let fm = FileManager.default
        try fm.createDirectory(at: dst, withIntermediateDirectories: false)
        do {
            let children = try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil, options: [])
            for child in children {
                if workspace.isServiceDirectory(child) {
                    if moving { throw CocoaError(.fileWriteNoPermission) }
                    continue
                }
                try copyTree(child, to: dst.appending(path: child.lastPathComponent), moving: moving, workspace: workspace, control: control)
            }
        } catch {
            // A cancelled copy does not leave a half-copied folder behind.
            if control.cancelled { try? fm.removeItem(at: dst) }
            throw error
        }
        let meta = copyfile_flags_t(COPYFILE_ACL | COPYFILE_STAT | COPYFILE_XATTR)
        _ = copyfile(src.path, dst.path, nil, meta)
    }

    private static func copyFile(_ src: URL, to dst: URL, workspace: LocalFileWorkspace, control: TransferControl) throws {
        try copyRegularFile(src, to: dst, workspace: workspace, cancelled: { control.cancelled }) { _, delta in
            control.add(delta)
        }
    }

    static func copyRegularFile(_ src: URL, to dst: URL, workspace: LocalFileWorkspace,
                                cancelled: @escaping @Sendable () -> Bool, reportBytes: @escaping @Sendable (Int64, Int64) -> Void) throws {
        let ctx = CopyContext(cancelled: cancelled, progress: reportBytes)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }

        let callback: copyfile_callback_t = { what, stage, state, _, _, ctxPtr in
            guard let ctxPtr else { return Int32(COPYFILE_CONTINUE) }
            let c = Unmanaged<CopyContext>.fromOpaque(ctxPtr).takeUnretainedValue()
            if c.cancelled() { return Int32(COPYFILE_QUIT) }
            if what == Int32(COPYFILE_COPY_DATA), stage == Int32(COPYFILE_PROGRESS), let state {
                var copied: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                c.report(Int64(copied))
            }
            return Int32(COPYFILE_CONTINUE)
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(ctx).toOpaque())

        let flags = copyfile_flags_t(COPYFILE_ACL | COPYFILE_STAT | COPYFILE_XATTR | COPYFILE_DATA | COPYFILE_EXCL
                                     | COPYFILE_NOFOLLOW_SRC | COPYFILE_NOFOLLOW_DST)
        let result = copyfile(src.path, dst.path, state, flags)
        if result != 0 {
            let code = errno
            if code != EEXIST && workspace.supportsWorkspace(at: dst.deletingLastPathComponent()) { try? FileManager.default.removeItem(at: dst) }
            if cancelled() { throw CancellationError() }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        // Make sure bytes of very small files are counted too.
        let final = Int64((try? src.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        ctx.report(final)
    }

    // MARK: Helpers

    static func requiresCopyVersion(for directory: URL) -> Bool {
        guard let volume = try? directory.resourceValues(forKeys: [
            .volumeIsLocalKey, .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey
        ]) else { return false }
        return volume.volumeIsLocal == false || volume.volumeIsInternal == false
            || volume.volumeIsRemovable == true || volume.volumeIsEjectable == true
    }

    private static func canUndoReplacement(_ src: URL, at dst: URL, move: Bool, workspace: LocalFileWorkspace) -> Bool {
        workspace.supportsWorkspace(at: dst.deletingLastPathComponent())
            && (!move || workspace.supportsWorkspace(at: src.deletingLastPathComponent()))
    }

    private func resolve(src: URL, dst: URL) async -> ConflictChoice {
        let sv = try? src.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        let dv = try? dst.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        let srcDir = sv?.isDirectory ?? false
        let dstDir = dv?.isDirectory ?? false
        let replacementIsUndoable = Self.canUndoReplacement(src, at: dst, move: move, workspace: workspace)
        let info = ConflictInfo(src: src, dst: dst,
                                srcIsDir: srcDir, dstIsDir: dstDir,
                                srcSize: Int64(sv?.fileSize ?? 0), dstSize: Int64(dv?.fileSize ?? 0),
                                srcDate: sv?.contentModificationDate, dstDate: dv?.contentModificationDate,
                                replacementIsUndoable: replacementIsUndoable)
        return await resolve(info)
    }

    private func resolve(_ info: ConflictInfo) async -> ConflictChoice {
        if let sticky, (sticky != .merge || (info.srcIsDir && info.dstIsDir)),
           (sticky != .replace || (info.canReplace && stickyReplacementIsUndoable == info.replacementIsUndoable)) { return sticky }
        let answer = await ask(info)
        if answer.applyToAll {
            sticky = answer.choice
            stickyReplacementIsUndoable = info.replacementIsUndoable
        }
        return answer.choice
    }

    private func exists(_ url: URL) -> Bool {
        (try? fm.attributesOfItem(atPath: url.path)) != nil
    }

    private func uniqueURL(for url: URL) -> URL {
        let dir = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var n = 2
        var candidate = url
        repeat {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            candidate = dir.appending(path: name)
            n += 1
        } while exists(candidate)
        return candidate
    }

    private static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        let va = (try? a.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        let vb = (try? b.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        guard let va, let vb else { return false }
        return va.isEqual(vb)
    }

    private func size(of url: URL) -> Int64 {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
        if v?.isDirectory == true && v?.isSymbolicLink != true {
            var total: Int64 = 0
            if let e = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
                for case let u as URL in e {
                    if workspace.isServiceDirectory(u) {
                        e.skipDescendants()
                        continue
                    }
                    let r = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                    if r?.isRegularFile == true { total += Int64(r?.fileSize ?? 0) }
                }
            }
            return total
        }
        return Int64(v?.fileSize ?? 0)
    }
}
