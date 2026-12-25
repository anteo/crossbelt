import Darwin
import Foundation

/// Owns the service files for one Crossbelt process, with storage on the volume of each item.
nonisolated final class LocalFileWorkspace: @unchecked Sendable {
    static let shared: LocalFileWorkspace = {
        let fm = FileManager.default
        // Hosted tests run in Crossbelt.app and must not recover real application sessions.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            let root = fm.temporaryDirectory.appending(path: "CrossbeltTests-\(getpid())", directoryHint: .isDirectory)
            return LocalFileWorkspace(root: root)
        }
        let root = fm.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Crossbelt/File Operations", directoryHint: .isDirectory)
        return LocalFileWorkspace(root: root)
    }()

    nonisolated fileprivate struct Move: Codable, Sendable {
        let from: URL
        let to: URL
        let identity: FileObjectIdentity
        let completesOperation: Bool
        let completesWhenRemoved: Bool
        let destinationIsPrivate: Bool
        let rollbackFingerprint: Data?
        var publishedChange: LocalFileTreeVersion.Timestamp?

        func verifyForRollback(at url: URL, published: Bool) throws {
            guard let rollbackFingerprint else { return }
            let actual = try LocalFileTreeVersion(at: url)
            guard try actual.recoveryFingerprint() == rollbackFingerprint,
                  !published || (publishedChange != nil && actual.rootChange == publishedChange) else {
                throw NSError(domain: "Crossbelt.ChangedItem", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: L10n.format("The published copy at %@ could have changed.", "\(url.path)")
                ])
            }
        }

        func restore() throws {
            if FileObjectIdentity(at: from) == identity {
                if destinationIsPrivate, LocalFileWorkspace.pathExists(to) {
                    // A private slot is allocated exclusively for this move. Preserve an unexpected occupant.
                    throw CocoaError(.fileWriteFileExists)
                }
                try verifyForRollback(at: from, published: false)
                return
            }
            try FileObjectIdentity.require(identity, at: to)
            try verifyForRollback(at: to, published: true)
            try LocalFileWorkspace.renameExclusively(to, to: from)
            try FileObjectIdentity.require(identity, at: from)
            if rollbackFingerprint != nil {
                do { try verifyForRollback(at: from, published: false) }
                catch {
                    // Someone may have edited the published object during the rename.
                    // Keep the journal entry even if we can return it to the public path.
                    if FileObjectIdentity(at: from) == identity { try? LocalFileWorkspace.renameExclusively(from, to: to) }
                    throw error
                }
            }
        }
    }

    nonisolated private struct Storage: Codable {
        let folder: URL
        let volumeID: String?
        let device: dev_t

        func available(to workspace: LocalFileWorkspace) -> Bool {
            let anchor = LocalFileWorkspace.pathExists(folder) ? folder : folder.deletingLastPathComponent()
            guard workspace.supportsWorkspace(at: anchor),
                  let mounted = try? anchor.resourceValues(forKeys: [.volumeUUIDStringKey]) else { return false }
            if let volumeID { return volumeID == mounted.volumeUUIDString }
            return LocalFileWorkspace.device(at: anchor) == device
        }
    }

    nonisolated private struct Journal: Codable {
        var formatVersion = 2
        var storage: [Storage] = []
        var operations: [UUID: [Move]] = [:]

        static func read(from folder: URL) throws -> Self {
            let journal = try JSONDecoder().decode(Self.self, from: Data(contentsOf: Self.url(in: folder)))
            guard journal.formatVersion == 2 else { throw CocoaError(.fileReadCorruptFile) }
            return journal
        }

        func write(to folder: URL) throws {
            try JSONEncoder().encode(self).write(to: Self.url(in: folder), options: .atomic)
        }

        private static func url(in folder: URL) -> URL { folder.appending(path: "journal.json") }
    }

    /// One in-flight operation. End it explicitly after committing or rolling back its moves.
    nonisolated final class Operation {
        private let owner: LocalFileWorkspace
        fileprivate let id = UUID()
        private var moves: [(move: Move, recorded: Bool)] = []
        private var folders: Set<URL> = []
        private var ended = false

        fileprivate init(owner: LocalFileWorkspace) { self.owner = owner }

        func temporary(near item: URL, directory: Bool = false, pathExtension: String = "") throws -> URL {
            let location = try owner.temporary(near: item, operation: id, directory: directory, pathExtension: pathExtension)
            if let folder = location.folder { folders.insert(folder) }
            return location.url
        }

        func exportFile() throws -> URL {
            try temporary(near: owner.root.appending(path: "Export"))
        }

        func exportFile(named name: String) throws -> URL {
            try exportFile().deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory)
        }

        func move(_ from: URL, to: URL, expected: FileObjectIdentity? = nil, completesOperation: Bool = false,
                  completesWhenRemoved: Bool = false, rollbackVersion: LocalFileTreeVersion? = nil) throws {
            let identity = expected ?? FileObjectIdentity(at: from)
            try FileObjectIdentity.require(identity, at: from)
            guard let identity else { throw CocoaError(.fileReadNoSuchFile) }
            let destinationIsPrivate = folders.contains { $0.path == to.deletingLastPathComponent().path }
            var move = Move(from: from, to: to, identity: identity, completesOperation: completesOperation,
                            completesWhenRemoved: completesWhenRemoved, destinationIsPrivate: destinationIsPrivate,
                            rollbackFingerprint: try rollbackVersion?.recoveryFingerprint(), publishedChange: nil)
            let recorded = owner.supportsWorkspace(at: from.deletingLastPathComponent())
                && owner.supportsWorkspace(at: to.deletingLastPathComponent())
            if recorded { try owner.append(move, to: id) }
            moves.append((move, recorded))
            try FileObjectIdentity.require(identity, at: from)
            if recorded {
                try LocalFileWorkspace.renameExclusively(from, to: to)
            } else {
                try FileManager.default.moveItem(at: from, to: to)
            }
            try FileObjectIdentity.require(identity, at: to)
            if move.rollbackFingerprint != nil {
                let published = try LocalFileTreeVersion(at: to)
                guard try published.recoveryFingerprint() == move.rollbackFingerprint else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                move.publishedChange = published.rootChange
                if recorded { try owner.updateLastMove(move, in: id) }
                moves[moves.count - 1].move = move
            }
        }

        func commit() throws {
            try owner.complete(id)
            moves.removeAll()
        }

        func rollback(_ original: Error, discarding copy: URL? = nil) -> Error {
            while let step = moves.last {
                do {
                    if step.recorded {
                        try step.move.restore()
                        try owner.removeLastMove(from: id)
                    } else if FileObjectIdentity(at: step.move.from) != step.move.identity {
                        try FileObjectIdentity.require(step.move.identity, at: step.move.to)
                        try FileManager.default.moveItem(at: step.move.to, to: step.move.from)
                    }
                    moves.removeLast()
                } catch {
                    let message = L10n.format("%@\nCould not restore %@ from %@: %@", "\(original.localizedDescription)", "\(step.move.from.path)", "\(step.move.to.path)", "\(error.localizedDescription)")
                    return NSError(domain: "Crossbelt.FileOperations", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
                }
            }
            if let copy { owner.discard(copy) }
            return original
        }

        func end() {
            guard !ended else { return }
            ended = true
            if moves.isEmpty {
                for folder in folders { _ = folder.path.withCString { rmdir($0) } }
            }
            owner.endOperation()
        }

        deinit { end() }
    }

    nonisolated final class ExportedCopy: Sendable {
        let url: URL
        private let owner: LocalFileWorkspace

        init(url: URL, owner: LocalFileWorkspace) {
            self.url = url
            self.owner = owner
        }

        func recover() throws -> URL {
            let recovery = owner.root.deletingLastPathComponent().appending(path: "Unsynced Remote Files", directoryHint: .isDirectory)
            let folder = recovery.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try owner.fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard LocalFileWorkspace.isPrivateDirectory(recovery), LocalFileWorkspace.isPrivateDirectory(folder) else {
                throw CocoaError(.fileWriteNoPermission)
            }
            let destination = folder.appending(path: url.lastPathComponent, directoryHint: .notDirectory)
            try owner.fm.moveItem(at: url, to: destination)
            return destination
        }

        deinit { owner.discard(url.deletingLastPathComponent()) }
    }

    private let root: URL
    private let eligibleVolume: @Sendable (URL) -> Bool
    private let sessionID = UUID().uuidString
    private let condition = NSCondition()
    private var descriptor: Int32?
    private var journal = Journal()
    private var active = 0
    private var closing = false
    private var scanned = false
    private let fm = FileManager.default

    init(root: URL, eligibleVolume: @escaping @Sendable (URL) -> Bool = { directory in
        guard let volume = try? directory.resourceValues(forKeys: [
            .volumeIsLocalKey, .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey
        ]) else { return false }
        return LocalFileWorkspace.supportsWorkspace(local: volume.volumeIsLocal, builtIn: volume.volumeIsInternal,
                                                    removable: volume.volumeIsRemovable, ejectable: volume.volumeIsEjectable)
    }) {
        self.root = root.resolvingSymlinksInPath()
        self.eligibleVolume = eligibleVolume
    }

    func supportsWorkspace(at directory: URL) -> Bool { directory.isFileURL && eligibleVolume(directory) }

    static func supportsWorkspace(local: Bool?, builtIn: Bool?, removable: Bool?, ejectable: Bool?) -> Bool {
        local == true && builtIn == true && removable == false && ejectable == false
    }

    private static let volumeDirectoryName = ".Crossbelt Operations-\(getuid())"
    private static let volumeMarkerName = "owner"
    private static let volumeMarker = Data("com.anteo.Crossbelt file operations".utf8)

    func isServiceDirectory(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        if url.lastPathComponent == root.lastPathComponent, url.resolvingSymlinksInPath().path == root.path { return true }
        guard url.lastPathComponent == Self.volumeDirectoryName, Self.isPrivateDirectory(url), supportsWorkspace(at: url) else { return false }
        return hasVolumeMarker(url)
    }

    func isInsideServiceDirectory(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        var candidate = url.resolvingSymlinksInPath()
        while true {
            if isServiceDirectory(candidate) { return true }
            let parent = candidate.deletingLastPathComponent()
            guard !parent.path.isEmpty, parent.path.count < candidate.path.count else { return false }
            candidate = parent
        }
    }

    func containsPrimaryServiceDirectory(_ url: URL) -> Bool {
        root.path.hasPrefix(url.resolvingSymlinksInPath().path + "/")
    }

    private var session: URL { root.appending(path: sessionID, directoryHint: .isDirectory) }

    deinit { if let descriptor { Darwin.close(descriptor) } }

    func begin() throws -> Operation {
        condition.lock()
        defer { condition.unlock() }
        guard !closing else { throw CancellationError() }
        active += 1
        return Operation(owner: self)
    }

    func beginExport() throws -> Operation {
        let operation = try begin()
        condition.lock()
        defer { condition.unlock() }
        try ensureSession()
        return operation
    }

    private func endOperation() {
        condition.lock()
        active -= 1
        condition.broadcast()
        condition.unlock()
    }

    func discard(_ url: URL, expected: FileObjectIdentity? = nil) {
        if let expected, FileObjectIdentity(at: url) != expected { return }
        try? fm.removeItem(at: url)
    }

    /// Run once at startup. Other processes own their session locks until they exit.
    func recoverPreviousSessions() -> [String] {
        condition.lock()
        let shouldScan = !scanned
        scanned = true
        condition.unlock()
        guard shouldScan, supportsWorkspace(at: root),
              let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        return folders.filter { $0.lastPathComponent != sessionID && UUID(uuidString: $0.lastPathComponent) != nil }
            .flatMap { folder -> [String] in
                guard Self.isPrivateDirectory(folder), let fd = try? Self.lockFile(in: folder, create: false) else { return [] }
                defer { Darwin.close(fd) }
                return recoverAndClean(folder)
            }
    }

    /// Called off the main actor during orderly termination.
    func finishSession() {
        condition.lock()
        closing = true
        while active > 0 { condition.wait() }
        defer { condition.unlock() }
        guard let descriptor else { return }
        // A live rollback failure may need another attempt, just like an interrupted operation.
        _ = recoverAndClean(session)
        Darwin.close(descriptor)
        self.descriptor = nil
    }

    private func ensureSession() throws {
        guard descriptor == nil else { return }
        var existingParent = root
        while !Self.pathExists(existingParent) {
            let parent = existingParent.deletingLastPathComponent()
            guard !parent.path.isEmpty, parent.path.count < existingParent.path.count else { throw CocoaError(.fileWriteUnknown) }
            existingParent = parent
        }
        guard supportsWorkspace(at: existingParent) else { throw CocoaError(.featureUnsupported) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard Self.isPrivateDirectory(root) else { throw CocoaError(.fileWriteNoPermission) }
        // Publish the session only after both its lock and its initial journal exist.
        let preparing = root.appending(path: ".\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: preparing, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let fd = try Self.lockFile(in: preparing, create: true)
            do {
                try journal.write(to: preparing)
                try Self.renameExclusively(preparing, to: session)
            } catch {
                Darwin.close(fd)
                throw error
            }
            descriptor = fd
        } catch {
            try? fm.removeItem(at: preparing)
            throw error
        }
    }

    private func temporary(near item: URL, operation: UUID, directory: Bool, pathExtension suffix: String) throws -> (url: URL, folder: URL?) {
        let parent = item.deletingLastPathComponent()
        guard supportsWorkspace(at: parent) else { throw CocoaError(.featureUnsupported) }
        let name = UUID().uuidString + (suffix.isEmpty ? "" : ".\(suffix)")
        let hint: URL.DirectoryHint = directory ? .isDirectory : .notDirectory
        let volume = try parent.resourceValues(forKeys: [.volumeUUIDStringKey])
        guard let device = Self.device(at: parent) else {
            throw CocoaError(.fileWriteUnknown)
        }
        condition.lock()
        defer { condition.unlock() }
        try ensureSession()
        let folder: URL
        if Self.device(at: session) == device {
            folder = session.appending(path: "Files", directoryHint: .isDirectory)
        } else {
            let storageRoot = try volumeStorageRoot(parent: parent, device: device)
            try fm.createDirectory(at: storageRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard Self.isPrivateDirectory(storageRoot) else { throw CocoaError(.fileWriteNoPermission) }
            let marker = storageRoot.appending(path: Self.volumeMarkerName)
            if !Self.pathExists(marker) { try Self.volumeMarker.write(to: marker, options: .atomic) }
            guard hasVolumeMarker(storageRoot) else { throw CocoaError(.fileWriteNoPermission) }
            folder = storageRoot.appending(path: sessionID, directoryHint: .isDirectory)
        }
        if !journal.storage.contains(where: { $0.folder == folder }) {
            var updated = journal
            updated.storage.append(Storage(folder: folder, volumeID: volume.volumeUUIDString, device: device))
            try save(updated)
        }
        let operationFolder = folder.appending(path: operation.uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: operationFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard Self.isPrivateDirectory(folder), Self.isPrivateDirectory(operationFolder), Self.device(at: operationFolder) == device else {
            throw CocoaError(.fileWriteNoPermission)
        }
        return (operationFolder.appending(path: name, directoryHint: hint), operationFolder)
    }

    private func volumeStorageRoot(parent: URL, device: dev_t) throws -> URL {
        var candidate = parent.resolvingSymlinksInPath()
        var writable: URL?
        while Self.device(at: candidate) == device {
            if fm.isWritableFile(atPath: candidate.path) { writable = candidate }
            let ancestor = candidate.deletingLastPathComponent()
            guard !ancestor.path.isEmpty, ancestor.path.count < candidate.path.count else { break }
            candidate = ancestor
        }
        guard let writable else { throw CocoaError(.fileWriteNoPermission) }
        return writable.appending(path: Self.volumeDirectoryName, directoryHint: .isDirectory)
    }

    private func hasVolumeMarker(_ folder: URL) -> Bool {
        let url = folder.appending(path: Self.volumeMarkerName)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, values.fileSize == Self.volumeMarker.count else { return false }
        return (try? Data(contentsOf: url)) == Self.volumeMarker
    }

    private func save(_ updated: Journal) throws {
        try updated.write(to: session)
        journal = updated
    }

    private func append(_ move: Move, to operation: UUID) throws {
        condition.lock()
        defer { condition.unlock() }
        try ensureSession()
        var updated = journal
        updated.operations[operation, default: []].append(move)
        try save(updated)
    }

    private func removeLastMove(from operation: UUID) throws {
        condition.lock()
        defer { condition.unlock() }
        var updated = journal
        updated.operations[operation]?.removeLast()
        if updated.operations[operation]?.isEmpty == true { updated.operations[operation] = nil }
        try save(updated)
    }

    private func updateLastMove(_ move: Move, in operation: UUID) throws {
        condition.lock()
        defer { condition.unlock() }
        var updated = journal
        guard let index = updated.operations[operation]?.indices.last else { throw CocoaError(.fileWriteUnknown) }
        updated.operations[operation]?[index] = move
        try save(updated)
    }

    private func complete(_ operation: UUID) throws {
        condition.lock()
        defer { condition.unlock() }
        guard journal.operations[operation] != nil else { return }
        var updated = journal
        updated.operations[operation] = nil
        try save(updated)
    }

    private func recoverAndClean(_ folder: URL) -> [String] {
        guard var current = try? Journal.read(from: folder) else {
            return [L10n.format("Crossbelt could not read the file operations journal at %@.", "\(folder.path)")]
        }
        var issues: [String] = []
        for (id, steps) in current.operations {
            do {
                if let last = steps.last,
                   supportsWorkspace(at: last.to.deletingLastPathComponent()),
                   (last.completesOperation && FileObjectIdentity(at: last.to) == last.identity)
                   || (last.completesWhenRemoved && Self.removalReachedDisk(last)) {
                    var updated = current
                    updated.operations[id] = nil
                    try updated.write(to: folder)
                    current = updated
                    continue
                }
                for step in steps.reversed() {
                    guard supportsWorkspace(at: step.from.deletingLastPathComponent()),
                          supportsWorkspace(at: step.to.deletingLastPathComponent()) else {
                        throw CocoaError(.featureUnsupported)
                    }
                    try step.restore()
                    var updated = current
                    updated.operations[id]?.removeLast()
                    if updated.operations[id]?.isEmpty == true { updated.operations[id] = nil }
                    try updated.write(to: folder)
                    current = updated
                }
            } catch {
                let paths = steps.map(\.to.path).joined(separator: "\n")
                issues.append(L10n.format("Crossbelt could not finish recovering an interrupted operation. Check these paths:\n%@\n%@", "\(paths)", "\(error.localizedDescription)"))
            }
        }
        // An interrupted Undo can still need a reserve from an already committed operation.
        // Until recovery resolves every step, leave all of this session's files in place.
        guard current.operations.isEmpty else { return issues }
        var removable = true
        for storage in current.storage {
            guard storage.available(to: self) else { removable = false; continue }
            do {
                if !Self.pathExists(storage.folder) { continue }
                guard Self.isPrivateDirectory(storage.folder) else { throw CocoaError(.fileWriteNoPermission) }
                let files = try fm.contentsOfDirectory(at: storage.folder, includingPropertiesForKeys: nil)
                for file in files {
                    guard UUID(uuidString: file.lastPathComponent) != nil, Self.isPrivateDirectory(file) else {
                        removable = false
                        continue
                    }
                    try fm.removeItem(at: file)
                }
                if try fm.contentsOfDirectory(atPath: storage.folder.path).isEmpty { try fm.removeItem(at: storage.folder) }
            } catch {
                removable = false
                issues.append(L10n.format("Crossbelt could not clean up %@: %@", "\(storage.folder.path)", "\(error.localizedDescription)"))
            }
        }
        if removable, let names = try? fm.contentsOfDirectory(atPath: folder.path),
           Set(names).isSubset(of: ["journal.json", "lock"]) {
            try? fm.removeItem(at: folder)
        }
        return issues
    }

    private static func device(at url: URL) -> dev_t? {
        var attributes = stat()
        guard url.path.withCString({ stat($0, &attributes) }) == 0 else { return nil }
        return attributes.st_dev
    }

    private static func pathExists(_ url: URL) -> Bool {
        var attributes = stat()
        return url.path.withCString { lstat($0, &attributes) == 0 || errno != ENOENT }
    }

    private static func removalReachedDisk(_ move: Move) -> Bool {
        guard let stagingDevice = device(at: move.to.deletingLastPathComponent()),
              device(at: move.from.deletingLastPathComponent()) == stagingDevice else { return false }
        return !pathExists(move.from) && !pathExists(move.to)
    }

    private static func isPrivateDirectory(_ url: URL) -> Bool {
        var attributes = stat()
        guard url.path.withCString({ lstat($0, &attributes) }) == 0 else { return false }
        return attributes.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
            && attributes.st_uid == getuid() && attributes.st_mode & 0o077 == 0
    }

    private static func lockFile(in folder: URL, create: Bool) throws -> Int32 {
        let flags = O_RDWR | O_CLOEXEC | O_NOFOLLOW | (create ? O_CREAT | O_EXCL : 0)
        let fd = folder.appending(path: "lock").path.withCString { Darwin.open($0, flags, 0o600) }
        guard fd >= 0 else { throw posixError() }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let error = posixError()
            Darwin.close(fd)
            throw error
        }
        return fd
    }

    static func renameExclusively(_ source: URL, to target: URL) throws {
        let result = source.path.withCString { from in
            target.path.withCString { to in renamex_np(from, to, UInt32(RENAME_EXCL)) }
        }
        if result == 0 { return }
        let error = posixError()
        // A writable local volume may not implement exclusive rename flags.
        guard error.code == .ENOTSUP || error.code == .EOPNOTSUPP else { throw error }
        guard let sourceDevice = device(at: source.deletingLastPathComponent()),
              device(at: target.deletingLastPathComponent()) == sourceDevice else { throw error }
        try FileManager.default.moveItem(at: source, to: target)
    }

    private static func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
