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
        #expect(metadata[.dimensions]?.value == .dimensions(width: 24, height: 16))
        #expect(metadata[.cameraModel]?.display == "Test A")
        #expect(metadata[.captureDate]?.filename == "2026-03-14_09-26-53")
        #expect(metadata[.captureDate]?.value == .localDateTime("2026-03-14T09:26:53"))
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
        #expect(tags[.trackNumber]?.value == .integer(3))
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

    @Test func scriptCachesSuccessfulFilesAndRetriesFailures() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appending(path: "first.txt")
        let retry = root.appending(path: "retry.txt")
        for url in [first, retry] { try Data("fixture".utf8).write(to: url) }
        let systems = FileSystems()
        let firstItem = try await systems.item(at: first)
        let retryItem = try await systems.item(at: retry)
        let items = [firstItem, retryItem]
        var source = MetadataSourceDefinition()
        source.name = "Fixture"
        source.extensions = "txt"
        source.fields = [.init(key: "number", name: "Number", type: .integer),
                         .init(key: "tags", name: "Tags", isList: true)]
        source.script = #"""
        extract() {
            local path="$1"
            print -r -- "$$:${path:t}" >> "${path:h}/reads.log"
            [[ "${path:t}" != "retry.txt" || -f "${path:h}/ready" ]] || return 5
            filetor_meta_set number "$(metadata_test_value)"
            filetor_meta_add tags "one, two"
        }
        filetor_meta_each extract
        """#
        let helpers = "metadata_test_value() { print -r -- 42; }"
        let initial = await systems.fileMetadata(for: items, using: source, helpers: helpers)
        #expect(initial[firstItem.url]?["number"]?.value == .integer(42))
        #expect(initial[firstItem.url]?["tags"]?.value == .list([.text("one, two")]))
        #expect(initial[retryItem.url] == nil)
        let log = root.appending(path: "reads.log")
        let initialReads = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        #expect(initialReads.count == 2)
        #expect(Set(initialReads.map { $0.prefix { $0 != ":" } }).count == 1)

        try Data().write(to: root.appending(path: "ready"))
        let retried = await systems.fileMetadata(for: items, using: source, helpers: helpers)
        #expect(retried[retryItem.url]?["number"]?.value == .integer(42))
        let readsAfterRetry = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        #expect(readsAfterRetry.count == 3)
        #expect(readsAfterRetry.last?.hasSuffix(":retry.txt") == true)

        source.revision += 1
        source.script += "\nprint -ru2 -- 'new source revision'\n"
        let revised = await systems.fileMetadata(for: [firstItem], using: source, helpers: helpers)
        #expect(revised[firstItem.url]?["number"]?.value == .integer(42))
        let readsAfterRevision = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        #expect(readsAfterRevision.count == 4)

        let changedHelpers = "metadata_test_value() { print -r -- 43; }"
        let updated = await systems.fileMetadata(for: [firstItem], using: source, helpers: changedHelpers)
        #expect(updated[firstItem.url]?["number"]?.value == .integer(43))
    }

    @Test func overlappingMetadataRequestsShareReadsAndDiscardInvalidatedResults() async throws {
        let cache = FileMetadataCache()
        let started = AsyncStream<[URL]>.makeStream()
        let releaseFirst = AsyncStream<Void>.makeStream()
        let firstItem = sampleItem("first")
        let sharedItem = sampleItem("shared")
        let lastItem = sampleItem("last")
        let extractor = FileMetadataExtractor(id: .script(UUID(), revision: 1, helpers: "")) { items, emit in
            started.continuation.yield(items.map(\.url))
            if items.count == 2 {
                for await _ in releaseFirst.stream { break }
            }
            for item in items { await emit((item.url, ["name": FileMetadataValue(item.name)])) }
        }
        var calls = started.stream.makeAsyncIterator()
        let first = Task { await cache.metadata(for: [firstItem, sharedItem], using: extractor, priority: .background) }
        defer { releaseFirst.continuation.finish() }
        #expect(await calls.next() == [firstItem.url, sharedItem.url])
        let overlapping = Task { await cache.metadata(for: [sharedItem, lastItem], using: extractor, priority: .visible) }
        #expect(await calls.next() == [lastItem.url])

        await cache.invalidate([firstItem.url])
        let refreshed = await cache.metadata(for: [firstItem], using: extractor, priority: .visible)
        #expect(await calls.next() == [firstItem.url])
        releaseFirst.continuation.finish()
        #expect(refreshed[firstItem.url]?["name"]?.value == .text("first"))
        #expect(await first.value[firstItem.url] == nil)
        let joined = await overlapping.value
        #expect(joined[sharedItem.url]?["name"]?.value == .text("shared"))
        #expect(joined[lastItem.url]?["name"]?.value == .text("last"))
    }

    @Test func visibleMetadataRunsWhileBackgroundBatchesAreQueued() async {
        let cache = FileMetadataCache()
        let calls = AsyncStream<[URL]>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        let release = Task {
            for await _ in gate.stream { break }
        }
        defer { gate.continuation.finish() }
        let extractor = FileMetadataExtractor(id: .script(UUID(), revision: 1, helpers: "")) { items, _ in
            calls.continuation.yield(items.map(\.url))
            await release.value
        }
        let background = (0..<64).map { sampleItem("background-\($0)") }
        let backgroundRead = Task { await cache.metadata(for: background, using: extractor, priority: .background) }
        var started = calls.stream.makeAsyncIterator()
        for _ in 0..<3 {
            #expect(await started.next()?.count == 16)
        }
        let visible = sampleItem("visible")
        let visibleRead = Task { await cache.metadata(for: [visible], using: extractor, priority: .visible) }
        #expect(await started.next() == [visible.url])
        gate.continuation.finish()
        _ = await visibleRead.value
        _ = await backgroundRead.value
    }

    private func sampleItem(_ name: String) -> FileItem {
        let url = FileManager.default.temporaryDirectory.appending(path: name)
        return FileItem(reference: FileReference(url), isDirectory: false)
    }

    private func fixture(_ name: String, _ fileExtension: String) throws -> URL {
        try #require(Bundle(for: MediaFixtureBundle.self).url(forResource: name, withExtension: fileExtension))
    }
}
