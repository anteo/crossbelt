import Foundation
import Observation
import Security

nonisolated enum ConnectionKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case smb, webdav, nfs, afp, sftp, s3

    var id: Self { self }

    var title: String {
        switch self {
        case .smb: "SMB"
        case .webdav: "WebDAV"
        case .nfs: "NFS"
        case .afp: "AFP"
        case .sftp: "SFTP"
        case .s3: "S3"
        }
    }

    var icon: String {
        switch self {
        case .sftp: "lock"
        case .s3: "externaldrive.connected.to.line.below"
        default: "server.rack"
        }
    }

    var usesSystemMount: Bool { self != .sftp && self != .s3 }

    init?(scheme: String?) {
        guard let scheme = scheme?.lowercased() else { return nil }
        if scheme == "http" || scheme == "https" { self = .webdav }
        else { self.init(rawValue: scheme) }
    }
}

nonisolated struct SavedConnection: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name = ""
    var kind: ConnectionKind = .smb
    var address = "smb://"
    var startPath: [String] = []
    var bucket = ""
    var region = "us-east-1"
    var prefix = ""
    var pathStyle = false
    var keyFile: URL?
    /// Set after the server accepts an SFTP login without a password or key.
    var sftpWithoutCredentials: Bool?

    var title: String {
        if !name.isEmpty { return name }
        if kind == .s3, !bucket.isEmpty { return bucket }
        return url?.host ?? kind.title
    }

    var url: URL? {
        guard let parts = URLComponents(string: address), let url = parts.url,
              let host = parts.host, !host.isEmpty, parts.password == nil, parts.query == nil,
              parts.fragment == nil, parts.port.map({ (1...65535).contains($0) }) != false else { return nil }
        if kind == .s3 {
            guard parts.scheme == "https" || parts.scheme == "http", parts.user == nil,
                  !host.contains("*"), Self.validSegment(bucket), !bucket.contains(where: \.isWhitespace),
                  !bucket.isEmpty, !region.isEmpty,
                  region.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) || (97...122).contains($0) }),
                  prefix.split(separator: "/", omittingEmptySubsequences: true)
                    .allSatisfy({ Self.validSegment(String($0)) }) else { return nil }
            return url
        }
        guard ConnectionKind(scheme: parts.scheme) == kind else { return nil }
        if kind == .sftp, parts.user?.isEmpty != false { return nil }
        return url
    }

    func matchesEndpoint(_ other: SavedConnection) -> Bool {
        kind == other.kind && address == other.address && bucket == other.bucket && region == other.region
            && prefix == other.prefix && pathStyle == other.pathStyle && keyFile == other.keyFile
    }

    static func from(_ url: URL) -> SavedConnection? {
        guard let kind = ConnectionKind(scheme: url.scheme), url.host?.isEmpty == false,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        if kind == .s3 {
            return SavedConnection(kind: .s3, address: "https://s3.amazonaws.com",
                                   bucket: url.host ?? "", prefix: url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        }
        return SavedConnection(kind: kind, address: url.absoluteString)
    }

    static func validSegment(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\0")
    }

    static func historyAddress(_ value: String) -> String? {
        guard var parts = URLComponents(string: value), ConnectionKind(scheme: parts.scheme) != nil,
              parts.host?.isEmpty == false else { return nil }
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        return parts.string
    }

    static let favoriteScheme = "crossbelt-connection"

    func favorite(at path: [String]) -> URL {
        let root = URL(string: "\(Self.favoriteScheme)://\(id.uuidString.lowercased())/")!
        return path.reduce(root) { $0.appending(path: $1, directoryHint: .isDirectory) }
    }

    static func favoriteID(_ url: URL) -> UUID? {
        guard url.scheme == favoriteScheme, let host = url.host else { return nil }
        return UUID(uuidString: host)
    }
}

nonisolated struct ConnectionSecrets: Codable, Equatable, Sendable {
    var accessKey = ""
    var password = ""
    var sessionToken = ""

    func isUsable(for connection: SavedConnection) -> Bool {
        switch connection.kind {
        case .sftp: connection.keyFile != nil || !password.isEmpty
        case .s3:
            !accessKey.isEmpty && accessKey.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            } && !password.isEmpty && !sessionToken.contains(where: \.isWhitespace)
        default: true
        }
    }
}

@Observable
final class ConnectionStore {
    static let shared = ConnectionStore()
    private static let key = "savedConnections"
    private static let hostKey = "trustedSSHHosts"
    private(set) var items: [SavedConnection]

    private init() {
        let defaults = UserDefaults.standard
        items = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([SavedConnection].self, from: $0) } ?? []
        if let old = defaults.string(forKey: "recentServers") {
            let clean = old.split(separator: "\n").compactMap { SavedConnection.historyAddress(String($0)) }
            defaults.set(clean.joined(separator: "\n"), forKey: "recentServers")
        }
    }

    func item(_ id: UUID) -> SavedConnection? { items.first { $0.id == id } }

    func save(_ item: SavedConnection) {
        if let index = items.firstIndex(where: { $0.id == item.id }) { items[index] = item }
        else { items.append(item) }
        persist()
    }

    func remove(_ id: UUID) throws {
        try forgetSecrets(id)
        items.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    private func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Crossbelt Connections",
         kSecAttrAccount as String: id.uuidString]
    }

    func secrets(_ id: UUID) -> ConnectionSecrets? {
        var request = query(id)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(ConnectionSecrets.self, from: data)
    }

    func remember(_ secrets: ConnectionSecrets, for id: UUID) throws {
        var request = query(id)
        let data = try JSONEncoder().encode(secrets)
        var status = SecItemUpdate(request as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            request[kSecValueData as String] = data
            status = SecItemAdd(request as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ConnectionError(L10n.format("Couldn’t save credentials in Keychain (%@).", "\(status)")) }
    }

    func forgetSecrets(_ id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecItemNotFound || status == errSecSuccess else {
            throw ConnectionError(L10n.format("Couldn’t remove credentials from Keychain (%@).", "\(status)"))
        }
    }

    func trustedKey(for url: URL) -> String? {
        (UserDefaults.standard.dictionary(forKey: Self.hostKey) as? [String: String])?[hostIdentity(url)]
    }

    func trust(_ key: String, for url: URL) throws {
        var keys = UserDefaults.standard.dictionary(forKey: Self.hostKey) as? [String: String] ?? [:]
        let identity = hostIdentity(url)
        guard keys[identity] == nil || keys[identity] == key else {
            throw ConnectionError(L10n.text("The SSH host key has changed."))
        }
        keys[identity] = key
        UserDefaults.standard.set(keys, forKey: Self.hostKey)
    }

    private func hostIdentity(_ url: URL) -> String { "[\(url.host?.lowercased() ?? "")]:\(url.port ?? 22)" }
}

nonisolated struct ConnectionError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

nonisolated protocol RemoteConnectionProvider: FileSystemProvider {
    var isConnected: Bool { get }
    func disconnect() async
}

nonisolated protocol RemoteFileEditor: RemoteConnectionProvider {
    func canEditStagedFile(at reference: FileReference) -> Bool
    func replaceFile(_ snapshot: FileMutationItem, with local: URL, version: CopiedFileVersion) async throws -> FileMutationItem
}

extension RemoteFileEditor {
    nonisolated func canEditStagedFile(at reference: FileReference) -> Bool { true }
}

extension FileReference {
    nonisolated static func relativePath(of url: URL, under root: URL) -> [String]? {
        if url.isFileURL != root.isFileURL { return nil }
        if !root.isFileURL && FileReference(url).root != FileReference(root).root { return nil }
        let base = root.pathComponents
        let child = url.pathComponents
        guard child.starts(with: base) else { return nil }
        let path = Array(child.dropFirst(base.count))
        return path.allSatisfy(SavedConnection.validSegment) ? path : nil
    }
}
