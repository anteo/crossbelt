import CryptoKit
import Foundation
import Testing
@testable import Filetor

struct S3FileSystemTests {
    @Test func listingDecodesSpacesWithoutLosingLiteralPlusSigns() async throws {
        let host = "names.s3.example.invalid"
        let provider = try makeS3Provider(host: host)
        let listing = try #require(try await provider.list(FileReference(provider.root), hidden: true, unlessUnchanged: nil))
        #expect(Set(listing.items.map(\.name)) == ["untitled file.txt", "a+b.txt", "escaped space.txt", "my folder", "raw"])
        for item in listing.items where !item.isDirectory {
            _ = try await provider.item(item.reference)
        }
        let raw = provider.root.appending(path: "raw", directoryHint: .isDirectory)
        let rawListing = try #require(try await provider.list(FileReference(raw), hidden: true, unlessUnchanged: nil))
        #expect(rawListing.items.map(\.name) == ["raw+plus.txt"])
        let paths = S3StubProtocol.log.requests(for: host).filter { $0.httpMethod == "HEAD" }
            .compactMap { $0.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedPath } }
        #expect(Set(paths) == ["/test-bucket/untitled%20file.txt", "/test-bucket/a%2Bb.txt", "/test-bucket/escaped%20space.txt"])
    }

    @Test func renameCopiesOnTheServerBeforeDeletingTheOriginal() async throws {
        let host = "rename.s3.example.invalid"
        let provider = try makeS3Provider(host: host)
        let systems = FileSystems(additional: [provider])
        let source = provider.root.appending(path: "old+ name.txt", directoryHint: .notDirectory)
        #expect(systems.allows(.rename, at: source))
        _ = try await systems.rename([(source, "new+ name.txt")])

        let requests = S3StubProtocol.log.requests(for: host)
        #expect(requests.compactMap(\.httpMethod) == ["HEAD", "HEAD", "PUT", "DELETE"])
        let copy = try #require(requests.first(where: { $0.httpMethod == "PUT" }))
        #expect(copy.url?.lastPathComponent == "new+ name.txt")
        #expect(copy.value(forHTTPHeaderField: "x-amz-copy-source") == "/test-bucket/old%2B%20name.txt")
        #expect(copy.value(forHTTPHeaderField: "x-amz-copy-source-if-match") == S3StubProtocol.originalETag)
        #expect(copy.value(forHTTPHeaderField: "If-None-Match") == "*")
        let delete = requests.last
        #expect(delete?.url?.lastPathComponent == "old+ name.txt")
        #expect(delete?.value(forHTTPHeaderField: "If-Match") == S3StubProtocol.originalETag)
    }

    @Test func renameLeavesTheOriginalWhenTheDestinationExistsOrTheCopyFails() async throws {
        let host = "rename-refused.s3.example.invalid"
        let provider = try makeS3Provider(host: host)
        let systems = FileSystems(additional: [provider])
        let source = provider.root.appending(path: "old+ name.txt", directoryHint: .notDirectory)
        let collision = await #expect(throws: CocoaError.self) {
            try await systems.rename([(source, "existing.txt")])
        }
        #expect(collision?.code == .fileWriteFileExists)
        #expect(S3StubProtocol.log.requests(for: host).compactMap(\.httpMethod) == ["HEAD", "HEAD"])

        let failedCopy = await #expect(throws: ConnectionError.self) {
            try await systems.rename([(source, "copy-error.txt")])
        }
        #expect(failedCopy?.message == "Copy failed on the server.")
        #expect(S3StubProtocol.log.requests(for: host).last?.httpMethod == "PUT")
    }

    @Test func renameReportsTheNewNameWhenDeletionOfTheOriginalFails() async throws {
        let provider = try makeS3Provider()
        let systems = FileSystems(additional: [provider])
        let source = provider.root.appending(path: "blocked-deletion.txt", directoryHint: .notDirectory)
        let error = await #expect(throws: PartialTransferError.self) {
            try await systems.rename([(source, "new+ name.txt")])
        }
        #expect(error?.message.contains("Copied to \"new+ name.txt\"") == true)
    }

    @Test func openStagesTheObjectAndSavesAgainstItsETag() async throws {
        let provider = try makeS3Provider()
        let systems = FileSystems(additional: [provider])
        let file = provider.root.appending(path: "note.txt", directoryHint: .notDirectory)
        let item = try await systems.item(at: file)
        #expect(systems.canOpen(item))

        let directory = try temporaryDirectory().resolvingSymlinksInPath()
        let workspace = LocalFileWorkspace(root: directory.appending(path: "Operations", directoryHint: .isDirectory)) { _ in true }
        defer {
            workspace.finishSession()
            try? FileManager.default.removeItem(at: directory)
        }
        let (copy, snapshot) = try await systems.stageRemoteFile(item, in: workspace)
        #expect(try Data(contentsOf: copy.url) == Data("original".utf8))
        #expect(snapshot.version == S3StubProtocol.originalETag)

        try Data("edited".utf8).write(to: copy.url, options: .atomic)
        let editor = try #require(systems.remoteEditor(for: item))
        let version = try CopiedFileVersion(at: copy.url)
        let saved = try await editor.replaceFile(snapshot, with: copy.url, version: version)
        #expect(saved.url == file)
        #expect(saved.version == S3StubProtocol.editedETag)

        let changed = provider.root.appending(path: "changed.txt", directoryHint: .notDirectory)
        let staleSnapshot = try await systems.snapshot(changed, for: .delete)
        let error = await #expect(throws: ConnectionError.self) {
            try await editor.replaceFile(staleSnapshot, with: copy.url, version: version)
        }
        #expect(error?.message == "The destination object changed before it could be replaced.")
        #expect(try Data(contentsOf: copy.url) == Data("edited".utf8))
    }

    @Test func deleteOffersConfirmationForFilesAndUsesTheConfirmedETag() async throws {
        let provider = try makeS3Provider()
        let systems = FileSystems(additional: [provider])
        let files = Set(["note.txt", "other.txt"].map { provider.root.appending(path: $0, directoryHint: .notDirectory) })
        let folder = provider.root.appending(path: "folder", directoryHint: .isDirectory)
        #expect(systems.canDeleteWithoutTrash(files))
        #expect(!systems.allows(.delete, at: provider.root))
        #expect(!systems.allows(.delete, at: folder))
        #expect(!systems.allows(.rename, at: folder))

        for file in files {
            let snapshot = try await systems.snapshot(file, for: .delete)
            #expect(snapshot.version == S3StubProtocol.originalETag)
            try await systems.delete(snapshot)
        }
    }

    @Test func deleteRejectsAChangedObjectAndAnObjectWithoutAnETag() async throws {
        let provider = try makeS3Provider()
        let systems = FileSystems(additional: [provider])
        let changed = provider.root.appending(path: "changed.txt", directoryHint: .notDirectory)
        let snapshot = try await systems.snapshot(changed, for: .delete)
        let error = await #expect(throws: ConnectionError.self) { try await systems.delete(snapshot) }
        #expect(error?.message == "The S3 object changed or disappeared before it could be deleted.")

        let unverified = provider.root.appending(path: "unverified.txt", directoryHint: .notDirectory)
        await #expect(throws: ConnectionError.self) { try await systems.snapshot(unverified, for: .delete) }
    }
}

private func makeS3Provider(host: String = "s3.example.invalid") throws -> S3FileSystem {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [S3StubProtocol.self]
    return try S3FileSystem(connection: .init(kind: .s3, bucket: "test-bucket", pathStyle: true),
                            credentials: .init(accessKey: "test", password: "test"),
                            endpoint: URL(string: "https://\(host)")!, configuration: configuration)
}

private final class S3RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: [URLRequest]] = [:]

    func record(_ request: URLRequest, host: String) {
        lock.withLock { entries[host, default: []].append(request) }
    }

    func requests(for host: String) -> [URLRequest] {
        lock.withLock { entries[host] ?? [] }
    }
}

private final class S3StubProtocol: URLProtocol, @unchecked Sendable {
    static let originalETag = "\"original\""
    static let editedETag = "\"edited\""
    static let log = S3RequestLog()

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return host == "s3.example.invalid" || host.hasSuffix(".s3.example.invalid")
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let host = url.host, url.pathComponents.dropFirst().first == "test-bucket" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.log.record(request, host: host)
        let etag = request.value(forHTTPHeaderField: "If-Match")
        let serverETag = url.lastPathComponent == "changed.txt" ? Self.editedETag : Self.originalETag
        var status = 200
        var headers = ["ETag": Self.originalETag]
        var body = Data()
        switch request.httpMethod {
        case "HEAD":
            if url.lastPathComponent == "unverified.txt" { headers.removeValue(forKey: "ETag") }
            if ["new+ name.txt", "copy-error.txt"].contains(url.lastPathComponent) { status = 404 }
        case "GET":
            if let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems {
                (status, body) = Self.listing(query)
            } else {
                body = Data("original".utf8)
            }
            headers["Content-Length"] = String(body.count)
        case "PUT" where request.value(forHTTPHeaderField: "x-amz-copy-source") != nil:
            let xml = url.lastPathComponent == "copy-error.txt"
                ? "<Error><Code>InternalError</Code><Message>Copy failed on the server.</Message></Error>"
                : "<CopyObjectResult><ETag>\(Self.editedETag)</ETag></CopyObjectResult>"
            body = Data(xml.utf8)
        case "PUT":
            let digest = SHA256.hash(data: Data("edited".utf8)).map { String(format: "%02x", $0) }.joined()
            if etag != serverETag || request.value(forHTTPHeaderField: "X-Amz-Content-Sha256") != digest { status = 412 }
            headers["ETag"] = Self.editedETag
        case "DELETE":
            if url.lastPathComponent == "blocked-deletion.txt" {
                status = 403
            } else {
                status = etag == nil || etag == serverETag ? 204 : 412
            }
        default:
            status = 405
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func listing(_ query: [URLQueryItem]) -> (Int, Data) {
        let prefix = query.first(where: { $0.name == "prefix" })?.value
        func object(_ key: String, etag: String = originalETag) -> String {
            "<Contents><Key>\(key)</Key><ETag>\(etag)</ETag><Size>1</Size></Contents>"
        }
        let payload: String
        let encoding = prefix == "raw/" ? "" : "<EncodingType>url</EncodingType>"
        switch prefix {
        case "":
            payload = object("untitled+file.txt") + object("a%2Bb.txt") + object("escaped%20space.txt")
                + "<CommonPrefixes><Prefix>my+folder%2F</Prefix></CommonPrefixes><CommonPrefixes><Prefix>raw%2F</Prefix></CommonPrefixes>"
        case "raw/":
            payload = object("raw/raw+plus.txt")
        default:
            return (400, Data())
        }
        return (200, Data("<ListBucketResult>\(encoding)\(payload)</ListBucketResult>".utf8))
    }
}
