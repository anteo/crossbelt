import CryptoKit
import Foundation

nonisolated final class S3FileSystem: RemoteFileEditor, Sendable {
    let root = URL(string: "crossbelt-s3://\(UUID().uuidString.lowercased())/")!
    var searchFeatures: FileSearchFeatures { .listing }
    private let endpoint: URL
    private let bucket: String
    private let region: String
    private let basePrefix: String
    private let pathStyle: Bool
    private let synchronizationNamespace: [String]
    private let credentials: ConnectionSecrets
    private let session: URLSession

    init(connection: SavedConnection, credentials: ConnectionSecrets, endpoint: URL,
         configuration: URLSessionConfiguration = .ephemeral) throws {
        guard endpoint.scheme == "https" || credentials.sessionToken.isEmpty else {
            throw ConnectionError(L10n.text("S3 session tokens require an HTTPS endpoint."))
        }
        if endpoint.host == "s3.amazonaws.com", connection.region != "us-east-1",
           var regional = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) {
            regional.host = "s3." + connection.region + ".amazonaws.com"
            guard let url = regional.url else { throw ConnectionError(L10n.text("Invalid S3 region.")) }
            self.endpoint = url
        } else {
            self.endpoint = endpoint
        }
        bucket = connection.bucket
        region = connection.region
        let prefix = connection.prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        basePrefix = prefix.isEmpty ? "" : prefix + "/"
        pathStyle = connection.pathStyle
        synchronizationNamespace = ["s3", (connection.url ?? endpoint).absoluteString, connection.bucket, connection.region,
                                    connection.prefix, connection.pathStyle ? "path" : "virtual"]
        self.credentials = credentials
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 30
        session = URLSession(configuration: configuration, delegate: TransferDelegate(), delegateQueue: nil)
    }

    var isConnected: Bool { true }
    func disconnect() async { session.invalidateAndCancel() }

    func synchronizationIdentity(at reference: FileReference) -> SyncFolderIdentity? {
        FileReference.relativePath(of: reference.url, under: root).map { SyncFolderIdentity(synchronizationNamespace + $0) }
    }

    func capabilities(at reference: FileReference) -> Set<FileOperation> {
        if reference.sameLocation(as: root) { return [.list, .listTree, .read, .write, .createFile, .createDirectory, .copy] }
        if reference.url.hasDirectoryPath { return [.list, .listTree, .read, .write, .createFile, .createDirectory, .copy, .delete] }
        return [.read, .copy, .rename, .delete]
    }

    func connect() async throws {
        let port = endpoint.port ?? (endpoint.scheme == "https" ? 443 : 80)
        ConnectionDiagnostic.event(.s3, L10n.text("Connecting"), port: port)
        do {
            _ = try await page(prefix: basePrefix, limit: 1)
            ConnectionDiagnostic.event(.s3, L10n.text("Connected"), port: port)
        } catch {
            try Task.checkCancellation()
            let diagnostic: ConnectionDiagnostic
            if let http = error as? HTTPFailure {
                diagnostic = ConnectionDiagnostic(kind: .s3, stage: L10n.text("List bucket"), summary: http.summary,
                                                  reason: "HTTP \(http.status)", port: port)
            } else if let cocoa = error as? CocoaError, cocoa.code == .fileReadNoSuchFile {
                diagnostic = ConnectionDiagnostic(kind: .s3, stage: L10n.text("List bucket"), summary: L10n.text("The S3 endpoint couldn’t find the bucket."),
                                                  reason: "HTTP 404", port: port)
            } else if let urlError = error as? URLError {
                let summary: String
                switch urlError.code {
                case .cannotFindHost, .dnsLookupFailed: summary = L10n.text("Crossbelt couldn’t resolve the S3 endpoint.")
                case .timedOut: summary = L10n.text("The S3 endpoint took too long to respond.")
                case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
                     .serverCertificateHasBadDate, .serverCertificateNotYetValid:
                    summary = L10n.text("The TLS connection to the S3 endpoint failed.")
                default: summary = L10n.text("Crossbelt couldn’t reach the S3 endpoint.")
                }
                diagnostic = ConnectionDiagnostic(kind: .s3, stage: L10n.text("HTTP connection"), summary: summary,
                                                  reason: ConnectionDiagnostic.errorCode(urlError), port: port)
            } else {
                diagnostic = ConnectionDiagnostic(kind: .s3, stage: L10n.text("List bucket"), summary: L10n.text("Crossbelt couldn’t read the S3 bucket listing."),
                                                  reason: ConnectionDiagnostic.errorCode(error), port: port)
            }
            throw diagnostic.recorded()
        }
    }

    func list(_ directory: FileReference, hidden: Bool, unlessUnchanged: Int?) async throws -> FolderListing? {
        let prefix = try key(directory)
        var items: [FileItem] = []
        try await forEachPage(prefix: prefix, delimiter: "/") { listing in
            for value in listing.prefixes where value.hasPrefix(prefix) {
                let name = String(value.dropFirst(prefix.count).dropLast())
                guard SavedConnection.validSegment(name), hidden || !name.hasPrefix(".") else { continue }
                let child = directory.url.appending(path: name, directoryHint: .isDirectory)
                items.append(FileItem(reference: FileReference(child), isDirectory: true))
            }
            for value in listing.objects where value.key.hasPrefix(prefix) {
                let name = String(value.key.dropFirst(prefix.count))
                guard SavedConnection.validSegment(name), hidden || !name.hasPrefix(".") else { continue }
                let child = directory.url.appending(path: name, directoryHint: .notDirectory)
                items.append(FileItem(reference: FileReference(child), isDirectory: false,
                                      size: value.size ?? 0, modified: Self.date(value.modified), providerVersion: value.etag,
                                      hasKnownSize: value.size != nil))
            }
        }
        let signature = items.hashValue
        return signature == unlessUnchanged ? nil : FolderListing(items: items, signature: signature)
    }

    func item(_ reference: FileReference) async throws -> FileItem {
        let object = try key(reference)
        if reference.url.hasDirectoryPath {
            if reference.url != root {
                let listing = try await page(prefix: object, limit: 1)
                guard !listing.objects.isEmpty || !listing.prefixes.isEmpty else { throw CocoaError(.fileReadNoSuchFile) }
            }
            return FileItem(reference: reference, isDirectory: true)
        }
        let (_, response) = try await session.data(for: signed("HEAD", key: object))
        let headers = try Self.checked(response)
        let size = headers.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init) ?? 0
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let modified = headers.value(forHTTPHeaderField: "Last-Modified").flatMap(formatter.date(from:)) ?? .distantPast
        return FileItem(reference: reference, isDirectory: false, size: size, modified: modified,
                        providerVersion: headers.value(forHTTPHeaderField: "ETag"))
    }

    func create(_ target: FileReference, directory: Bool, contentsOf staged: URL?, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        let object = try key(target)
        guard target.url != root else { throw CocoaError(.fileWriteFileExists) }
        if directory {
            let listing = try await page(prefix: object, limit: 1)
            guard listing.objects.isEmpty, listing.prefixes.isEmpty else { throw CocoaError(.fileWriteFileExists) }
        }
        return try await put(target, key: object, contentsOf: staged, headers: ["if-none-match": "*"], reportBytes: reportBytes)
    }

    func replacementSnapshot(_ target: FileReference) async throws -> FileMutationItem? {
        let (_, response) = try await session.data(for: signed("HEAD", key: key(target)))
        let headers = try Self.checked(response)
        guard let etag = headers.value(forHTTPHeaderField: "ETag"), !etag.isEmpty else { return nil }
        return FileMutationItem(url: target.url, version: etag)
    }

    func replace(_ target: FileMutationItem, contentsOf staged: URL, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        try await replaceObject(target, contentsOf: staged, reportBytes: reportBytes)
    }

    func replaceFile(_ snapshot: FileMutationItem, with local: URL, version: CopiedFileVersion) async throws -> FileMutationItem {
        guard try CopiedFileVersion.metadata(at: local) == version.metadata else {
            throw ConnectionError(L10n.text("The local copy changed before upload."))
        }
        return try await replaceObject(snapshot, contentsOf: local, payloadHash: Self.hex(version.checksum), reportBytes: nil)
    }

    private func replaceObject(_ target: FileMutationItem, contentsOf staged: URL, payloadHash: String? = nil,
                               reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        let etag = try Self.requireETag(target.version)
        let reference = FileReference(target.url)
        return try await put(reference, key: key(reference), contentsOf: staged, payloadHash: payloadHash,
                             headers: ["if-match": etag], reportBytes: reportBytes)
    }

    func rename(_ pairs: [(URL, String)]) async throws -> FileUndoWork? {
        guard let (url, name) = pairs.first else { return nil }
        guard pairs.count == 1, !url.hasDirectoryPath, !FileReference(url).sameLocation(as: root) else {
            throw CocoaError(.featureUnsupported)
        }
        guard SavedConnection.validSegment(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        let source = FileReference(url)
        let sourceKey = try key(source)
        let target = FileReference(source.parentDirectory.appending(path: name, directoryHint: .notDirectory))
        let targetKey = try key(target)
        guard !targetKey.utf8.elementsEqual(sourceKey.utf8) else { return nil }

        let snapshot = try await snapshot(source)
        let etag = try Self.requireETag(snapshot.version)
        let (_, targetResponse) = try await session.data(for: signed("HEAD", key: targetKey))
        if (targetResponse as? HTTPURLResponse)?.statusCode != 404 {
            _ = try Self.checked(targetResponse)
            throw CocoaError(.fileWriteFileExists)
        }
        let headers = ["x-amz-copy-source": Self.encode("/\(bucket)/\(sourceKey)", keepingSlash: true),
                       "x-amz-copy-source-if-match": etag, "if-none-match": "*"]
        let (data, response) = try await session.data(for: signed("PUT", key: targetKey, extraHeaders: headers))
        if let status = (response as? HTTPURLResponse)?.statusCode, [409, 412].contains(status) {
            throw ConnectionError(L10n.text("The S3 object changed or the new name is already in use."))
        }
        _ = try Self.checked(response)
        // CopyObject can return an error in the body of an HTTP 200 response.
        let document = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        guard let result = document.rootElement(), (result.localName ?? result.name) == "CopyObjectResult",
              Self.element("ETag", in: result)?.stringValue?.isEmpty == false else {
            let detail = document.rootElement().flatMap { Self.element("Message", in: $0)?.stringValue }
            throw ConnectionError(detail ?? L10n.text("The S3 endpoint did not confirm the copy."))
        }
        do {
            try Task.checkCancellation()
            try await delete(snapshot)
        } catch {
            throw PartialTransferError(message: L10n.format("Copied to \"%@\". Deletion of the original could not be confirmed. %@", "\(name)", "\(error.localizedDescription)"))
        }
        return nil
    }

    func snapshot(_ reference: FileReference) async throws -> FileMutationItem {
        guard !reference.sameLocation(as: root) else { throw CocoaError(.fileWriteNoPermission) }
        if reference.url.hasDirectoryPath {
            let prefix = try key(reference)
            var entries: [DeletionEntry] = []
            try await forEachPage(prefix: prefix, delimiter: nil) { listing in
                for object in listing.objects {
                    guard Self.belongsToDeletionPrefix(object.key, prefix: prefix) else {
                        throw ConnectionError(L10n.text("The S3 endpoint returned a key that could not be safely deleted in this folder."))
                    }
                    entries.append(DeletionEntry(key: object.key, etag: try Self.requireETag(object.etag)))
                }
            }
            guard !entries.isEmpty else { throw CocoaError(.fileReadNoSuchFile) }
            let version = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
            return FileMutationItem(url: reference.url, version: version, contentsCount: entries.count)
        }
        let snapshot = try await replacementSnapshot(reference)
        let etag = try Self.requireETag(snapshot?.version)
        return FileMutationItem(url: reference.url, version: etag)
    }

    func delete(_ item: FileMutationItem) async throws {
        let reference = FileReference(item.url)
        guard !reference.sameLocation(as: root) else { throw CocoaError(.fileWriteNoPermission) }
        let key = try key(reference)
        if reference.url.hasDirectoryPath {
            try await deleteFolder(item, prefix: key)
        } else {
            try await deleteObject(key, etag: Self.requireETag(item.version))
        }
    }

    private struct DeletionEntry: Codable {
        let key: String
        let etag: String
    }

    private func deleteFolder(_ item: FileMutationItem, prefix: String) async throws {
        guard let version = item.version else { throw CocoaError(.fileReadCorruptFile) }
        let entries = try JSONDecoder().decode([DeletionEntry].self, from: Data(version.utf8))
        guard !entries.isEmpty, entries.allSatisfy({ Self.belongsToDeletionPrefix($0.key, prefix: prefix) }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var deleted = 0
        var firstFailure: String?
        for entry in entries {
            if Task.isCancelled { break }
            do {
                try await deleteObject(entry.key, etag: Self.requireETag(entry.etag))
                deleted += 1
            } catch {
                if Task.isCancelled { break }
                if firstFailure == nil { firstFailure = "\(entry.key): \(error.localizedDescription)" }
            }
        }
        if deleted != entries.count {
            if Task.isCancelled, deleted == 0, firstFailure == nil { throw CancellationError() }
            let detail = firstFailure ?? L10n.text("Deletion was cancelled.")
            throw PartialTransferError(message: L10n.format("Confirmed deletion of %@ of %@ S3 objects. %@", "\(deleted)", "\(entries.count)", "\(detail)"))
        }
    }

    private static func belongsToDeletionPrefix(_ key: String, prefix: String) -> Bool {
        // A server or proxy can normalize dot segments in an object request.
        key.utf8.starts(with: prefix.utf8) && !key.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }

    private func deleteObject(_ key: String, etag: String) async throws {
        try Task.checkCancellation()
        let (_, response) = try await session.data(for: signed("DELETE", key: key, extraHeaders: ["if-match": etag]))
        if let status = (response as? HTTPURLResponse)?.statusCode, [404, 409, 412].contains(status) {
            throw ConnectionError(L10n.text("The S3 object changed or disappeared before it could be deleted."))
        }
        _ = try Self.checked(response)
    }

    private static func requireETag(_ value: String?) throws -> String {
        guard let value, !value.isEmpty, value != "*" else {
            throw ConnectionError(L10n.text("The S3 endpoint did not return an ETag for this object."))
        }
        return value
    }

    private func put(_ target: FileReference, key: String, contentsOf staged: URL?, payloadHash: String? = nil, headers: [String: String],
                     reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        let digest: String
        if let payloadHash {
            digest = payloadHash
        } else if let staged {
            let file = try FileHandle(forReadingFrom: staged)
            defer { try? file.close() }
            var hash = SHA256()
            while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
                try Task.checkCancellation()
                hash.update(data: data)
            }
            digest = Self.hex(hash.finalize())
        } else {
            digest = Self.hash(Data())
        }
        var request = try signed("PUT", key: key, payloadHash: digest, extraHeaders: headers)
        let response: URLResponse
        if let staged {
            (_, response) = try await session.upload(for: request, fromFile: staged,
                                                      delegate: reportBytes.map { TransferDelegate(reportBytes: $0) })
        } else {
            request.httpBody = Data()
            (_, response) = try await session.data(for: request)
        }
        if headers["if-match"] != nil, let status = (response as? HTTPURLResponse)?.statusCode, [404, 409, 412].contains(status) {
            throw ConnectionError(L10n.text("The destination object changed before it could be replaced."))
        }
        let result = try Self.checked(response, writing: true)
        return FileMutationItem(url: target.url, version: result.value(forHTTPHeaderField: "ETag") ?? "")
    }

    func export(_ reference: FileReference, to staged: URL, reportBytes: TransferByteReport?) async throws -> FileMutationItem {
        let (file, response) = try await session.download(for: signed("GET", key: key(reference)),
                                                         delegate: reportBytes.map { TransferDelegate(reportBytes: $0) })
        defer { try? FileManager.default.removeItem(at: file) }
        let headers = try Self.checked(response)
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: file, to: staged)
        return FileMutationItem(url: reference.url, version: headers.value(forHTTPHeaderField: "ETag") ?? "")
    }

    private func key(_ reference: FileReference) throws -> String {
        guard let path = FileReference.relativePath(of: reference.url, under: root) else { throw ConnectionError(L10n.text("Invalid S3 object path.")) }
        return basePrefix + path.joined(separator: "/") + (reference.url.hasDirectoryPath && !path.isEmpty ? "/" : "")
    }

    private struct Listing {
        struct Object {
            let key: String
            let etag: String?
            let size: Int64?
            let modified: String
        }
        let prefixes: [String]
        let objects: [Object]
        let cursor: String?
    }

    private func forEachPage(prefix: String, delimiter: String?, _ receive: (Listing) throws -> Void) async throws {
        var cursor: String?
        var visited = Set<String>()
        repeat {
            try Task.checkCancellation()
            let listing = try await page(prefix: prefix, delimiter: delimiter, cursor: cursor)
            try receive(listing)
            cursor = listing.cursor
            if let cursor, !visited.insert(cursor).inserted { throw ConnectionError(L10n.text("The S3 server repeated a listing page.")) }
        } while cursor != nil
    }

    private static func element(_ name: String, in element: XMLElement) -> XMLElement? {
        element.elements(forName: name).first ?? element.elements(forLocalName: name, uri: element.uri).first
    }

    private func page(prefix: String, delimiter: String? = "/", cursor: String? = nil, limit: Int? = nil) async throws -> Listing {
        var query = ["list-type": "2", "prefix": prefix, "encoding-type": "url"]
        if let delimiter { query["delimiter"] = delimiter }
        if let cursor { query["continuation-token"] = cursor }
        if let limit { query["max-keys"] = String(limit) }
        let (data, response) = try await session.data(for: signed("GET", query: query))
        _ = try Self.checked(response)
        let document = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        guard let result = document.rootElement(), (result.localName ?? result.name) == "ListBucketResult" else {
            throw ConnectionError(L10n.text("The endpoint did not return an S3 bucket listing."))
        }
        func children(_ element: XMLElement, _ name: String) -> [XMLElement] {
            let unprefixed = element.elements(forName: name)
            return unprefixed.isEmpty ? element.elements(forLocalName: name, uri: result.uri) : unprefixed
        }
        func field(_ element: XMLElement, _ name: String) -> String? {
            children(element, name).first?.stringValue
        }
        let encoded = field(result, "EncodingType") == "url"
        func decode(_ value: String?) -> String? {
            guard let value else { return nil }
            return encoded ? value.replacingOccurrences(of: "+", with: " ").removingPercentEncoding : value
        }
        let prefixes = children(result, "CommonPrefixes").compactMap { decode(field($0, "Prefix")) }
        let objects = try children(result, "Contents").compactMap { element -> Listing.Object? in
            guard let value = decode(field(element, "Key")) else {
                if delimiter == nil { throw ConnectionError(L10n.text("The S3 endpoint returned an invalid object key.")) }
                return nil
            }
            return Listing.Object(key: value, etag: field(element, "ETag"), size: field(element, "Size").flatMap(Int64.init),
                                  modified: field(element, "LastModified") ?? "")
        }
        let next = field(result, "NextContinuationToken")
        if field(result, "IsTruncated") == "true", next?.isEmpty != false {
            throw ConnectionError(L10n.text("The S3 listing did not include a continuation token."))
        }
        return Listing(prefixes: prefixes, objects: objects, cursor: next)
    }

    private func signed(_ method: String, key: String = "", query: [String: String] = [:],
                        payloadHash: String = S3FileSystem.hash(Data()), extraHeaders: [String: String] = [:]) throws -> URLRequest {
        guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false), let host = parts.host else {
            throw ConnectionError(L10n.text("Invalid S3 endpoint."))
        }
        if !pathStyle {
            guard !host.contains(":") else { throw ConnectionError(L10n.text("Use path-style addressing for an IP endpoint.")) }
            parts.host = bucket + "." + host
        }
        let base = parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let path = "/" + [base, pathStyle ? bucket : "", key].filter { !$0.isEmpty }.joined(separator: "/")
        let canonicalPath = Self.encode(path, keepingSlash: true)
        parts.percentEncodedPath = canonicalPath
        let canonicalQuery = query.map { (Self.encode($0.key), Self.encode($0.value)) }
            .sorted { $0.0 < $1.0 }.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
        parts.percentEncodedQuery = canonicalQuery.isEmpty ? nil : canonicalQuery
        guard let url = parts.url, let signedHost = url.host else { throw ConnectionError(L10n.text("Invalid S3 request address.")) }

        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let timestamp = formatter.string(from: Date())
        let day = String(timestamp.prefix(8))

        var request = URLRequest(url: url)
        request.httpMethod = method
        var headers = extraHeaders
        let authority = signedHost.contains(":") && !signedHost.hasPrefix("[") ? "[\(signedHost)]" : signedHost
        headers["host"] = authority + (parts.port.map { ":\($0)" } ?? "")
        headers["x-amz-date"] = timestamp
        headers["x-amz-content-sha256"] = payloadHash
        if !credentials.sessionToken.isEmpty { headers["x-amz-security-token"] = credentials.sessionToken }
        let names = headers.keys.sorted()
        let canonicalHeaders = names.map { "\($0):\(headers[$0]!)\n" }.joined()
        let signedHeaders = names.joined(separator: ";")
        let canonicalRequest = [method, canonicalPath, canonicalQuery, canonicalHeaders, signedHeaders, payloadHash].joined(separator: "\n")
        let scope = "\(day)/\(region)/s3/aws4_request"
        let message = ["AWS4-HMAC-SHA256", timestamp, scope, Self.hash(Data(canonicalRequest.utf8))].joined(separator: "\n")
        var signingKey = Data(("AWS4" + credentials.password).utf8)
        for part in [day, region, "s3", "aws4_request"] { signingKey = Self.hmac(part, with: signingKey) }
        let signature = Self.hex(Self.hmac(message, with: signingKey))
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("AWS4-HMAC-SHA256 Credential=\(credentials.accessKey)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)",
                         forHTTPHeaderField: "Authorization")
        return request
    }

    private static func encode(_ value: String, keepingSlash: Bool = false) -> String {
        let unreserved = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~" + (keepingSlash ? "/" : "")
        return value.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: unreserved)) ?? ""
    }

    private static func hash(_ data: Data) -> String { hex(SHA256.hash(data: data)) }

    private static func hmac(_ message: String, with key: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: key)))
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func date(_ value: String) -> Date {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = format.date(from: value) { return date }
        format.formatOptions = [.withInternetDateTime]
        return format.date(from: value) ?? .distantPast
    }

    private static func checked(_ response: URLResponse, writing: Bool = false) throws -> HTTPURLResponse {
        guard let response = response as? HTTPURLResponse else { throw ConnectionError(L10n.text("Invalid response from the S3 server.")) }
        switch response.statusCode {
        case 200...299: return response
        case 412 where writing: throw CocoaError(.fileWriteFileExists)
        case 404: throw CocoaError(.fileReadNoSuchFile)
        default: throw HTTPFailure(status: response.statusCode)
        }
    }

    private struct HTTPFailure: LocalizedError {
        let status: Int

        var summary: String {
            switch status {
            case 401, 403: L10n.text("S3 denied access. Check the credentials and bucket permissions.")
            case 301, 307, 308: L10n.text("The S3 endpoint redirected the request. Check the endpoint and region.")
            default: L10n.format("The S3 server returned HTTP %@.", "\(status)")
            }
        }

        var errorDescription: String? { summary }
    }

    nonisolated private final class TransferDelegate: NSObject, URLSessionDownloadDelegate {
        private let reportBytes: TransferByteReport?

        init(reportBytes: TransferByteReport? = nil) {
            self.reportBytes = reportBytes
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                        totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            reportBytes?(totalBytesSent)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if let response = downloadTask.response as? HTTPURLResponse, (200..<300).contains(response.statusCode) {
                reportBytes?(totalBytesWritten)
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
