import Foundation
import Testing
@testable import Crossbelt

private func photoFixtures(in directory: URL, names: [String]) throws -> [FileItem] {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return try names.enumerated().map { index, name in
        let url = directory.appending(path: name)
        try Data(repeating: UInt8(index), count: 4).write(to: url)
        return FileItem(url: url)
    }
}

private actor PhotoVolumeProbe {
    let volume: URL
    private(set) var lookups: [URL] = []

    init(_ volume: URL) { self.volume = volume }

    func networkVolume(for url: URL) -> URL {
        lookups.append(url)
        return volume
    }
}

@Test @MainActor func photoPrefetchPlansNearestPhotosInPaneOrder() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let items = try photoFixtures(in: root, names: ["outside.jpg", "far.jpg", "notes.txt", "before.jpg",
                                                   "current.jpg", "after.jpg", "second.jpg", "third.jpg", "outside2.jpg"])
    let plan = try #require(PhotoPreviewPrefetch.Plan(current: items[4], in: items))
    let names = plan.neighbors.map { $0.url.lastPathComponent }
    #expect(names == ["after.jpg", "before.jpg", "second.jpg", "third.jpg", "far.jpg"])
    #expect(PhotoPreviewPrefetch.Plan(current: items[2], in: items) == nil)
}

@Test @MainActor func galleryPhotoCacheCountsEvictedCopiesStillInUse() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let volume = root.appending(path: "Volume", directoryHint: .isDirectory)
    let items = try photoFixtures(in: volume, names: ["first.jpg", "second.jpg", "third.jpg"])
    let workspace = LocalFileWorkspace(root: root.appending(path: "Workspace"))
    let prefetch = PhotoPreviewPrefetch(workspace: workspace, byteLimit: 4, delay: .zero) { _ in volume }
    let forward = try #require(PhotoPreviewPrefetch.Plan(current: items[0], in: Array(items.prefix(2))))
    let next = try #require(PhotoPreviewPrefetch.Plan(current: items[1], in: Array(items.suffix(2))))

    await prefetch.prefetch(forward, for: .gallery)
    var displayed = prefetch.cachedCopy(for: items[1])
    let savedURL = try #require(displayed?.url)
    #expect(try Data(contentsOf: savedURL) == Data(contentsOf: items[1].url))

    await prefetch.prefetch(next, for: .gallery)
    #expect(prefetch.cachedCopy(for: items[2]) == nil)
    #expect(FileManager.default.fileExists(atPath: savedURL.path))

    displayed = nil
    #expect(!FileManager.default.fileExists(atPath: savedURL.path))
    await prefetch.prefetch(next, for: .gallery)
    #expect(prefetch.cachedCopy(for: items[2]) != nil)
}

@Test @MainActor func quickLookPrefetchCreatesNoLocalCopiesAndGalleryReusesOnlyCurrentVersions() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let volume = root.appending(path: "Volume", directoryHint: .isDirectory)
    let items = try photoFixtures(in: volume, names: ["first.jpg", "second.jpg"])
    let workspaceURL = root.appending(path: "Workspace")
    let workspace = LocalFileWorkspace(root: workspaceURL)
    let probe = PhotoVolumeProbe(volume)
    let prefetch = PhotoPreviewPrefetch(workspace: workspace, delay: .zero) { await probe.networkVolume(for: $0) }
    let plan = try #require(PhotoPreviewPrefetch.Plan(current: items[0], in: items))

    await prefetch.prefetch(plan, for: .quickLook)
    await prefetch.prefetch(plan, for: .quickLook)
    let lookups = await probe.lookups
    #expect(lookups == [items[0].url, items[1].url, items[0].url])
    #expect(!FileManager.default.fileExists(atPath: workspaceURL.path))
    #expect(prefetch.cachedCopy(for: items[1]) == nil)

    await prefetch.prefetch(plan, for: .gallery)
    #expect(prefetch.cachedCopy(for: items[1]) != nil)
    let modified = items[1].modified.addingTimeInterval(10)
    try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: items[1].url.path)
    #expect(prefetch.cachedCopy(for: FileItem(url: items[1].url)) == nil)
}
