import CryptoKit
import Foundation
import Testing
@testable import Filetor

struct S3FileSystemTests {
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
        let staleSnapshot = FileMutationItem(url: changed, version: try #require(snapshot.version))
        let error = await #expect(throws: ConnectionError.self) {
            try await editor.replaceFile(staleSnapshot, with: copy.url, version: version)
        }
        #expect(error?.message == "The destination object changed before it could be replaced.")
        #expect(try Data(contentsOf: copy.url) == Data("edited".utf8))
    }
}

private func makeS3Provider() throws -> S3FileSystem {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [S3StubProtocol.self]
    return try S3FileSystem(connection: .init(kind: .s3, bucket: "test-bucket", pathStyle: true),
                            credentials: .init(accessKey: "test", password: "test"),
                            endpoint: URL(string: "https://s3.example.invalid")!, configuration: configuration)
}

private final class S3StubProtocol: URLProtocol, @unchecked Sendable {
    static let originalETag = "\"original\""
    static let editedETag = "\"edited\""

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "s3.example.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.pathComponents.dropFirst().first == "test-bucket" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let etag = request.value(forHTTPHeaderField: "If-Match")
        let serverETag = url.lastPathComponent == "changed.txt" ? Self.editedETag : Self.originalETag
        var status = 200
        var headers = ["ETag": Self.originalETag]
        var body = Data()
        switch request.httpMethod {
        case "HEAD":
            break
        case "GET":
            body = Data("original".utf8)
            headers["Content-Length"] = String(body.count)
        case "PUT":
            let digest = SHA256.hash(data: Data("edited".utf8)).map { String(format: "%02x", $0) }.joined()
            if etag != serverETag || request.value(forHTTPHeaderField: "X-Amz-Content-Sha256") != digest { status = 412 }
            headers["ETag"] = Self.editedETag
        default:
            status = 405
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}
