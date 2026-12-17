import Foundation
import Darwin

// MARK: - Shared value types (no actor isolation, used from background work)

nonisolated struct ConflictInfo: Sendable {
    let name: String
    let srcIsDir: Bool
    let dstIsDir: Bool
    let srcSize: Int64
    let dstSize: Int64
    let srcDate: Date?
    let dstDate: Date?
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
    let name: String
    let size: Int64
    var done: Int64 = 0
    var state: State = .waiting
    var message: String?
    var failureCanRetry = true
}

nonisolated struct TransferSnapshot: Sendable {
    var done: Int64
    var total: Int64
    var name: String
    var files: [TransferFile]
}

/// Thread-safe state shared between the background engine and the UI.
nonisolated final class TransferControl: @unchecked Sendable {
    private let lock = NSLock()
    private var _cancelled = false
    private var _done: Int64 = 0
    private var _total: Int64 = 1
    private var _name = ""
    private var _files: [TransferFile] = []
    private var _current = -1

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
    func setTotal(_ v: Int64) { lock.lock(); _total = max(v, 1); lock.unlock() }
    func setName(_ n: String) { lock.lock(); _name = n; lock.unlock() }
    func setFiles(_ f: [TransferFile]) { lock.lock(); _files = f; lock.unlock() }
    func begin(_ i: Int) {
        lock.lock()
        _current = i
        if _files.indices.contains(i) { _files[i].state = .active }
        lock.unlock()
    }
    func finish(_ i: Int, _ state: TransferFile.State, message: String? = nil, failureCanRetry: Bool = true) {
        lock.lock()
        if _files.indices.contains(i) {
            _files[i].state = state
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
        return TransferSnapshot(done: _done, total: _total, name: _name, files: _files)
    }
}

nonisolated private final class CopyContext {
    let control: TransferControl
    var last: Int64 = 0
    init(control: TransferControl) { self.control = control }
    func report(_ copied: Int64) {
        let delta = copied - last
        last = copied
        if delta > 0 { control.add(delta) }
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
            guard let identity, FileObjectIdentity(at: url) == identity else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }
}

nonisolated private struct TransferMoveJournal {
    private var moves: [(item: FileMutationItem, to: URL)] = []

    mutating func move(_ from: URL, to: URL) throws {
        let item = FileMutationItem(from)
        try item.verify()
        try FileManager.default.moveItem(at: item.url, to: to)
        moves.append((item, to))
    }

    func rollback(_ original: Error, discarding copy: URL?) -> Error {
        var failures: [String] = []
        for move in moves.reversed() {
            do {
                try move.item.verify(at: move.to)
                try FileManager.default.moveItem(at: move.to, to: move.item.url)
            } catch {
                failures.append("Could not restore \(move.item.url.path) from \(move.to.path): \(error.localizedDescription)")
            }
        }
        if failures.isEmpty {
            if let copy { try? FileManager.default.removeItem(at: copy) }
            return original
        }
        return NSError(domain: "Filetor.TransferRollback", code: 1, userInfo: [
            NSLocalizedDescriptionKey: ([original.localizedDescription] + failures).joined(separator: "\n")
        ])
    }
}

nonisolated final class TransferEngine: @unchecked Sendable {
    private let fileSystems: FileSystems
    private let move: Bool
    private let control: TransferControl
    private let ask: @Sendable (ConflictInfo) async -> ConflictAnswer
    private var sticky: ConflictChoice?
    /// Everything that was copied or moved so far (read after `run` has finished).
    private(set) var records: [TransferRecord] = []
    private let fm = FileManager.default

    init(fileSystems: FileSystems,
         move: Bool,
         control: TransferControl,
         preset: ConflictChoice? = nil,
         ask: @escaping @Sendable (ConflictInfo) async -> ConflictAnswer) {
        self.fileSystems = fileSystems
        self.sticky = preset
        self.move = move
        self.control = control
        self.ask = ask
    }

    /// Returns a list of human readable failures (empty when everything went fine).
    func run(items: [(src: URL, dstDir: URL)]) async -> [String] {
        var failures: [String] = []
        let sizes = items.map { $0.src.isFileURL && $0.dstDir.isFileURL ? size(of: $0.src) : 0 }
        control.setFiles(items.enumerated().map {
            TransferFile(id: $0.offset, name: $0.element.src.lastPathComponent, size: sizes[$0.offset])
        })
        control.setTotal(sizes.reduce(0, +))

        for (i, item) in items.enumerated() {
            if control.cancelled { break }
            control.begin(i)
            do {
                guard fileSystems.allowsTransfer([item.src], to: item.dstDir, move: move) else {
                    throw CocoaError(.featureUnsupported)
                }
                if item.src.isFileURL && item.dstDir.isFileURL {
                    try await process(item.src, into: item.dstDir)
                } else {
                    control.setName(item.src.lastPathComponent)
                    try await fileSystems.transfer(item.src, into: item.dstDir, move: move) { [control] in control.cancelled }
                }
                control.finish(i, .done)
            } catch is CancellationError {
                control.cancelled = true
                control.finish(i, .cancelled)
                break
            } catch {
                let message = friendly(error)
                failures.append("\(item.src.lastPathComponent): \(message)")
                control.finish(i, .failed, message: message, failureCanRetry: !(error is PartialTransferError))
            }
        }
        control.cancelRemaining()
        return failures
    }

    /// A short reason for the transfer list. A lost network connection is the most common one.
    private func friendly(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain {
            switch Int32(ns.code) {
            case ENOTCONN, EHOSTDOWN, EHOSTUNREACH, ENETDOWN, ENETUNREACH, ETIMEDOUT, ECONNRESET, ECONNABORTED, ESTALE:
                return "The connection to the disk was lost"
            case ENOSPC:
                return "Not enough free space on the destination"
            case EACCES, EPERM:
                return "No permission to write to the destination"
            default:
                break
            }
        }
        return error.localizedDescription
    }

    // MARK: Core logic

    private func process(_ src: URL, into dstDir: URL) async throws {
        if control.cancelled { throw CancellationError() }
        let name = src.lastPathComponent
        control.setName(name)
        var dst = dstDir.appending(path: name)

        if dstDir.standardizedFileURL.path.hasPrefix(src.standardizedFileURL.path + "/") {
            throw NSError(domain: "Filetor", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "A folder cannot be copied into itself."])
        }

        var replace = false
        if src.standardizedFileURL.path == dst.standardizedFileURL.path {
            // Same place: a copy becomes a duplicate, a move does nothing.
            if move { control.add(size(of: src)); return }
            dst = uniqueURL(for: dst)
        } else if exists(dst) {
            let destinationIdentity = FileObjectIdentity(at: dst)
            let choice = await resolve(src: src, dst: dst)
            if control.cancelled { throw CancellationError() }
            switch choice {
            case .skip:
                control.add(size(of: src))
                return
            case .stop:
                throw CancellationError()
            case .keepBoth:
                dst = uniqueURL(for: dst)
            case .merge:
                try await merge(src, into: dst)
                return
            case .replace:
                try FileObjectIdentity.require(destinationIdentity, at: dst)
                replace = true
            }
        }
        try transferItem(src, to: dst, replace: replace)
    }

    private func merge(_ src: URL, into dst: URL) async throws {
        let children = try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil, options: [])
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            try await process(child, into: dst)
        }
        if move {
            // Remove the source folder only if everything was moved out of it.
            if (try? fm.contentsOfDirectory(atPath: src.path))?.isEmpty == true {
                try? fm.removeItem(at: src)
            }
        }
    }

    private func transferItem(_ src: URL, to dst: URL, replace: Bool) throws {
        let original = FileObjectIdentity(at: src)
        let backup: TransferBackup?
        if replace {
            var copied = false
            backup = try Self.replace(src, at: dst, move: move, cancelled: { [control] in control.cancelled }) { source, staged in
                copied = true
                try copyTree(source, to: staged)
            }
            if !copied { control.add(size(of: dst)) }
        } else {
            try doTransfer(src, to: dst)
            backup = nil
        }
        records.append(TransferRecord(src: src, dst: dst, moved: move, backup: backup,
                                      sourceIdentity: original, destinationIdentity: FileObjectIdentity(at: dst)))
    }

    static func replace(_ src: URL, at dst: URL, move: Bool, cancelled: () -> Bool = { false },
                        copy: (URL, URL) throws -> Void) throws -> TransferBackup {
        if let source = FileObjectIdentity(at: src), source == FileObjectIdentity(at: dst) {
            throw NSError(domain: "Filetor.Transfer", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The source and destination refer to the same item."
            ])
        }
        let dstFolder = dst.deletingLastPathComponent()
        let inPlace = move && sameVolume(src, dstFolder)
        let backup = temporarySibling(of: dst)
        if move && !inPlace {
            try copyAcrossVolumes(src, to: dst, backup: backup, cancelled: cancelled, copy: copy)
            return TransferBackup(backup)
        }
        let staged = temporarySibling(of: dst)
        let replacementVersion: LocalFileTreeVersion?
        var journal = TransferMoveJournal()
        do {
            if inPlace {
                try journal.move(src, to: staged)
                replacementVersion = nil
            } else {
                try copy(src, staged)
                replacementVersion = try LocalFileTreeVersion(at: staged, cancelled: cancelled)
            }
            try journal.move(dst, to: backup)
            try journal.move(staged, to: dst)
        } catch {
            throw journal.rollback(error, discarding: inPlace ? nil : staged)
        }
        return TransferBackup(backup, replacementVersion: replacementVersion)
    }

    static func copyAcrossVolumes(_ src: URL, to dst: URL, backup: URL? = nil, cancelled: () -> Bool = { false },
                                  copy: (URL, URL) throws -> Void) throws {
        let source = try LocalFileTreeVersion(at: src, cancelled: cancelled)
        let previousDestination = backup.map { _ in FileMutationItem(dst) }
        let staged = temporarySibling(of: dst)
        let retiredSource = temporarySibling(of: src)
        var journal = TransferMoveJournal()
        do {
            try copy(src, staged)
            try source.verify(at: src, cancelled: cancelled)
            try journal.move(src, to: retiredSource)
            try source.verify(at: retiredSource, renamed: true, cancelled: cancelled)
            if let backup {
                try previousDestination?.verify()
                try journal.move(dst, to: backup)
            }
            try journal.move(staged, to: dst)
            try source.verify(at: retiredSource, renamed: true, cancelled: cancelled)
        } catch {
            throw journal.rollback(error, discarding: staged)
        }

        do {
            try FileManager.default.removeItem(at: retiredSource)
        } catch {
            var message = "Moved to \(dst.path). Could not remove the temporary source at \(retiredSource.path). \(error.localizedDescription)"
            if let backup { message += " The replaced item is backed up at \(backup.path)." }
            throw PartialTransferError(message: message)
        }
    }

    static func undoReplacement(_ record: TransferRecord, backup: TransferBackup) throws {
        let fm = FileManager.default
        let staged = temporarySibling(of: record.dst)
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
        var journal = TransferMoveJournal()
        do {
            try journal.move(record.dst, to: staged)
            try journal.move(backup.url, to: record.dst)
            if record.moved {
                try fm.createDirectory(at: record.src.deletingLastPathComponent(), withIntermediateDirectories: true)
                if inPlace {
                    try journal.move(staged, to: record.src)
                } else {
                    let temp = temporarySibling(of: record.src)
                    copiedSource = temp
                    try fm.copyItem(at: staged, to: temp)
                    try journal.move(temp, to: record.src)
                }
            }
            try versionToDiscard?.verify(at: staged, renamed: true)
        } catch {
            backup.keepForRecovery()
            throw journal.rollback(error, discarding: copiedSource)
        }
        if !inPlace { try? fm.removeItem(at: staged) }
    }

    private static func temporarySibling(of url: URL) -> URL {
        url.deletingLastPathComponent().appending(path: ".filetor-\(UUID().uuidString)", directoryHint: .notDirectory)
    }

    private func doTransfer(_ src: URL, to dst: URL) throws {
        if move {
            if Self.sameVolume(src, dst.deletingLastPathComponent()) {
                let s = size(of: src)
                try fm.moveItem(at: src, to: dst)
                control.add(s)
            } else {
                try Self.copyAcrossVolumes(src, to: dst, cancelled: { [control] in control.cancelled }, copy: copyTree)
            }
        } else {
            try copyTree(src, to: dst)
        }
    }

    // MARK: Copying

    private func copyTree(_ src: URL, to dst: URL) throws {
        if control.cancelled { throw CancellationError() }
        let v = try? src.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if v?.isSymbolicLink == true || v?.isDirectory != true {
            try copyFile(src, to: dst)
            return
        }
        try fm.createDirectory(at: dst, withIntermediateDirectories: false)
        do {
            let children = try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil, options: [])
            for child in children {
                try copyTree(child, to: dst.appending(path: child.lastPathComponent))
            }
        } catch {
            // A cancelled copy does not leave a half-copied folder behind.
            if control.cancelled { try? fm.removeItem(at: dst) }
            throw error
        }
        let meta = copyfile_flags_t(COPYFILE_ACL | COPYFILE_STAT | COPYFILE_XATTR)
        _ = copyfile(src.path, dst.path, nil, meta)
    }

    private func copyFile(_ src: URL, to dst: URL) throws {
        let ctx = CopyContext(control: control)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }

        let callback: copyfile_callback_t = { what, stage, state, _, _, ctxPtr in
            guard let ctxPtr else { return Int32(COPYFILE_CONTINUE) }
            let c = Unmanaged<CopyContext>.fromOpaque(ctxPtr).takeUnretainedValue()
            if c.control.cancelled { return Int32(COPYFILE_QUIT) }
            if what == Int32(COPYFILE_COPY_DATA), stage == Int32(COPYFILE_PROGRESS), let state {
                var copied: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                c.report(Int64(copied))
            }
            return Int32(COPYFILE_CONTINUE)
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(ctx).toOpaque())

        let flags = copyfile_flags_t(COPYFILE_ACL | COPYFILE_STAT | COPYFILE_XATTR | COPYFILE_DATA
                                     | COPYFILE_NOFOLLOW_SRC | COPYFILE_NOFOLLOW_DST)
        let result = copyfile(src.path, dst.path, state, flags)
        if result != 0 {
            let code = errno
            try? fm.removeItem(at: dst)
            if control.cancelled { throw CancellationError() }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        // Make sure bytes of very small files are counted too.
        let final = size(of: src)
        if ctx.last < final { control.add(final - ctx.last) }
    }

    // MARK: Helpers

    private func resolve(src: URL, dst: URL) async -> ConflictChoice {
        let sv = try? src.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        let dv = try? dst.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        let srcDir = sv?.isDirectory ?? false
        let dstDir = dv?.isDirectory ?? false
        let canMerge = srcDir && dstDir

        if let sticky, sticky != .merge || canMerge { return sticky }
        let info = ConflictInfo(name: src.lastPathComponent,
                                srcIsDir: srcDir, dstIsDir: dstDir,
                                srcSize: Int64(sv?.fileSize ?? 0), dstSize: Int64(dv?.fileSize ?? 0),
                                srcDate: sv?.contentModificationDate, dstDate: dv?.contentModificationDate)
        let answer = await ask(info)
        if answer.applyToAll { sticky = answer.choice }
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
                    let r = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                    if r?.isRegularFile == true { total += Int64(r?.fileSize ?? 0) }
                }
            }
            return total
        }
        return Int64(v?.fileSize ?? 0)
    }
}
