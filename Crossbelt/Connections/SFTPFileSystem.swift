@preconcurrency import Citadel
import Crypto
import Darwin
import Foundation
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH

nonisolated struct SSHHostVerification: LocalizedError {
    let key: String
    let changed: Bool

    var fingerprint: String {
        guard let encoded = key.split(separator: " ").dropFirst().first,
              let data = Data(base64Encoded: String(encoded)) else { return key }
        let hash = Data(SHA256.hash(data: data)).base64EncodedString().replacingOccurrences(of: "=", with: "")
        return "SHA256:" + hash
    }

    var errorDescription: String? {
        changed ? L10n.text("The SSH host key has changed.") : L10n.text("Verify the SSH host key before connecting.")
    }
}

nonisolated final class SFTPFileSystem: RemoteFileEditor, @unchecked Sendable {
    private enum LoginMethod: String {
        case none = "no credentials"
        case password
        case key = "SSH key"
    }

    let root = URL(string: "crossbelt-sftp://\(UUID().uuidString.lowercased())/")!
    var searchFeatures: FileSearchFeatures { .listing }
    private let ssh: SSHClient
    private let sftp: SFTPClient
    private let base: String
    private let synchronizationAddress: String

    private init(ssh: SSHClient, sftp: SFTPClient, base: String, address: String) {
        self.ssh = ssh
        self.sftp = sftp
        self.base = base
        synchronizationAddress = address
    }

    @concurrent
    static func connect(_ connection: SavedConnection, at address: URL, credentials: ConnectionSecrets,
                        trustedKey: String?) async throws -> SFTPFileSystem {
        guard let host = address.host(percentEncoded: false), let user = address.user(percentEncoded: false) else {
            throw ConnectionError(L10n.text("Enter an SFTP server and username."))
        }
        let port = address.port ?? 22
        let loginMethod: LoginMethod = connection.keyFile != nil ? .key : (credentials.password.isEmpty ? .none : .password)
        ConnectionDiagnostic.event(.sftp, L10n.format("Connecting with %@", "\(loginMethod.rawValue)"), port: port)

        let authentication: @Sendable () -> SSHAuthenticationMethod
        if let keyFile = connection.keyFile {
            let passphrase = credentials.password.isEmpty ? nil : Data(credentials.password.utf8)
            let securityScoped = keyFile.startAccessingSecurityScopedResource()
            defer { if securityScoped { keyFile.stopAccessingSecurityScopedResource() } }
            let data: Data
            do { data = try Data(contentsOf: keyFile) }
            catch {
                throw ConnectionDiagnostic(kind: .sftp, stage: L10n.text("Read private key"), summary: L10n.text("Crossbelt couldn’t read the SSH private key."),
                                           reason: ConnectionDiagnostic.errorCode(error), port: port).recorded()
            }
            guard let key = try? Curve25519.Signing.PrivateKey(sshEd25519: data, decryptionKey: passphrase) else {
                throw privateKeyDecodingFailure(data, port: port).recorded()
            }
            authentication = { .ed25519(username: user, privateKey: key) }
        } else if loginMethod == .none {
            authentication = { .custom(CredentiallessLogin(username: user)) }
        } else {
            authentication = { .passwordBased(username: user, password: credentials.password) }
        }

        let validator = HostValidator(expected: trustedKey)
        var settings = SSHClientSettings(host: host, port: port,
                                         authenticationMethod: authentication, hostKeyValidator: .custom(validator))
        settings.algorithms = transportAlgorithms()
        let tcpTimeout = TimeAmount.seconds(15)
        settings.connectTimeout = tcpTimeout
        let ssh: SSHClient
        do {
            ssh = try await SSHClient.connect(to: settings)
        } catch {
            try Task.checkCancellation()
            if let rejected = validator.rejected() {
                ConnectionDiagnostic.event(.sftp, rejected.changed ? L10n.text("SSH host key changed") : L10n.text("SSH host key confirmation required"), port: port)
                throw rejected
            }
            throw sshFailure(error, port: port, tcpTimeout: tcpTimeout, loginMethod: loginMethod,
                             hostVerified: validator.hostVerified).recorded()
        }
        var stage = L10n.text("Start SFTP subsystem")
        do {
            try Task.checkCancellation()
            let sftp = try await ssh.openSFTP()
            stage = L10n.text("Open starting folder")
            let location = address.path
            let base = try await sftp.getRealPath(atPath: location.isEmpty ? "." : location)
            let attributes = try await sftp.getAttributes(at: base)
            if let mode = attributes.permissions, mode & 0o170000 != 0o040000 {
                throw ConnectionDiagnostic(kind: .sftp, stage: stage, summary: L10n.text("The SFTP starting path is not a directory."),
                                           reason: L10n.text("Expected a directory"), port: port)
            }
            ConnectionDiagnostic.event(.sftp, L10n.text("Connected"), port: port)
            return SFTPFileSystem(ssh: ssh, sftp: sftp, base: base, address: (connection.url ?? address).absoluteString)
        } catch {
            try? await ssh.close()
            try Task.checkCancellation()
            if let diagnostic = error as? ConnectionDiagnostic { throw diagnostic.recorded() }
            let summary = stage == L10n.text("Start SFTP subsystem")
                ? L10n.text("SSH login succeeded, but the server couldn’t start SFTP.")
                : L10n.text("Crossbelt couldn’t open the starting folder over SFTP.")
            let status = sftpStatus(error)
            throw ConnectionDiagnostic(kind: .sftp, stage: stage, summary: summary,
                                       reason: status.map { L10n.format("SFTP status %@", "\($0.errorCode.rawValue)") }
                                           ?? ConnectionDiagnostic.errorCode(error), port: port).recorded()
        }
    }

    private static func privateKeyDecodingFailure(_ data: Data, port: Int) -> ConnectionDiagnostic {
        func failure(_ summary: String, _ reason: String) -> ConnectionDiagnostic {
            ConnectionDiagnostic(kind: .sftp, stage: L10n.text("Read private key"), summary: summary, reason: reason, port: port)
        }

        let fallback = failure(L10n.text("Couldn’t open the SSH private key. Use an OpenSSH Ed25519 key and verify its passphrase."),
                               L10n.text("Private key decoding failed"))
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard lines.first == "-----BEGIN OPENSSH PRIVATE KEY-----",
              lines.last == "-----END OPENSSH PRIVATE KEY-----",
              let payload = Data(base64Encoded: lines.dropFirst().dropLast().joined()) else { return fallback }

        let magic = "openssh-key-v1\0"
        var buffer = ByteBuffer(bytes: payload)
        guard buffer.readString(length: magic.utf8.count) == magic,
              let cipher = buffer.readLengthPrefixedSlice(as: UInt32.self) else { return fallback }

        // Citadel 0.12.1 accepts unencrypted keys and AES-CTR keys with fewer than 32 bcrypt rounds.
        switch String(buffer: cipher) {
        case "none", "aes128-ctr", "aes256-ctr":
            break
        default:
            return failure(L10n.text("Crossbelt doesn’t support this private key’s encryption. Use an OpenSSH Ed25519 key encrypted with AES-CTR."),
                           L10n.text("Unsupported private key cipher"))
        }

        guard let kdf = buffer.readLengthPrefixedSlice(as: UInt32.self), String(buffer: kdf) == "bcrypt",
              var options = buffer.readLengthPrefixedSlice(as: UInt32.self),
              options.readLengthPrefixedSlice(as: UInt32.self) != nil,
              let rounds = options.readInteger(as: UInt32.self), rounds >= 32 else { return fallback }
        return failure(L10n.format("Crossbelt can open keys with up to 31 bcrypt rounds. This private key uses %@.", "\(rounds)"),
                       L10n.text("Unsupported bcrypt round count"))
    }

    private static func sshFailure(_ error: Error, port: Int, tcpTimeout: TimeAmount,
                                   loginMethod: LoginMethod, hostVerified: Bool) -> ConnectionDiagnostic {
        func failure(_ stage: String, _ summary: String, _ reason: String) -> ConnectionDiagnostic {
            ConnectionDiagnostic(kind: .sftp, stage: stage, summary: summary, reason: reason, port: port)
        }

        func closed(_ reason: String) -> ConnectionDiagnostic {
            if hostVerified {
                return failure(L10n.text("SSH authentication"), L10n.text("The SSH connection closed during login."), reason)
            }
            return failure(L10n.text("SSH connection"), L10n.text("The connection closed before Crossbelt could verify the server’s SSH key."), reason)
        }

        if let ssh = error as? NIOSSHError {
            let reason = String(describing: ssh.type)
            switch ssh.type {
            case .keyExchangeNegotiationFailure, .unknownPublicKey, .unknownSignature:
                return failure(L10n.text("SSH handshake"), L10n.text("Crossbelt and the server couldn’t agree on compatible SSH algorithms."), reason)
            case .unsupportedVersion:
                return failure(L10n.text("SSH handshake"), L10n.text("The server uses an SSH version that Crossbelt doesn’t support."), reason)
            case .tcpShutdown:
                return closed(L10n.text("TCP connection closed"))
            default:
                return failure(L10n.text("SSH handshake"), L10n.text("The SSH session closed before login completed."), reason)
            }
        }
        if let auth = error as? SSHClientError {
            let summary: String
            switch auth {
            case .unsupportedPasswordAuthentication: summary = L10n.text("The SSH server doesn’t allow password authentication.")
            case .unsupportedPrivateKeyAuthentication: summary = L10n.text("The SSH server doesn’t allow public-key authentication.")
            case .allAuthenticationOptionsFailed:
                summary = switch loginMethod {
                case .none: L10n.text("The SSH server requires a password or SSH key for this account.")
                case .password: L10n.text("The SSH server didn’t accept password login for this account.")
                case .key: L10n.text("The SSH server didn’t accept key login for this account.")
                }
            default: summary = L10n.text("The SSH server rejected the selected login method or credentials.")
            }
            return failure(L10n.text("SSH authentication"), summary, "\(auth) · \(loginMethod.rawValue)")
        }

        let connection = error as? NIOConnectionError
        let attempted = connection?.connectionErrors.first?.error ?? error
        if let io = attempted as? IOError {
            if io.errnoCode == ECONNRESET { return closed(L10n.format("Connection reset by peer (POSIX %@)", "\(io.errnoCode)")) }
            let summary: String
            switch io.errnoCode {
            case ECONNREFUSED: summary = L10n.text("The server refused the TCP connection. Check the SSH port and whether the service is running.")
            case ETIMEDOUT: summary = L10n.text("Connecting to the SSH port timed out.")
            case EHOSTUNREACH, ENETUNREACH: summary = L10n.text("The SSH server is unreachable from this network.")
            default: summary = L10n.text("Crossbelt couldn’t connect to the SSH port.")
            }
            return failure(L10n.text("TCP connection"), summary, "POSIX \(io.errnoCode)")
        }
        if let channel = attempted as? ChannelError {
            switch channel {
            case .connectTimeout(let duration) where duration == tcpTimeout:
                return failure(L10n.text("TCP connection"), L10n.text("Connecting to the SSH port timed out."), L10n.text("TCP connection timed out"))
            case .connectTimeout:
                return failure(L10n.text("SSH login"), L10n.text("The server did not finish the SSH handshake or login in time."), L10n.text("SSH login timed out"))
            case .eof, .inputClosed, .ioOnClosedChannel:
                return closed(L10n.text("Connection closed"))
            default:
                break
            }
        }
        if let connection, connection.connectionErrors.isEmpty,
           connection.dnsAError != nil || connection.dnsAAAAError != nil {
            return failure(L10n.text("DNS lookup"), L10n.text("Crossbelt couldn’t resolve the SSH server name."), L10n.text("Address lookup failed"))
        }
        let reason = ConnectionDiagnostic.errorCode(attempted)
        if reason.hasPrefix("Citadel.ClientHandshakeHandler."), reason.hasSuffix(".Disconnected") {
            return closed(L10n.text("Connection closed"))
        }
        return failure(L10n.text("SSH connection"), L10n.text("The SSH connection ended before login completed."), reason)
    }

    var isConnected: Bool { sftp.isActive }
    func disconnect() async { try? await ssh.close() }

    func synchronizationIdentity(at reference: FileReference) -> SyncFolderIdentity? {
        FileReference.relativePath(of: reference.url, under: root).map { SyncFolderIdentity(["sftp", synchronizationAddress] + $0) }
    }

    func confirmsPublishedVersion(_ written: FileMutationItem, of item: FileItem) async throws -> Bool {
        guard let confirmed = written.version, !confirmed.isEmpty else { return false }
        return try await replacementSnapshot(item.reference)?.version == confirmed
    }

    func capabilities(at reference: FileReference) -> Set<FileOperation> {
        if reference.sameLocation(as: root) { return [.list, .listTree, .read, .write, .createFile, .createDirectory, .copy] }
        if reference.url.hasDirectoryPath { return [.list, .listTree, .read, .write, .createFile, .createDirectory, .copy, .rename, .delete] }
        return [.read, .copy, .rename, .delete]
    }

    func list(_ directory: FileReference, hidden: Bool, unlessUnchanged: Int?) async throws -> FolderListing? {
        do {
            let location = try await checkedPath(directory)
            let response = try await sftp.listDirectory(atPath: location)
            let items = response.flatMap(\.components).compactMap { child -> FileItem? in
                let name = child.filename
                guard SavedConnection.validSegment(name), hidden || !name.hasPrefix(".") else { return nil }
                let folder = child.attributes.permissions.map { $0 & 0o170000 == 0o040000 } ?? child.longname.hasPrefix("d")
                let url = directory.url.appending(path: name, directoryHint: folder ? .isDirectory : .notDirectory)
                return Self.item(child.attributes, at: FileReference(url), directory: folder)
            }
            let signature = items.hashValue
            return signature == unlessUnchanged ? nil : FolderListing(items: items, signature: signature)
        } catch {
            throw Self.readable(error)
        }
    }

    func item(_ reference: FileReference) async throws -> FileItem {
        do {
            let location = try path(reference)
            let attributes = try await sftp.getAttributes(at: location)
            _ = try await checkedPath(reference)
            return Self.item(attributes, at: reference, directory: attributes.permissions.map {
                $0 & 0o170000 == 0o040000
            } ?? reference.url.hasDirectoryPath)
        } catch {
            throw Self.readable(error)
        }
    }

    func create(_ target: FileReference, directory: Bool, contentsOf staged: URL?, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        guard target.url != root else { throw CocoaError(.fileWriteFileExists) }
        let destination = try path(target)
        do {
            let parent = try await checkedPath(FileReference(target.parentDirectory))
            var version = ""
            if directory {
                try await sftp.createDirectory(atPath: destination)
            } else if let staged {
                let temporary = (parent as NSString).appendingPathComponent(".crossbelt-\(UUID().uuidString).part")
                do {
                    try await upload(staged, to: temporary, reportBytes: reportBytes)
                    version = (try? Self.version(of: await sftp.getAttributes(at: temporary))) ?? ""
                    try Task.checkCancellation()
                    // Standard SFTP rename rejects an existing destination.
                    try await sftp.rename(at: temporary, to: destination)
                } catch {
                    try? await sftp.remove(at: temporary)
                    throw error
                }
            } else {
                let handle = try await sftp.openFile(filePath: destination, flags: [.write, .create, .forceCreate])
                try await handle.close()
            }
            return FileMutationItem(url: target.url, version: version)
        } catch {
            if !(error is CancellationError), (try? await sftp.getAttributes(at: destination)) != nil {
                throw CocoaError(.fileWriteFileExists)
            }
            throw Self.readable(error)
        }
    }

    func rename(_ pairs: [(URL, String)]) async throws -> FileUndoWork? {
        guard let (url, name) = pairs.first else { return nil }
        guard pairs.count == 1 else { throw ConnectionError(L10n.text("Rename SFTP items one at a time.")) }
        let source = FileReference(url)
        guard !source.sameLocation(as: root), SavedConnection.validSegment(name) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        guard url.lastPathComponent != name else { return nil }
        let parent = FileReference(source.parentDirectory)
        let target = FileReference(parent.url.appending(path: name, directoryHint: url.hasDirectoryPath ? .isDirectory : .notDirectory))
        let destination = try path(target)
        do {
            _ = try await checkedPath(parent)
            try Task.checkCancellation()
            try await sftp.rename(at: path(source), to: destination)
        } catch {
            if !(error is CancellationError), (try? await sftp.getAttributes(at: destination)) != nil {
                throw CocoaError(.fileWriteFileExists)
            }
            throw Self.readable(error)
        }
        return nil
    }

    func snapshot(_ reference: FileReference) async throws -> FileMutationItem {
        guard !reference.sameLocation(as: root) else { throw CocoaError(.fileWriteNoPermission) }
        do {
            let location = try await checkedPath(reference)
            let attributes = try await sftp.getAttributes(at: location)
            return FileMutationItem(url: reference.url, version: try Self.version(of: attributes))
        } catch {
            throw Self.readable(error)
        }
    }

    func delete(_ item: FileMutationItem) async throws {
        let reference = FileReference(item.url)
        guard !reference.sameLocation(as: root), let version = item.version else { throw CocoaError(.fileWriteNoPermission) }
        do {
            let location = try await checkedPath(reference)
            let attributes = try await sftp.getAttributes(at: location)
            guard try Self.version(of: attributes) == version else {
                throw ConnectionError(L10n.text("The SFTP item changed before deletion."))
            }
            try Task.checkCancellation()
            if item.url.hasDirectoryPath {
                do { try await sftp.rmdir(at: location) }
                catch {
                    if Self.sftpStatus(error)?.errorCode == .failure,
                       let entries = try? await sftp.listDirectory(atPath: location),
                       entries.contains(where: { $0.components.contains { $0.filename != "." && $0.filename != ".." } }) {
                        throw ConnectionError(L10n.text("The SFTP folder is not empty."))
                    }
                    throw error
                }
            } else {
                try await sftp.remove(at: location)
            }
        } catch {
            throw Self.readable(error)
        }
    }

    private static func version(of attributes: SFTPFileAttributes) throws -> String {
        guard let modified = attributes.accessModificationTime?.modificationTime else {
            throw ConnectionError(L10n.text("The SFTP server did not report the item's modification time."))
        }
        return "\(attributes.permissions ?? 0):\(attributes.uidgid?.userId ?? 0):\(attributes.uidgid?.groupId ?? 0):\(attributes.size ?? 0):\(modified.timeIntervalSince1970)"
    }

    func export(_ reference: FileReference, to staged: URL, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        do {
            let remotePath = try await checkedPath(reference)
            return try await sftp.withFile(filePath: remotePath, flags: .read) { remote in
                let attributes = try await remote.readAttributes()
                try Data().write(to: staged, options: .withoutOverwriting)
                let file = try FileHandle(forWritingTo: staged)
                defer { try? file.close() }
                let digest = try await Self.digest(remote, writingTo: file, reportBytes: reportBytes)
                let after = try await remote.readAttributes()
                guard attributes.size == after.size,
                      attributes.accessModificationTime?.modificationTime == after.accessModificationTime?.modificationTime else {
                    throw ConnectionError(L10n.text("The SFTP file changed during the download."))
                }
                let version = (try? Self.version(of: after)).map { $0 + "|" + digest } ?? ""
                return FileMutationItem(url: reference.url, version: version)
            }
        } catch {
            throw Self.readable(error)
        }
    }

    @concurrent
    func replaceFile(_ snapshot: FileMutationItem, with local: URL, version localVersion: CopiedFileVersion) async throws -> FileMutationItem {
        guard snapshot.version?.contains("|") == true else { throw ConnectionError(L10n.text("The original SFTP file could not be verified.")) }
        return try await replaceStagedFile(snapshot, with: local, localVersion: localVersion, reportBytes: nil)
    }

    func replacementSnapshot(_ target: FileReference) async throws -> FileMutationItem? {
        let location = try await checkedPath(target)
        let attributes = try await sftp.getAttributes(at: location)
        guard attributes.permissions.map({ $0 & 0o170000 == 0o100000 }) == true,
              let version = try? Self.version(of: attributes) else { return nil }
        return FileMutationItem(url: target.url, version: version)
    }

    func replace(_ target: FileMutationItem, contentsOf staged: URL, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        try await replaceStagedFile(target, with: staged, localVersion: nil, reportBytes: reportBytes)
    }

    private func replaceStagedFile(_ snapshot: FileMutationItem, with local: URL, localVersion: CopiedFileVersion?,
                                   reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        let reference = FileReference(snapshot.url)
        guard !reference.url.hasDirectoryPath, !reference.sameLocation(as: root),
              let version = snapshot.version else {
            throw ConnectionError(L10n.text("The original SFTP file could not be verified."))
        }
        let location = try await checkedPath(reference)
        let parent = try await checkedPath(FileReference(reference.parentDirectory))
        let original = try await sftp.getAttributes(at: location)
        let metadata = try Self.version(of: original)
        let changed = ConnectionError(L10n.text("The destination file changed before it could be replaced."))
        guard version == metadata || version.hasPrefix(metadata + "|") else { throw changed }

        let folder = (parent as NSString).appendingPathComponent(".crossbelt-edit-\(UUID().uuidString)")
        let updated = folder + "/updated"
        let backup = folder + "/original"
        var privateDirectory = SFTPFileAttributes()
        privateDirectory.permissions = 0o700
        try await sftp.createDirectory(atPath: folder, attributes: privateDirectory)
        let uploadedVersion: String
        do {
            if let localVersion, try CopiedFileVersion.metadata(at: local) != localVersion.metadata {
                throw ConnectionError(L10n.text("The local copy changed before upload."))
            }
            try await upload(local, to: updated, reportBytes: reportBytes)
            var attributes = SFTPFileAttributes()
            attributes.permissions = original.permissions.map { $0 & 0o777 }
            if try await sftp.getAttributes(at: updated).uidgid != original.uidgid { attributes.uidgid = original.uidgid }
            try await sftp.setAttributes(at: updated, to: attributes)
            if let localVersion {
                guard try CopiedFileVersion(at: local) == localVersion else {
                    throw ConnectionError(L10n.text("The local copy changed during upload. Save it in the editor and try again."))
                }
                let current = try await sftp.withFile(filePath: location, flags: .read) { file in
                    let before = try await file.readAttributes()
                    let digest = try await Self.digest(file)
                    let after = try await file.readAttributes()
                    guard try Self.version(of: before) == Self.version(of: after) else { throw changed }
                    return try Self.version(of: after) + "|" + digest
                }
                guard current == version else { throw changed }
                let published = try Self.version(of: try await sftp.getAttributes(at: updated))
                uploadedVersion = published + "|" + localVersion.checksum.base64EncodedString()
            } else {
                let current = try await sftp.getAttributes(at: location)
                guard try Self.version(of: current) == metadata else { throw changed }
                uploadedVersion = (try? Self.version(of: await sftp.getAttributes(at: updated))) ?? ""
            }
            _ = try await checkedPath(reference)
            try Task.checkCancellation()
            // SFTP v3 cannot overwrite an existing destination with standard rename.
            do {
                try await sftp.rename(at: location, to: backup)
            } catch {
                throw ConnectionError(L10n.format("Couldn’t stage the original SFTP file for replacement. If it moved, it is at %@.", "\(backup)"))
            }
            do {
                let stagedOriginal = try await sftp.getAttributes(at: backup)
                guard try Self.version(of: stagedOriginal) == metadata else {
                    throw changed
                }
                try Task.checkCancellation()
                try await sftp.rename(at: updated, to: location)
            } catch {
                do { try await sftp.rename(at: backup, to: location) }
                catch { throw ConnectionError(L10n.format("Couldn’t restore the original SFTP file. Its backup is at %@.", "\(backup)")) }
                throw error
            }
        } catch {
            try? await sftp.remove(at: updated)
            try? await sftp.rmdir(at: folder)
            throw Self.readable(error)
        }
        try? await sftp.remove(at: backup)
        try? await sftp.rmdir(at: folder)
        return FileMutationItem(url: snapshot.url, version: uploadedVersion)
    }

    private func upload(_ staged: URL, to destination: String, reportBytes: TransferByteReport? = nil) async throws {
        let source = try FileHandle(forReadingFrom: staged)
        defer { try? source.close() }
        try await sftp.withFile(filePath: destination, flags: [.write, .create, .forceCreate]) { remote in
            var offset: UInt64 = 0
            while let bytes = try source.read(upToCount: 128 * 1024), !bytes.isEmpty {
                try Task.checkCancellation()
                try await remote.write(ByteBuffer(bytes: bytes), at: offset)
                offset += UInt64(bytes.count)
                reportBytes?(Int64(clamping: offset))
            }
        }
    }

    private static func digest(_ remote: SFTPFile, writingTo file: FileHandle? = nil, reportBytes: TransferByteReport? = nil) async throws -> String {
        var digest = SHA256()
        var offset: UInt64 = 0
        while true {
            try Task.checkCancellation()
            let bytes = try await remote.read(from: offset, length: 32_000)
            if bytes.readableBytes == 0 { break }
            let data = Data(bytes.readableBytesView)
            digest.update(data: data)
            try file?.write(contentsOf: data)
            offset += UInt64(bytes.readableBytes)
            reportBytes?(Int64(clamping: offset))
        }
        return Data(digest.finalize()).base64EncodedString()
    }

    private func checkedPath(_ reference: FileReference) async throws -> String {
        let path = try path(reference)
        guard try await sftp.getRealPath(atPath: path) == path else {
            throw ConnectionError(L10n.text("This SFTP path resolves through a symbolic link."))
        }
        return path
    }

    private func path(_ reference: FileReference) throws -> String {
        guard let relative = FileReference.relativePath(of: reference.url, under: root) else {
            throw ConnectionError(L10n.text("Invalid SFTP path."))
        }
        if relative.isEmpty { return base }
        return (base.hasSuffix("/") ? base : base + "/") + relative.joined(separator: "/")
    }

    private static func item(_ attributes: SFTPFileAttributes, at reference: FileReference, directory: Bool) -> FileItem {
        let type = attributes.permissions.map { $0 & 0o170000 }
        let link = type.map { $0 != 0 && $0 != 0o040000 && $0 != 0o100000 } ?? false
        let access = FileAccessMetadata(mode: attributes.permissions.map(Int.init),
                                        owner: attributes.uidgid.map { String($0.userId) },
                                        group: attributes.uidgid.map { String($0.groupId) })
        return FileItem(reference: reference, isDirectory: directory, isLink: link, size: Int64(clamping: attributes.size ?? 0),
                        modified: attributes.accessModificationTime?.modificationTime ?? .distantPast, access: access,
                        hasKnownSize: attributes.size != nil)
    }

    private static func sftpStatus(_ error: Error) -> SFTPMessage.Status? {
        if let failure = error as? SFTPError, case .errorStatus(let response) = failure { return response }
        return error as? SFTPMessage.Status
    }

    private static func readable(_ error: Error) -> Error {
        let status = sftpStatus(error)
        switch status?.errorCode {
        case .some(.noSuchFile): return CocoaError(.fileReadNoSuchFile)
        case .some(.permissionDenied): return ConnectionError(L10n.text("The SFTP server denied access."))
        case .some: return ConnectionError(L10n.text("The SFTP server rejected the operation."))
        case nil: return error
        }
    }

    private struct CredentiallessLogin: NIOSSHClientUserAuthenticationDelegate {
        let username: String

        func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                    nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
            nextChallengePromise.succeed(NIOSSHUserAuthenticationOffer(username: username, serviceName: "", offer: .none))
        }
    }

    private static func transportAlgorithms() -> SSHAlgorithms {
        var algorithms = SSHAlgorithms()
        algorithms.transportProtectionSchemes = .add([AES128CTRWithSHA256.self])
        return algorithms
    }

    /// Limit Citadel's AES-CTR implementation to HMAC-SHA-256.
    nonisolated private final class AES128CTRWithSHA256: NIOSSHTransportProtection {
        private static let macName = "hmac-sha2-256"
        static let cipherName = AES128CTR.cipherName
        static let cipherBlockSize = AES128CTR.cipherBlockSize
        static let macNames = [macName]

        private let transport: AES128CTR
        var macBytes: Int { transport.macBytes }

        static func keySizes(forMac mac: String?) throws -> ExpectedKeySizes {
            guard mac == macName else { throw CitadelError.invalidMac }
            return try AES128CTR.keySizes(forMac: mac)
        }

        init(initialKeys: NIOSSHSessionKeys, mac: String?) throws {
            guard mac == Self.macName else { throw CitadelError.invalidMac }
            transport = try AES128CTR(initialKeys: initialKeys, mac: mac)
        }

        func updateKeys(_ newKeys: NIOSSHSessionKeys) throws {
            try transport.updateKeys(newKeys)
        }

        func decryptFirstBlock(_ source: inout ByteBuffer) throws {
            try transport.decryptFirstBlock(&source)
        }

        func decryptAndVerifyRemainingPacket(_ source: inout ByteBuffer, sequenceNumber: UInt32) throws -> ByteBuffer {
            try transport.decryptAndVerifyRemainingPacket(&source, sequenceNumber: sequenceNumber)
        }

        func encryptPacket(_ packet: NIOSSHEncryptablePayload, to outboundBuffer: inout ByteBuffer, sequenceNumber: UInt32) throws {
            try transport.encryptPacket(packet, to: &outboundBuffer, sequenceNumber: sequenceNumber)
        }
    }

    private final class HostValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
        private let expected: String?
        private let lock = NSLock()
        private var rejection: SSHHostVerification?
        private var verified = false

        init(expected: String?) { self.expected = expected }

        func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
            let key = String(openSSHPublicKey: hostKey)
            guard key == expected else {
                let failure = SSHHostVerification(key: key, changed: expected != nil)
                lock.withLock { rejection = failure }
                validationCompletePromise.fail(failure)
                return
            }
            lock.withLock { verified = true }
            validationCompletePromise.succeed(())
        }

        var hostVerified: Bool { lock.withLock { verified } }
        func rejected() -> SSHHostVerification? { lock.withLock { rejection } }
    }
}
