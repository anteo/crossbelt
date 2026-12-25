import CryptoKit
import Foundation
import Testing
@testable import Crossbelt

struct S3FileSystemTests {
    @Test func fileMetadataDoesNotRequestS3ObjectContents() async throws {
        let host = "media-metadata.s3.example.invalid"
        let provider = try makeS3Provider(host: host)
        let systems = FileSystems(additional: [provider])
        let item = FileItem(reference: FileReference(provider.root.appending(path: "photo.jpg")), isDirectory: false)
        #expect(await systems.fileMetadata(for: item, requiring: [.captureDate, .dimensions]).isEmpty)
        #expect(S3StubProtocol.log.requests(for: host).isEmpty)
    }

    @Test func synchronizationIdentityIsStableAcrossConnectionsAndIncludesTheFolder() throws {
        let host = "identity.s3.example.invalid"
        let first = try makeS3Provider(host: host)
        let next = try makeS3Provider(host: host)
        let systems = FileSystems(additional: [first, next])
        let a = first.root.appending(path: "Projects", directoryHint: .isDirectory)
        let b = next.root.appending(path: "Projects", directoryHint: .isDirectory)
        let original = try #require(systems.synchronizationIdentity(at: a))
        #expect(original == systems.synchronizationIdentity(at: b))
        #expect(original != systems.synchronizationIdentity(at: next.root))
        #expect(first.root != next.root)
    }

    @Test @MainActor func newS3FolderAsksForItsNameAndReportsACollision() async throws {
        let host = "named-folder.s3.example.invalid"
        let provider = try makeS3Provider(host: host)
        let app = AppModel(fileSystems: FileSystems(additional: [provider]))
        app.active.navigate(to: provider.root)

        app.newFolder()
        try #require(app.newFolderRequest != nil)
        #expect(!app.canSubmitNewFolderName)
        app.newFolderName = "nested/name"
        #expect(!app.canSubmitNewFolderName)
        app.cancelNewFolder()
        #expect(app.newFolderRequest == nil)
        #expect(S3StubProtocol.log.requests(for: host).allSatisfy { $0.httpMethod != "PUT" })

        app.newFolder()
        let request = try #require(app.newFolderRequest)
        app.newFolderName = "Drafts + Review"
        #expect(app.canSubmitNewFolderName)
        app.confirmNewFolder(request)
        try #require(try await waitForPane { S3StubProtocol.log.requests(for: host).contains { $0.httpMethod == "PUT" } })
        let upload = try #require(S3StubProtocol.log.requests(for: host).first { $0.httpMethod == "PUT" })
        #expect(upload.url?.absoluteString.hasSuffix("/Drafts%20%2B%20Review/") == true)
        #expect(upload.value(forHTTPHeaderField: "If-None-Match") == "*")
        #expect(app.newFolderRequest == nil)
        #expect(app.renameRequest(in: app.active) == nil)

        app.newFolder()
        let collision = try #require(app.newFolderRequest)
        app.newFolderName = "Existing"
        app.confirmNewFolder(collision)
        try #require(try await waitForPane { app.alert != nil })
        #expect(app.alert == L10n.text("An item with this name already exists."))
        #expect(S3StubProtocol.log.requests(for: host).filter { $0.httpMethod == "PUT" }.count == 1)
    }

    @Test func reviewedS3ReplacementChecksETagAndPublishesWithIfMatch() async throws {
        let host = "reviewed-copy.s3.example.invalid"
        let provider = try makeS3Provider(host: host)
        let systems = FileSystems(additional: [provider])
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let data = Data("edited".utf8)
        let source = temporary.appending(path: "changed.txt")
        try data.write(to: source)
        let item = try await systems.item(at: source)
        let destination = provider.root.appending(path: "changed.txt")
        let metadata = ReviewedFileCopy.Metadata(size: item.size, modified: item.modified, providerVersion: nil)

        func plan(version: String) -> ReviewedFileCopy {
            ReviewedFileCopy(source: source, sourceMetadata: metadata, destination: destination, destinationRoot: provider.root,
                             destinationMetadata: .init(size: 8, modified: Date(timeIntervalSince1970: 1_700_000_000.4),
                                                        providerVersion: version))
        }

        await #expect(throws: ReviewedCopyConflict.self) {
            try await systems.transferReviewedCopy(plan(version: S3StubProtocol.originalETag))
        }
        #expect(S3StubProtocol.log.requests(for: host).allSatisfy { $0.httpMethod == "HEAD" })
        let result = try await systems.transferReviewedCopy(plan(version: S3StubProtocol.editedETag))
        #expect(result == destination)
        let writes = S3StubProtocol.log.requests(for: host).filter { $0.httpMethod == "PUT" }
        #expect(writes.count == 1)
        #expect(writes.first?.value(forHTTPHeaderField: "If-Match") == S3StubProtocol.editedETag)
    }

    @Test func recursiveSearchListsPrefixesWithoutDownloadingObjects() async throws {
        let host = "recursive.s3.example.invalid"
        let provider = try makeS3Provider(host: host)
        let systems = FileSystems(additional: [provider])
        #expect(systems.searchFeatures(at: provider.root) == .listing)
        var matches: [FileItem] = []
        let query = SavedSearch(extensions: "txt", minBytes: 1)
        for await batch in await systems.search(query, in: provider.root, showHidden: false) {
            #expect(batch.error == nil)
            matches.append(contentsOf: batch.items)
        }
        #expect(matches.count == 5)
        let match = try #require(matches.first { $0.name == "review plan.txt" })
        #expect(match.folder == "my folder")
        #expect(match.reference.root == provider.root)
        let requests = S3StubProtocol.log.requests(for: host)
        #expect(requests.count == 3)
        #expect(requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.query != nil })
    }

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
        #expect(systems.allows(.delete, at: folder))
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

    @Test func deleteFolderUsesAllPagesAndRemovesOnlyTheConfirmedKeys() async throws {
        let host = "folder.s3.example.invalid"
        let provider = try makeS3Provider(host: host)
        let systems = FileSystems(additional: [provider])
        let folder = provider.root.appending(path: "folder", directoryHint: .isDirectory)
        let snapshot = try await systems.snapshot(folder, for: .delete)
        #expect(snapshot.contentsCount == 3)
        #expect(S3StubProtocol.log.requests(for: host).compactMap(\.httpMethod) == ["GET", "GET"])

        try await systems.delete(snapshot)
        let requests = S3StubProtocol.log.requests(for: host)
        #expect(requests.compactMap(\.httpMethod) == ["GET", "GET", "DELETE", "DELETE", "DELETE"])
        let deletions = requests.filter { $0.httpMethod == "DELETE" }
        let paths = deletions.compactMap { $0.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedPath } }
        #expect(paths == ["/test-bucket/folder/", "/test-bucket/folder/a%20file.txt", "/test-bucket/folder/sub/deep%2Bname.txt"])
        #expect(deletions.map { $0.value(forHTTPHeaderField: "If-Match") } == [S3StubProtocol.originalETag, S3StubProtocol.originalETag, S3StubProtocol.editedETag])
    }

    @Test func deleteFolderReportsPartialSuccessAndRejectsKeysOutsideItsPrefix() async throws {
        let host = "partial-folder.s3.example.invalid"
        let provider = try makeS3Provider(host: host)
        let systems = FileSystems(additional: [provider])
        let folder = provider.root.appending(path: "partial", directoryHint: .isDirectory)
        let snapshot = try await systems.snapshot(folder, for: .delete)
        let error = await #expect(throws: PartialTransferError.self) { try await systems.delete(snapshot) }
        #expect(error?.message.contains("Confirmed deletion of 1 of 2 S3 objects") == true)

        let invalid = provider.root.appending(path: "invalid", directoryHint: .isDirectory)
        await #expect(throws: ConnectionError.self) { try await systems.snapshot(invalid, for: .delete) }
        let ambiguous = provider.root.appending(path: "ambiguous", directoryHint: .isDirectory)
        await #expect(throws: ConnectionError.self) { try await systems.snapshot(ambiguous, for: .delete) }
        #expect(S3StubProtocol.log.requests(for: host).filter { $0.httpMethod == "DELETE" }.count == 2)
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
        let serverETag = ["changed.txt", "deep+name.txt"].contains(url.lastPathComponent) ? Self.editedETag : Self.originalETag
        var status = 200
        var headers = ["ETag": Self.originalETag]
        var body = Data()
        switch request.httpMethod {
        case "HEAD":
            if host == "reviewed-copy.s3.example.invalid" {
                headers["ETag"] = serverETag
                headers["Content-Length"] = "8"
                headers["Last-Modified"] = "Tue, 14 Nov 2023 22:13:20 GMT"
            }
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
        case "PUT" where host == "named-folder.s3.example.invalid" && url.absoluteString.hasSuffix("/"):
            status = request.value(forHTTPHeaderField: "If-None-Match") == "*" ? 200 : 412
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
        let token = query.first(where: { $0.name == "continuation-token" })?.value
        let delimiter = query.first(where: { $0.name == "delimiter" })?.value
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
        case "my folder/" where delimiter == "/":
            payload = object("my+folder%2Freview+plan.txt")
        case "Drafts + Review/":
            payload = ""
        case "Existing/":
            payload = object("Existing%2F")
        case "folder/" where delimiter == nil && token == nil:
            payload = object("folder%2F") + object("folder%2Fa+file.txt")
                + "<IsTruncated>true</IsTruncated><NextContinuationToken>next+page</NextContinuationToken>"
        case "folder/" where delimiter == nil && token == "next+page":
            payload = object("folder%2Fsub%2Fdeep%2Bname.txt", etag: editedETag)
        case "partial/" where delimiter == nil:
            payload = object("partial%2Fgood.txt") + object("partial%2Fchanged.txt")
        case "invalid/" where delimiter == nil:
            payload = object("invalid-neighbor%2Ffile.txt")
        case "ambiguous/" where delimiter == nil:
            payload = object("ambiguous%2F..%2Foutside.txt")
        default:
            return (400, Data())
        }
        return (200, Data("<ListBucketResult>\(encoding)\(payload)</ListBucketResult>".utf8))
    }
}
