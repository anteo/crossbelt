import Foundation
import Observation

@Observable
final class ConnectionSessions {
    nonisolated struct MountedShare: Equatable, Sendable {
        let root: URL
        let address: String?

        func represents(_ session: Active) -> Bool {
            guard session.provider == nil, root.standardizedFileURL.path == session.root.standardizedFileURL.path else { return false }
            return session.remountAddress == nil || session.remountAddress == address
        }

        func matches(_ connection: SavedConnection) -> Bool {
            guard connection.kind.usesSystemMount, let saved = connection.url,
                  let address, let remote = URL(string: address),
                  saved.scheme?.lowercased() == remote.scheme?.lowercased(),
                  saved.host?.lowercased() == remote.host?.lowercased(), saved.port == remote.port,
                  saved.user == nil || saved.user == remote.user else { return false }
            return saved.pathComponents.filter { $0 != "/" } == remote.pathComponents.filter { $0 != "/" }
        }
    }

    nonisolated struct Active: Sendable {
        var connection: SavedConnection
        let root: URL
        var secrets: ConnectionSecrets?
        let provider: (any RemoteConnectionProvider)?
        var remountAddress: String?

        var usable: Bool {
            if let provider { return provider.isConnected }
            // A disconnected share can leave an empty directory in /Volumes.
            guard let values = try? root.resourceValues(forKeys: [.volumeURLKey, .volumeURLForRemountingKey]),
                  values.volume?.standardizedFileURL.path == root.standardizedFileURL.path else { return false }
            guard let remountAddress else { return true }
            return values.volumeURLForRemounting.flatMap { SavedConnection.historyAddress($0.absoluteString) } == remountAddress
        }

        func resolve(_ path: [String]) -> URL {
            path.reduce(root) { $0.appending(path: $1, directoryHint: .isDirectory) }
        }
    }

    var active: [UUID: Active] = [:]
    var opening: UUID?
    private var ejectingMountPaths: Set<String> = []
    var generation = UUID()

    func isEjectingMount(at root: URL) -> Bool {
        ejectingMountPaths.contains(root.standardizedFileURL.path)
    }

    func isEjectingConnection(_ id: UUID) -> Bool {
        guard let session = active[id], session.provider == nil else { return false }
        return isEjectingMount(at: session.root)
    }

    func beginEjectingMount(at root: URL) -> Bool {
        ejectingMountPaths.insert(root.standardizedFileURL.path).inserted
    }

    func finishEjectingMount(at root: URL) {
        ejectingMountPaths.remove(root.standardizedFileURL.path)
    }

    func recognizeMountedShares(_ mounts: [MountedShare], saved: [SavedConnection]) {
        for connection in saved where connection.kind.usesSystemMount {
            if let session = active[connection.id], session.connection.matchesEndpoint(connection),
               mounts.contains(where: { $0.represents(session) }) { continue }
            let matches = mounts.filter { $0.matches(connection) }
            guard matches.count == 1, let mount = matches.first else { continue }
            active[connection.id] = Active(connection: connection, root: mount.root, provider: nil, remountAddress: mount.address)
        }
    }

    func representedMountPaths(_ mounts: [MountedShare], saved: [SavedConnection]) -> Set<String> {
        let sessions = saved.compactMap { connection in
            active[connection.id].flatMap { $0.connection.matchesEndpoint(connection) ? $0 : nil }
        }
        return Set(mounts.filter { mount in sessions.contains(where: { mount.represents($0) }) }
            .map { $0.root.standardizedFileURL.path })
    }

    func recordMount(_ root: URL, requested: URL, in store: ConnectionStore) {
        let volume = (try? root.resourceValues(forKeys: [.volumeURLKey]).volume) ?? root
        let address = Self.mountAddress(volume, requested: requested)
        guard var connection = SavedConnection.from(address) else { return }
        if let saved = store.items.first(where: { $0.address == connection.address && $0.kind == connection.kind }) {
            connection = saved
        } else if let prior = active.values.first(where: { $0.root == volume && $0.connection.address == connection.address }) {
            connection = prior.connection
        }
        active[connection.id] = Active(connection: connection, root: volume, provider: nil, remountAddress: Self.remountAddress(volume))
    }

    nonisolated static func remountAddress(_ root: URL) -> String? {
        let remote = try? root.resourceValues(forKeys: [.volumeURLForRemountingKey]).volumeURLForRemounting
        return remote.flatMap { SavedConnection.historyAddress($0.absoluteString) }
    }

    static func mountAddress(_ root: URL, requested: URL) -> URL {
        // Mounting a bare SMB host can open the system share picker. Record the selected share.
        if requested.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty,
           let clean = remountAddress(root), let url = URL(string: clean) {
            return url
        }
        return requested
    }

    func containing(_ url: URL, preferSaved store: ConnectionStore) -> Active? {
        active.values.filter { $0.usable && FileReference.relativePath(of: url, under: $0.root) != nil }
            .sorted {
                let left = $0.root.pathComponents.count
                let right = $1.root.pathComponents.count
                if left != right { return left > right }
                let leftSaved = store.item($0.connection.id) != nil
                let rightSaved = store.item($1.connection.id) != nil
                if leftSaved != rightSaved { return leftSaved }
                return $0.connection.id.uuidString < $1.connection.id.uuidString
            }.first
    }
}

struct ConnectionSheetRequest: Identifiable {
    enum Purpose: Equatable { case connect, edit, save }
    let id = UUID()
    var connection: SavedConnection
    let pane: PaneModel
    var purpose: Purpose = .connect
    var targetPath: [String]?
    var favoritePaths: [[String]] = []
    var verification: SSHHostVerification?
    var error: String?
    var diagnostic: ConnectionDiagnostic?
}

extension AppModel {
    func showConnectionForm(_ connection: SavedConnection = SavedConnection(), in pane: PaneModel? = nil) {
        connectionSheet = ConnectionSheetRequest(connection: connection, pane: pane ?? active)
    }

    func editConnection(_ connection: SavedConnection) {
        connectionSheet = ConnectionSheetRequest(connection: connection, pane: active, purpose: .edit)
    }

    func canSaveConnection(in pane: PaneModel) -> Bool {
        guard let directory = pane.fileDirectory,
              let session = connectionSessions.containing(directory, preferSaved: connections) else { return false }
        return connections.item(session.connection.id) == nil
    }

    func saveCurrentConnection(in pane: PaneModel) {
        guard let directory = pane.fileDirectory,
              let session = connectionSessions.containing(directory, preferSaved: connections),
              connections.item(session.connection.id) == nil,
              let path = FileReference.relativePath(of: directory, under: session.root) else { return }
        var connection = session.connection
        connection.startPath = path
        connectionSheet = ConnectionSheetRequest(connection: connection, pane: pane, purpose: .save)
    }

    func canFavorite(_ item: FileItem) -> Bool {
        item.isDirectory && (item.url.isFileURL || connectionSessions.containing(item.url, preferSaved: connections) != nil)
    }

    func addFavorites(_ urls: [URL], in pane: PaneModel, before: URL? = nil) {
        var unsaved: ConnectionSheetRequest?
        for url in urls {
            if let session = connectionSessions.containing(url, preferSaved: connections),
               let path = FileReference.relativePath(of: url, under: session.root) {
                let connection = session.connection
                if connections.item(connection.id) != nil {
                    favorites.insert([connection.favorite(at: path)], before: before)
                } else if unsaved?.connection.id == connection.id {
                    unsaved?.favoritePaths.append(path)
                } else if unsaved == nil {
                    unsaved = ConnectionSheetRequest(connection: connection, pane: pane, purpose: .save, favoritePaths: [path])
                }
            } else if url.isFileURL {
                favorites.insert([url], before: before)
            }
        }
        if let unsaved { connectionSheet = unsaved }
    }

    func openFavorite(_ url: URL, in pane: PaneModel) {
        guard let id = SavedConnection.favoriteID(url) else {
            pane.navigate(to: url)
            return
        }
        guard let connection = connections.item(id) else {
            alert = L10n.text("The saved connection for this folder was removed.")
            return
        }
        let path = url.pathComponents.filter { $0 != "/" }
        openConnection(connection, in: pane, path: path)
    }

    func openConnection(_ connection: SavedConnection, in pane: PaneModel, path: [String]? = nil) {
        guard connectionSessions.opening == nil,
              !connectionSessions.isEjectingConnection(connection.id) else { return }
        let storedSecrets = connections.secrets(connection.id)
        let credentials = storedSecrets ?? ConnectionSecrets()
        let alreadyOpen = connectionSessions.active[connection.id].map {
            $0.usable && $0.connection.matchesEndpoint(connection)
        } == true
        let canConnectWithoutCredentials = connection.kind == .sftp && connection.sftpWithoutCredentials == true
        guard alreadyOpen || connection.kind.usesSystemMount || canConnectWithoutCredentials || credentials.isUsable(for: connection) else {
            connectionSheet = ConnectionSheetRequest(connection: connection, pane: pane, targetPath: path)
            return
        }
        Task {
            do {
                _ = try await activateConnection(connection, credentials: credentials, in: pane, path: path)
            } catch is CancellationError {
            } catch let verification as SSHHostVerification {
                if verification.changed { alert = verification.localizedDescription }
                else {
                    connectionSheet = ConnectionSheetRequest(connection: connection, pane: pane, targetPath: path,
                                                             verification: verification)
                }
            } catch let diagnostic as ConnectionDiagnostic {
                connectionSheet = ConnectionSheetRequest(connection: connection, pane: pane, targetPath: path,
                                                         diagnostic: diagnostic)
            } catch {
                if connection.kind.usesSystemMount || connectionSessions.active[connection.id]?.usable == true || error is ConnectionFolderError {
                    alert = error.localizedDescription
                } else {
                    connectionSheet = ConnectionSheetRequest(connection: connection, pane: pane, targetPath: path,
                                                             error: error.localizedDescription)
                }
            }
        }
    }

    func persistConnection(_ connection: SavedConnection, credentials: ConnectionSecrets, remember: Bool) throws {
        if remember && !connection.kind.usesSystemMount {
            try connections.remember(credentials, for: connection.id)
        } else {
            try connections.forgetSecrets(connection.id)
        }
        var profile = connection
        if connection.kind == .sftp, connection.keyFile != nil || !credentials.password.isEmpty
            || connections.item(connection.id).map({ !$0.matchesEndpoint(connection) }) == true {
            profile.sftpWithoutCredentials = nil
        }
        connections.save(profile)
    }

    func removeConnection(_ connection: SavedConnection) {
        do {
            try connections.remove(connection.id)
            for url in favorites.urls where SavedConnection.favoriteID(url) == connection.id { favorites.remove(url) }
        } catch { alert = error.localizedDescription }
    }

    func disconnectConnection(_ connection: SavedConnection) {
        guard let session = connectionSessions.active[connection.id] else { return }
        if let provider = session.provider {
            connectionSessions.active.removeValue(forKey: connection.id)
            _ = closeFileSystem(at: provider.root)
            let pending = RemoteFileCopies.shared.finish(at: provider.root)
            Task {
                await pending?.value
                await provider.disconnect()
            }
        } else {
            // Locations may still have the mount in its snapshot until macOS finishes ejecting.
            eject(session.root)
        }
    }

    func releaseRemoteConnections() {
        connectionSessions.generation = UUID()
        let sessions = connectionSessions.active.values
        for session in sessions where session.provider != nil { disconnectConnection(session.connection) }
    }

    @discardableResult
    func activateConnection(_ connection: SavedConnection, credentials: ConnectionSecrets,
                            in pane: PaneModel, path: [String]? = nil) async throws -> SavedConnection {
        guard connectionSessions.opening == nil else { throw ConnectionError(L10n.text("Another connection is in progress.")) }
        guard !connectionSessions.isEjectingConnection(connection.id) else {
            throw ConnectionError(L10n.text("This connection is disconnecting."))
        }
        guard let address = connection.url,
              (path ?? connection.startPath).allSatisfy(SavedConnection.validSegment) else {
            throw ConnectionError(L10n.text("Enter a valid server address and folder."))
        }
        let generation = pane.navigationGeneration
        let windowGeneration = connectionSessions.generation
        let directory = pane.fileDirectory
        connectionSessions.opening = connection.id
        defer { connectionSessions.opening = nil }

        var effective = connection
        let session: ConnectionSessions.Active
        var isNew = false
        if let existing = connectionSessions.active[connection.id],
           existing.usable, existing.connection.matchesEndpoint(connection) {
            session = existing
            effective.sftpWithoutCredentials = existing.connection.sftpWithoutCredentials
        } else if connection.kind.usesSystemMount {
            let mount = try await mount(address)
            let root = (try? mount.resourceValues(forKeys: [.volumeURLKey]).volume) ?? mount
            effective.address = ConnectionSessions.mountAddress(root, requested: address).absoluteString
            if effective.startPath.isEmpty {
                effective.startPath = FileReference.relativePath(of: mount, under: root) ?? []
            }
            session = .init(connection: effective, root: root, provider: nil, remountAddress: ConnectionSessions.remountAddress(root))
            isNew = true
        } else {
            let provider: any RemoteConnectionProvider
            if connection.kind == .sftp {
                provider = try await SFTPFileSystem.connect(connection, at: address, credentials: credentials,
                                                          trustedKey: connections.trustedKey(for: address))
                effective.sftpWithoutCredentials = credentials.password.isEmpty && connection.keyFile == nil ? true : nil
            } else {
                guard credentials.isUsable(for: connection) else {
                    throw ConnectionError(L10n.text("Enter the credentials for this connection."))
                }
                let s3 = try S3FileSystem(connection: connection, credentials: credentials, endpoint: address)
                do { try await s3.connect() }
                catch {
                    await s3.disconnect()
                    throw error
                }
                provider = s3
            }
            session = .init(connection: effective, root: provider.root, secrets: credentials, provider: provider)
            isNew = true
        }

        let target = session.resolve(path ?? effective.startPath)
        do {
            try Task.checkCancellation()
            if let provider = session.provider {
                do {
                    let item = try await provider.item(FileReference(target))
                    guard item.isDirectory else { throw ConnectionFolderError() }
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                    throw ConnectionFolderError()
                }
            } else {
                let exists = await Task.detached { (try? target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }.value
                guard exists else { throw ConnectionFolderError() }
            }
            try Task.checkCancellation()
            guard connectionSessions.generation == windowGeneration,
                  pane.navigationGeneration == generation, pane.fileDirectory == directory,
                  groups.contains(where: { $0.tabs.contains { $0 === pane } }) else { throw CancellationError() }
            if session.provider == nil, connectionSessions.isEjectingMount(at: session.root) {
                throw CancellationError()
            }
            if isNew, let provider = session.provider, !fileSystems.register(provider) {
                throw ConnectionError(L10n.text("Couldn’t open the remote file system."))
            }
        } catch {
            if isNew, let provider = session.provider { await provider.disconnect() }
            throw error
        }

        let replaced = connectionSessions.active.updateValue(session, forKey: effective.id)
        if isNew, let old = replaced?.provider {
            _ = closeFileSystem(at: old.root)
            let pending = RemoteFileCopies.shared.finish(at: old.root)
            Task {
                await pending?.value
                await old.disconnect()
            }
        }
        pane.navigate(to: target)
        return effective
    }

    private func mount(_ address: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            if !network.connect(.address(address), completion: { result in
                switch result {
                case .mounted(let url, _): continuation.resume(returning: url)
                case .failed(let diagnostic): continuation.resume(throwing: diagnostic)
                case .noMountPoint: continuation.resume(throwing: CancellationError())
                }
            }) {
                continuation.resume(throwing: ConnectionError(L10n.text("Another network connection is in progress.")))
            }
        }
    }
}

nonisolated private struct ConnectionFolderError: LocalizedError {
    var errorDescription: String? { L10n.text("The folder is unavailable on the server.") }
}
