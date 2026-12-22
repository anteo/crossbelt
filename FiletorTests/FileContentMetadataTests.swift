import Foundation
import Testing
@testable import Filetor

private final class MediaFixtureBundle {}

struct FileContentMetadataTests {
    @Test func photoMetadataIsSharedWithBatchRenameAndMissingValuesSkipOneRule() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let tagged = root.appending(path: "tagged.jpg")
        let untagged = root.appending(path: "untagged.jpg")
        try FileManager.default.copyItem(at: fixture("metadata-photo", "jpg"), to: tagged)
        try FileManager.default.copyItem(at: fixture("metadata-photo-untagged", "jpg"), to: untagged)
        let systems = FileSystems()

        let taggedItem = try await systems.item(at: tagged)
        let metadata = await systems.fileMetadata(for: taggedItem, requiring: [.dimensions])
        #expect(metadata[.dimensions]?.display == "24×16")
        #expect(metadata[.cameraModel]?.display == "Test A")
        #expect(metadata[.captureDate]?.filename == "2026-03-14_09-26-53")
        let untaggedItem = try await systems.item(at: untagged)
        let missing = await systems.fileMetadata(for: untaggedItem, requiring: [.cameraModel])
        #expect(missing[.cameraModel] == nil)
        #expect(missing[.captureDate] == nil)
        #expect(missing[.dimensions]?.display == "24×16")

        let urls = [tagged, untagged]
        let preview = try await BatchRenamePreview.load(urls: urls, nativeURLs: urls, using: systems)
        let rules = [
            BatchRenameRule(operation: .metadata, position: .beginning, dateSuffix: "_", contentField: .captureDate),
            BatchRenameRule(operation: .add, text: "-done"),
        ]
        let rows = try await preview.rows(for: rules)
        #expect(rows.map(\.name) == ["2026-03-14_09-26-53_tagged-done.jpg", "untagged-done.jpg"])
        #expect(rows.allSatisfy { $0.problem == nil })
    }

    @Test(arguments: ["m4a", "mp3"])
    func audioMetadataReadsTagsTrackAndDuration(_ fileExtension: String) async throws {
        let url = try fixture("metadata-tagged", fileExtension)
        let systems = FileSystems()
        let item = try await systems.item(at: url)
        let tags = await systems.fileMetadata(for: item, requiring: [.title])
        #expect(tags[.title]?.display == "Test track")
        #expect(tags[.artist]?.display == "Test artist")
        #expect(tags[.album]?.display == "Test album")
        #expect(tags[.trackNumber]?.display == "3")
        #expect(tags[.duration]?.display == "0:01")
        #expect(tags[.duration]?.filename == "0-01")
        #expect(tags[.dimensions] == nil)
    }

    @Test func untaggedAudioHasDurationAndNoDescriptiveTags() async throws {
        let url = try fixture("metadata-untagged", "m4a")
        let systems = FileSystems()
        let item = try await systems.item(at: url)
        let tags = await systems.fileMetadata(for: item, requiring: [.duration])
        #expect(Set(tags.keys) == [.duration])
    }

    @Test @MainActor func metadataReloadReadsAgainWithTheSameFingerprint() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "photo.jpg")
        let photo = try Data(contentsOf: fixture("metadata-photo", "jpg"))
        let cameraRange = try #require(photo.range(of: Data("Test A".utf8)))
        func write(camera: String) throws {
            var data = photo
            data.replaceSubrange(cameraRange, with: camera.utf8)
            try data.write(to: url)
        }
        try write(camera: "Test A")
        let systems = FileSystems()
        let pane = PaneModel(url: root, fileSystems: systems)
        try #require(await waitForPane { pane.items.count == 1 })
        let item = try await systems.item(at: url)
        #expect(await systems.fileMetadata(for: item, requiring: [.cameraModel])[.cameraModel]?.display == "Test A")

        try write(camera: "Test B")
        try FileManager.default.setAttributes([.modificationDate: item.modified], ofItemAtPath: url.path)
        #expect(await systems.fileMetadata(for: item, requiring: [.cameraModel])[.cameraModel]?.display == "Test A")
        pane.reloadCurrentLocation()
        try #require(await waitForPane { pane.fileMetadataRevision == 1 })
        let reloaded = await systems.fileMetadata(for: item, requiring: [.cameraModel])
        #expect(reloaded[.cameraModel]?.display == "Test B")

        try write(camera: "Test C")
        try FileManager.default.setAttributes([.modificationDate: item.modified.addingTimeInterval(5)], ofItemAtPath: url.path)
        let listing = try await systems.list(root, hidden: false)
        let changed = try #require(listing?.items.first)
        #expect(changed.modified != item.modified)
        let refreshed = await systems.fileMetadata(for: changed, requiring: [.cameraModel])
        #expect(refreshed[.cameraModel]?.display == "Test C")
    }

    private func fixture(_ name: String, _ fileExtension: String) throws -> URL {
        try #require(Bundle(for: MediaFixtureBundle.self).url(forResource: name, withExtension: fileExtension))
    }
}
