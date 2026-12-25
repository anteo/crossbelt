import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Crossbelt
import os

private final class MediaFixtureBundle {}

struct FileContentMetadataTests {
    @Test @MainActor func photoMetadataIsSharedWithBatchRenameAndMissingValuesSkipOneRule() async throws {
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

        let suite = "CrossbeltTests.PhotoRename.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = try #require(MetadataSourceStore(defaults: defaults).sources.first { $0.mimeTypes == "image/*" })
        let date = try #require(source.fields.first { $0.key == "captureDate" })
        let urls = [tagged, untagged]
        let preview = try await BatchRenamePreview.load(urls: urls, nativeURLs: urls, using: systems)
        let rules = [
            BatchRenameRule(operation: .metadata, position: .beginning, dateSuffix: "_",
                            metadataField: .init(sourceID: source.id, fieldID: date.id)),
            BatchRenameRule(operation: .add, text: "-done"),
        ]
        let rows = try await preview.rows(for: rules, sources: [source])
        #expect(rows.map(\.name) == ["2026-03-14_09-26-53_tagged-done.jpg", "untagged-done.jpg"])
        #expect(rows.allSatisfy { $0.problem == nil })
    }

    @Test(arguments: ["m4a", "mp3"]) @MainActor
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

        let suite = "CrossbeltTests.AudioRename.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = try #require(MetadataSourceStore(defaults: defaults).sources.first { $0.mimeTypes == "audio/*" })
        let duration = try #require(source.fields.first { $0.key == "duration" })
        let rule = BatchRenameRule(operation: .metadata, datePrefix: "_",
                                   metadataField: .init(sourceID: source.id, fieldID: duration.id))
        let preview = try await BatchRenamePreview.load(urls: [url], nativeURLs: [url], using: systems)
        let rows = try await preview.rows(for: [rule], sources: [source])
        #expect(rows.map(\.name) == ["metadata-tagged_0-01.\(fileExtension)"])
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
            crossbelt_meta_set number "$(metadata_test_value)"
            crossbelt_meta_add tags "one, two"
        }
        crossbelt_meta_each extract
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

    @Test func scrollMetadataRequestsDelayOnlyNewReads() async throws {
        let cache = FileMetadataCache()
        let warm = sampleItem("warm")
        let cold = sampleItem("cold")
        let reads = AsyncStream<ContinuousClock.Instant>.makeStream()
        defer { reads.continuation.finish() }
        var starts = reads.stream.makeAsyncIterator()
        let extractor = FileMetadataExtractor(id: .script(UUID(), revision: 1, helpers: "")) { items, emit in
            reads.continuation.yield(ContinuousClock.now)
            for item in items { await emit((item.url, ["name": FileMetadataValue(item.name)])) }
        }
        _ = await cache.metadata(for: [warm], using: extractor, priority: .background)
        _ = await starts.next()
        #expect(cache.readyFields(for: warm, source: extractor.id)?["name"]?.display == "warm")
        #expect(cache.readyFields(for: cold, source: extractor.id) == nil)

        let warmActivity = AsyncStream<Void>.makeStream()
        let cached = await cache.updates(for: [warm], using: extractor, priority: .visible, activity: warmActivity.continuation)
        var cachedResults = cached.makeAsyncIterator()
        var warmEvents = warmActivity.stream.makeAsyncIterator()
        #expect(await cachedResults.next()?.url == warm.url)
        #expect(await warmEvents.next() == nil)

        let requestedAt = ContinuousClock.now
        let stream = await cache.updates(for: [cold, warm], using: extractor, priority: .visible, debounceMisses: true)
        var results = stream.makeAsyncIterator()
        #expect(await results.next()?.url == warm.url)
        #expect(await results.next()?.url == cold.url)
        let startedAt = try #require(await starts.next())
        #expect(startedAt - requestedAt >= .milliseconds(50))
        #expect(await results.next() == nil)

        await cache.invalidate([warm.url])
        #expect(cache.readyFields(for: warm, source: extractor.id) == nil)
    }

    @Test func fullMetadataCacheKeepsItemsRecentlyReadByTheTable() async throws {
        let cache = FileMetadataCache()
        let painted = sampleItem("painted")
        let streamed = sampleItem("streamed")
        let oldest = sampleItem("oldest")
        let newcomers = [sampleItem("new-1"), sampleItem("new-2")]
        let extracted = OSAllocatedUnfairLock(initialState: [URL]())
        let extractor = FileMetadataExtractor(id: .script(UUID(), revision: 1, helpers: "")) { items, emit in
            extracted.withLock { $0.append(contentsOf: items.map(\.url)) }
            for item in items { await emit((item.url, ["name": FileMetadataValue(item.name)])) }
        }

        _ = await cache.metadata(for: [painted, streamed, oldest], using: extractor, priority: .background)
        let filler = (0..<2_045).map { sampleItem("filler-\($0)") }
        _ = await cache.metadata(for: filler, using: extractor, priority: .background)
        #expect(cache.readyFields(for: painted, source: extractor.id)?["name"]?.display == "painted")
        #expect(await cache.metadata(for: [streamed], using: extractor, priority: .visible)[streamed.url] != nil)
        _ = await cache.metadata(for: newcomers, using: extractor, priority: .background)
        #expect(cache.readyFields(for: oldest, source: extractor.id) == nil)

        extracted.withLock { $0.removeAll() }
        for item in [painted, streamed, painted] {
            let updates = await cache.updates(for: [item], using: extractor, priority: .visible, debounceMisses: true)
            var iterator = updates.makeAsyncIterator()
            #expect(await iterator.next()?.fields["name"]?.display == item.name)
            #expect(await iterator.next() == nil)
        }
        #expect(extracted.withLock { $0.isEmpty })
    }

    @Test @MainActor func scrollingStoppedMetadataSearchReusesReadResultsAndSourceSkips() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let images = ["first.jpg", "second.jpg", "third.jpg"].map { root.appending(path: $0) }
        for image in images { try Data().write(to: image) }
        var source = MetadataSourceDefinition()
        source.name = "Search scroll fixture"
        source.extensions = "jpg"
        source.fields = [.init(key: "camera", name: "Camera")]
        source.script = #"""
        read_count=0
        read_camera() {
            local folder="${1:h}"
            if (( ++read_count > 2 )); then
                for attempt in {1..100}; do
                    [[ -f "$folder/stopped" ]] && break
                    /bin/sleep 0.1
                done
            fi
            /bin/sleep 0.25
            print -r -- "${1:t}" >> "$folder/reads.log"
            crossbelt_meta_set camera "IXUS"
        }
        crossbelt_meta_each read_camera
        """#
        let suite = "CrossbeltTests.SearchScroll.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sources = MetadataSourceStore(defaults: defaults)
        sources.save(source)
        let tools = ExternalToolStore(defaults: defaults)
        let systems = FileSystems()
        let pane = PaneModel(url: root, fileSystems: systems, metadataSources: sources, externalTools: tools, sortDefaults: defaults)
        let camera = try #require(MetadataSearchField.options(in: source).first)
        let query = SavedSearch(name: "IXUS", folder: root.path, extensions: "jpg",
                                metadataConditions: [camera.condition(in: source, comparison: .contains, value: "ixus")])
        defer {
            pane.stopSearch()
            try? Data().write(to: root.appending(path: "stopped"))
        }
        pane.showSaved(query)
        let started = try await waitForPane { pane.visibleFiles().count == 2 }
        try #require(started, "Visible rows: \(pane.visibleFiles().map(\.name)), error: \(pane.searchError ?? "")")
        #expect(pane.tagSearching)
        pane.stopSearch()
        #expect(!pane.tagSearching)
        let results = pane.visibleFiles()
        let audio = try #require(sources.sources.first { $0.mimeTypes == "audio/*" })
        let audioID = MetadataSourceScript.cacheID(for: audio, helpers: tools.scriptHelpers)
        for result in results + results.reversed() {
            await pane.readFileMetadata(for: [result], using: source, helpers: tools.scriptHelpers,
                                        priority: .visible, debounceMisses: true) { update in
                #expect(update.fields["camera"]?.display == "IXUS")
            }
            await pane.readFileMetadata(for: [result], using: audio, helpers: tools.scriptHelpers,
                                        priority: .visible, debounceMisses: true) { _ in
                Issue.record("A skipped source should not return metadata to the caller.")
            }
            #expect(systems.readyFileMetadata(for: result, source: audioID)?.isEmpty == true)
        }
        let activity = AsyncStream<Void>.makeStream()
        let skip = await systems.fileMetadataUpdates(for: results, using: audio, helpers: tools.scriptHelpers,
                                                     priority: .visible, debounceMisses: true, activity: activity.continuation)
        var updates = skip.makeAsyncIterator()
        var starts = activity.stream.makeAsyncIterator()
        #expect(await updates.next() == nil)
        #expect(await starts.next() == nil)
        let missing = FileItem(reference: FileReference(root.appending(path: "missing.jpg")), isDirectory: false)
        _ = await systems.fileMetadata(for: [missing], using: source, helpers: tools.scriptHelpers)
        let photoID = MetadataSourceScript.cacheID(for: source, helpers: tools.scriptHelpers)
        #expect(systems.readyFileMetadata(for: missing, source: photoID) == nil)
        let log = try String(contentsOf: root.appending(path: "reads.log"), encoding: .utf8)
        #expect(log.split(separator: "\n").map(String.init).sorted() == results.map(\.name).sorted())
    }

    @Test @MainActor func stoppingMetadataSortCancelsOnlyReadsWithoutOtherConsumers() async throws {
        let cache = FileMetadataCache()
        let exclusive = sampleItem("exclusive")
        let shared = sampleItem("shared")
        let privateGate = AsyncStream<Void>.makeStream()
        let sharedGate = AsyncStream<Void>.makeStream()
        let cancellations = AsyncStream<URL>.makeStream()
        var cancelled = Set<URL>()
        let observer = Task {
            for await url in cancellations.stream { cancelled.insert(url) }
        }
        defer {
            privateGate.continuation.finish()
            sharedGate.continuation.finish()
            cancellations.continuation.finish()
            observer.cancel()
        }
        let extractor = FileMetadataExtractor(id: .script(UUID(), revision: 1, helpers: "")) { items, emit in
            guard let item = items.first else { return }
            let gate = item.url == exclusive.url ? privateGate.stream : sharedGate.stream
            await withTaskCancellationHandler {
                for await _ in gate { break }
                if !Task.isCancelled { await emit((item.url, ["name": FileMetadataValue(item.name)])) }
            } onCancel: {
                cancellations.continuation.yield(item.url)
            }
        }
        let exclusiveSort = await cache.updates(for: [exclusive], using: extractor, priority: .background, cancelUnsharedReads: true)
        let sharedSort = await cache.updates(for: [shared], using: extractor, priority: .background, cancelUnsharedReads: true)
        let visible = await cache.updates(for: [shared], using: extractor, priority: .visible, debounceMisses: true)
        let exclusiveRead = Task { for await _ in exclusiveSort {} }
        let sharedRead = Task { for await _ in sharedSort {} }
        exclusiveRead.cancel()
        sharedRead.cancel()
        await exclusiveRead.value
        await sharedRead.value
        try #require(try await waitForPane { cancelled.contains(exclusive.url) })

        sharedGate.continuation.finish()
        var visibleUpdates = visible.makeAsyncIterator()
        #expect(await visibleUpdates.next()?.fields["name"]?.display == "shared")
        #expect(!cancelled.contains(shared.url))
    }

    @Test func crossbeltCLIReadsPathsWithSpacesAndPreservesPacketIDs() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = root.appending(path: "Test photo.jpg")
        let audio = root.appending(path: "Test audio.m4a")
        try FileManager.default.copyItem(at: fixture("metadata-photo", "jpg"), to: photo)
        try FileManager.default.copyItem(at: fixture("metadata-tagged", "m4a"), to: audio)
        let shell = ExternalScript(directory: root, body: #"from_helpers metadata "$@""#,
                                   arguments: [[.value(photo.lastPathComponent), .value(audio.lastPathComponent)]],
                                   helpers: #"from_helpers() { crossbelt_cli "$@"; }"#)
        let positional = shell.run()
        #expect(!positional.failed, "\(positional.text)")
        let records = try cliRecords(positional.standardOutput)
        try #require(records.count == 2)
        let photoFields = try #require(records[0]["fields"] as? [String: Any])
        let audioFields = try #require(records[1]["fields"] as? [String: Any])
        #expect(photoFields["cameraModel"] as? String == "Test A")
        #expect(audioFields["artist"] as? String == "Test artist")

        let filtered = ExternalScript(directory: root, body: #"crossbelt_cli metadata --fields cameraModel,artist "$@""#,
                                       arguments: [[.value(photo.lastPathComponent), .value(audio.lastPathComponent)]]).run()
        #expect(!filtered.failed, "\(filtered.text)")
        let filteredRecords = try cliRecords(filtered.standardOutput)
        try #require(filteredRecords.count == 2)
        let filteredPhoto = try #require(filteredRecords[0]["fields"] as? [String: String])
        let filteredAudio = try #require(filteredRecords[1]["fields"] as? [String: String])
        #expect(filteredPhoto == ["cameraModel": "Test A"])
        #expect(filteredAudio == ["artist": "Test artist"])

        let request = try JSONSerialization.data(withJSONObject: [
            "files": [
                ["id": "photo original ID", "path": photo.path],
                ["id": "missing original ID", "path": root.appending(path: "Missing photo.jpg").path],
                ["id": "audio original ID", "path": audio.path],
            ],
        ])
        let packet = ExternalScript(directory: root, body: "crossbelt_cli metadata --stdin", arguments: [[]]).run(input: request)
        #expect(!packet.failed, "\(packet.text)")
        let packetRecords = try cliRecords(packet.standardOutput)
        #expect(packetRecords.compactMap { $0["id"] as? String } == ["photo original ID", "missing original ID", "audio original ID"])
        #expect(packetRecords.first { $0["id"] as? String == "missing original ID" }?["error"] is String)
    }

    @Test func crossbeltCLIDispatchesHelpAndRejectsUnknownCommands() {
        let directory = FileManager.default.temporaryDirectory
        let help = ExternalScript(directory: directory, body: "crossbelt_cli help", arguments: [[]]).run()
        #expect(!help.failed)
        #expect(help.standardOutput.contains("crossbelt_cli metadata --stdin"))
        let unknown = ExternalScript(directory: directory, body: "crossbelt_cli unknown", arguments: [[]]).run()
        #expect(unknown.failed)
        #expect(unknown.standardError.contains("Unknown command"))
        #expect(unknown.standardOutput.isEmpty)
    }

    @Test func metadataCLIListsRawPhotoAndAudioFieldsAndSelectsDottedKeys() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = try fixture("metadata-photo", "jpg")
        let photo = root.appending(path: "Extra fields.jpg")
        let imageSource = try #require(CGImageSourceCreateWithURL(original as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
        let destination = try #require(CGImageDestinationCreateWithURL(photo as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifISOSpeedRatings: [320]],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 48.5, kCGImagePropertyGPSLatitudeRef: "N"],
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))

        let audio = try fixture("metadata-tagged", "mp3")
        let dump = ExternalScript(directory: root, body: #"crossbelt_cli metadata "$@""#,
                                  arguments: [[.value(photo.path), .value(audio.path)]]).run()
        #expect(!dump.failed, "\(dump.text)")
        let records = try cliRecords(dump.standardOutput)
        try #require(records.count == 2)
        let photoFields = try #require(records[0]["fields"] as? [String: Any])
        let audioFields = try #require(records[1]["fields"] as? [String: Any])
        #expect(photoFields["Exif.ISOSpeedRatings"] as? [Int] == [320])
        #expect(photoFields["GPS.Latitude"] as? Double == 48.5)
        #expect(photoFields["Container.FileSize"] is NSNumber)
        #expect(audioFields["Audio.id3/TIT2"] as? String == "Test track")

        let filtered = ExternalScript(directory: root,
                                       body: #"crossbelt_cli metadata --fields GPS.Latitude,Exif.ISOSpeedRatings.0,missing "$@""#,
                                       arguments: [[.value(photo.path)]]).run()
        #expect(!filtered.failed, "\(filtered.text)")
        let fields = try #require(cliRecords(filtered.standardOutput).first?["fields"] as? [String: Any])
        #expect(Set(fields.keys) == ["GPS.Latitude", "Exif.ISOSpeedRatings.0"])
        #expect(fields["Exif.ISOSpeedRatings.0"] as? Int == 320)
    }

    @Test func metadataSourceCanCallCrossbeltCLIForTheWholePacket() async throws {
        let systems = FileSystems()
        let photo = try await systems.item(at: fixture("metadata-photo", "jpg"))
        let audio = try await systems.item(at: fixture("metadata-tagged", "mp3"))
        var source = MetadataSourceDefinition()
        source.name = "Native CLI fixture"
        source.extensions = "jpg, mp3"
        source.script = "crossbelt_cli metadata --stdin"
        source.fields = [
            .init(key: "captureDate", name: "Date", type: .localDateTime),
            .init(key: "dimensions", name: "Size", type: .dimensions),
            .init(key: "Exif.DateTimeOriginal", name: "Original EXIF date"),
            .init(key: "Exif", name: "EXIF group", type: .json),
            .init(key: "Audio.id3/TPE1", name: "Raw artist"),
            .init(key: "duration", name: "Duration", type: .duration),
        ]
        let results = await systems.fileMetadata(for: [photo, audio], using: source, helpers: "")
        #expect(results[photo.url]?["captureDate"]?.value == .localDateTime("2026-03-14T09:26:53"))
        #expect(results[photo.url]?["dimensions"]?.value == .dimensions(width: 24, height: 16))
        #expect(results[photo.url]?["Exif.DateTimeOriginal"]?.value == .text("2026:03:14 09:26:53"))
        if case .object(let exif)? = results[photo.url]?["Exif"]?.value {
            #expect(exif["DateTimeOriginal"] == .text("2026:03:14 09:26:53"))
        } else {
            Issue.record("Expected an object for the selected EXIF group.")
        }
        #expect(results[photo.url]?["PixelWidth"] == nil)
        #expect(results[audio.url]?["Audio.id3/TPE1"]?.value == .text("Test artist"))
        #expect(results[audio.url]?["artist"] == nil)
        #expect(results[audio.url]?["trackNumber"] == nil)
        let duration = await systems.fileMetadata(for: audio, requiring: [.duration])[.duration]
        #expect(duration != nil)
        #expect(results[audio.url]?["duration"]?.value == duration?.value)
    }

    @Test @MainActor func photoAndAudioShellExamplesPreserveNativeMetadata() async throws {
        let suite = "CrossbeltTests.MetadataShellExample.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MetadataSourceStore(defaults: defaults)
        let systems = FileSystems()
        let samples = [(mime: "image/*", name: "metadata-photo", ext: "jpg", key: "cameraModel"),
                       (mime: "audio/*", name: "metadata-tagged", ext: "mp3", key: "artist")]
        for sample in samples {
            let source = try #require(store.sources.first { $0.mimeTypes == sample.mime })
            var draft = source
            draft.script = try #require(source.shellExample)
            #expect(draft.script != source.script)
            #expect(draft.shellExample == nil)
            #expect(store.sources.first { $0.id == source.id }?.script == source.script)

            let item = try await systems.item(at: fixture(sample.name, sample.ext))
            let expected = await systems.fileMetadata(for: [item], using: source, helpers: "")
            try #require(expected[item.url]?[sample.key] != nil)
            draft.revision += 1
            let actual = await systems.fileMetadata(for: [item], using: draft, helpers: "")
            #expect(actual == expected)

            draft.script = source.script + "\n# My changes"
            #expect(draft.shellExample == nil)
        }
    }

    @Test func metadataCLIStreamReachesTheCacheBeforeTheScriptFinishes() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = root.appending(path: "Photo.jpg")
        let audio = root.appending(path: "Track.mp3")
        try FileManager.default.copyItem(at: fixture("metadata-photo", "jpg"), to: photo)
        try FileManager.default.copyItem(at: fixture("metadata-tagged", "mp3"), to: audio)
        var source = MetadataSourceDefinition()
        source.name = "Streaming CLI fixture"
        source.extensions = "jpg, mp3"
        source.fields = [.init(key: "cameraModel", name: "Camera"), .init(key: "artist", name: "Artist")]
        source.script = #"""
        set_gate() { gate="${1:h}/resume"; }
        crossbelt_meta_each set_gate >/dev/null
        print -r -- started >> "${gate:h}/launches"
        crossbelt_cli metadata --stdin --fields cameraModel,artist | while IFS= read -r line; do
            print -r -- "$line"
            for attempt in {1..200}; do
                [[ -f "$gate" ]] && break
                /bin/sleep 0.02
            done
            [[ -f "$gate" ]] || exit 1
        done
        """#
        let systems = FileSystems()
        let photoItem = try await systems.item(at: photo)
        let audioItem = try await systems.item(at: audio)
        let stream = await systems.fileMetadataUpdates(for: [photoItem, audioItem], using: source,
                                                       helpers: "", priority: .visible)
        var updates = stream.makeAsyncIterator()
        let first = try #require(await updates.next())
        #expect(first.url == photoItem.url)
        #expect(first.fields["cameraModel"]?.value == .text("Test A"))

        let cached = await systems.fileMetadata(for: [photoItem], using: source, helpers: "")
        #expect(cached[photoItem.url] == first.fields)
        let launches = try String(contentsOf: root.appending(path: "launches"), encoding: .utf8)
        #expect(launches == "started\n")
        try Data().write(to: root.appending(path: "resume"))
        let second = try #require(await updates.next())
        #expect(second.url == audioItem.url)
        #expect(second.fields["artist"]?.value == .text("Test artist"))
        #expect(await updates.next() == nil)
    }

    @Test @MainActor func mediaSourceMigrationPreservesColumnsAndExistingSources() async throws {
        let suite = "CrossbeltTests.MetadataMigration.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = "metadataSources.records"
        var existing = MetadataSourceDefinition()
        existing.name = "My source"
        existing.extensions = "txt"
        existing.fields = [.init(key: "label", name: "Label")]
        existing.script = "crossbelt_meta_each my_extract"
        let previous = VersionedDefaultsDocument(version: 1, records: [existing])
        defaults.set(try JSONEncoder().encode(previous), forKey: keys)
        let visible = [FileMetadataField.captureDate.columnID, FileMetadataField.artist.columnID]
        defaults.set(visible, forKey: "fileColumns")
        defaults.set(visible.reversed().map { $0 }, forKey: "columnOrder")
        defaults.set([visible[0]: 190.0], forKey: "columnWidths")

        let store = MetadataSourceStore(defaults: defaults)
        #expect(store.sources.count == 3)
        #expect(store.sources.last == existing)
        let photo = try #require(store.sources.first { $0.mimeTypes == "image/*" })
        let audio = try #require(store.sources.first { $0.mimeTypes == "audio/*" })
        let captured = try #require(photo.fields.first { $0.key == "captureDate" })
        let artist = try #require(audio.fields.first { $0.key == "artist" })
        #expect(photo.columnID(for: captured) == visible[0])
        #expect(audio.columnID(for: artist) == visible[1])
        #expect(defaults.stringArray(forKey: "fileColumns") == visible)
        #expect(defaults.stringArray(forKey: "columnOrder") == Array(visible.reversed()))
        #expect(defaults.dictionary(forKey: "columnWidths")?[visible[0]] as? Double == 190)
        let saved = try #require(defaults.data(forKey: keys))
        #expect(try JSONDecoder().decode(VersionedDefaultsDocument<MetadataSourceDefinition>.self, from: saved).version == 3)
        #expect(MetadataSourceStore(defaults: defaults).sources == store.sources)

        let systems = FileSystems()
        let photoItem = try await systems.item(at: fixture("metadata-photo", "jpg"))
        let audioItem = try await systems.item(at: fixture("metadata-tagged", "mp3"))
        let photoValues = await systems.fileMetadata(for: [photoItem, audioItem], using: photo, helpers: "")
        let audioValues = await systems.fileMetadata(for: [photoItem, audioItem], using: audio, helpers: "")
        #expect(photoValues[photoItem.url]?["dimensions"]?.value == .dimensions(width: 24, height: 16))
        #expect(photoValues[audioItem.url] == nil)
        #expect(audioValues[audioItem.url]?["artist"]?.value == .text("Test artist"))
        #expect(audioValues[photoItem.url] == nil)

        store.delete(audio.id)
        #expect(!MetadataSourceStore(defaults: defaults).sources.contains { $0.id == audio.id })
    }

    @Test @MainActor func onlyUneditedMediaPresetsMigrateToDeclaredFields() throws {
        let suite = "CrossbeltTests.MetadataPresetMigration.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let originals = MetadataSourceStore(defaults: defaults).sources
        var photo = try #require(originals.first { $0.mimeTypes == "image/*" })
        let fields = photo.fields.map(\.key).joined(separator: ",")
        photo.script += " --fields \(fields)"
        var audio = try #require(originals.first { $0.mimeTypes == "audio/*" })
        audio.script += "\n# Custom edit"
        let v2 = VersionedDefaultsDocument(version: 2, records: [photo, audio])
        defaults.set(try JSONEncoder().encode(v2), forKey: "metadataSources.records")

        let migrated = MetadataSourceStore(defaults: defaults).sources
        let updatedPhoto = try #require(migrated.first { $0.id == photo.id })
        #expect(updatedPhoto.fields == photo.fields)
        #expect(updatedPhoto.script == "crossbelt_cli metadata --stdin")
        #expect(updatedPhoto.revision == photo.revision + 1)
        #expect(migrated.first { $0.id == audio.id } == audio)
    }

    @Test @MainActor func metadataSearchSharesTheColumnCacheAndRefreshesFileVersions() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appending(path: "first.txt")
        let second = root.appending(path: "second.txt")
        try Data("match 12\n".utf8).write(to: first)
        try Data("other 20\n".utf8).write(to: second)
        try Data("match 20\n".utf8).write(to: root.appending(path: "excluded.jpg"))
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: timestamp], ofItemAtPath: second.path)
        var source = MetadataSourceDefinition()
        source.name = "Metadata search fixture"
        source.extensions = "txt, jpg"
        source.fields = [.init(key: "label", name: "Label"), .init(key: "score", name: "Score", type: .integer),
                         .init(key: "date", name: "Date", type: .date)]
        source.script = #"""
        extract_search_fixture() {
            local label score
            print -r -- "${1:t}" >> "${1:h}/reads.log"
            IFS=' ' read -r label score < "$1"
            crossbelt_meta_set label "$label"
            crossbelt_meta_set score "$score"
            crossbelt_meta_set date 2026-03-14
        }
        crossbelt_meta_each extract_search_fixture
        """#
        let fields = MetadataSearchField.options(in: source)
        var conditions = fields.map { $0.condition(in: source) }
        conditions[0].text = "MATCH"
        conditions[1].comparison = .atLeast
        conditions[1].text = "10"
        conditions[2].text = "2026-03-14"
        let query = SavedSearch(folder: root.path, extensions: "txt", metadataConditions: conditions)
        let systems = FileSystems()
        let original = try await systems.item(at: first)
        let originalSecond = try await systems.item(at: second)
        let warmed = await systems.fileMetadata(for: [original], using: source, helpers: "")
        #expect(warmed[original.url]?["label"]?.display == "match")

        func search(refresh: Bool = false) async -> [String] {
            var matches: [String] = []
            for await batch in systems.search(query, in: root, showHidden: false,
                                              metadata: .init(sources: [source], helpers: "", refresh: refresh)) {
                #expect(batch.error == nil)
                matches.append(contentsOf: batch.items.map(\.name))
            }
            return matches
        }

        #expect(await search() == ["first.txt"])
        #expect(await search() == ["first.txt"])
        let log = root.appending(path: "reads.log")
        func reads() throws -> [Substring] { try String(contentsOf: log, encoding: .utf8).split(separator: "\n") }
        #expect(try reads() == ["first.txt", "second.txt"])

        try Data("other 12\n".utf8).write(to: first)
        try FileManager.default.setAttributes([.modificationDate: original.modified.addingTimeInterval(5)], ofItemAtPath: first.path)
        #expect(await search().isEmpty)
        #expect(try reads() == ["first.txt", "second.txt", "first.txt"])

        try Data("match 20\n".utf8).write(to: second)
        try FileManager.default.setAttributes([.modificationDate: originalSecond.modified], ofItemAtPath: second.path)
        let sameVersion = try await systems.item(at: second)
        #expect(sameVersion.modified == originalSecond.modified)
        #expect(sameVersion.created == originalSecond.created)
        #expect(sameVersion.size == originalSecond.size)
        #expect(await search().isEmpty)
        #expect(await search(refresh: true) == ["second.txt"])
        #expect(try reads().count == 5)

        let suite = "CrossbeltTests.LiveMetadataSearch.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MetadataSourceStore(defaults: defaults)
        store.save(source)
        let tools = ExternalToolStore(defaults: defaults)
        tools.scriptHelpers = ""
        let pane = PaneModel(url: root, fileSystems: systems, metadataSources: store, externalTools: tools, sortDefaults: defaults)
        try #require(try await waitForPane { !pane.isAwaitingFolder })
        pane.applySearch(query)
        try #require(try await waitForPane { !pane.searching })
        #expect(pane.visibleFiles().map(\.name) == ["second.txt"])
        let revision = pane.fileMetadataRevision

        try Data("other 20\n".utf8).write(to: second)
        try FileManager.default.setAttributes([.modificationDate: timestamp], ofItemAtPath: second.path)
        pane.reloadCurrentLocation()
        try #require(try await waitForPane { !pane.searching })
        #expect(pane.visibleFiles().isEmpty)
        #expect(pane.fileMetadataRevision == revision + 1)
    }

    @Test @MainActor func savedMetadataSearchOpensWithThePersistedFieldAndDimensions() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = root.appending(path: "Photo.jpg")
        try FileManager.default.copyItem(at: fixture("metadata-photo", "jpg"), to: photo)
        let suite = "CrossbeltTests.SavedMetadataSearch.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sources = MetadataSourceStore(defaults: defaults)
        let source = try #require(sources.sources.first { $0.mimeTypes == "image/*" })
        let width = try #require(MetadataSearchField.options(in: source).first { $0.part == .width })
        var condition = width.condition(in: source)
        condition.comparison = .atLeast
        condition.text = "24"
        let search = SavedSearch(name: "Wide photos", usesCurrentFolder: true, metadataConditions: [condition])
        let shortcuts = ShortcutPreferences(defaults: defaults)
        SavedSearchStore(defaults: defaults, shortcuts: shortcuts).save(search)
        let reopened = try #require(SavedSearchStore(defaults: defaults, shortcuts: shortcuts).item(search.id))
        #expect(reopened.metadataFilters == [condition])

        let pane = PaneModel(url: root, fileSystems: FileSystems(), metadataSources: sources,
                             externalTools: ExternalToolStore(defaults: defaults), sortDefaults: defaults)
        pane.showSaved(reopened)
        try #require(try await waitForPane { !pane.tagSearching })
        #expect(pane.savedSearchID == search.id)
        #expect(pane.visibleFiles().map(\.name) == ["Photo.jpg"])
        #expect(pane.searchError == nil)
    }

    @Test @MainActor func metadataSearchCombinesRangesAndSortsResultsWithoutVisibleMetadataColumns() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixtures = [
            ("a.jpg", "20 30 25 2026-03-16"),
            ("b.pdf", "12 30 20 2026-03-14"),
            ("wrong-type.txt", "15 30 25 2026-03-15"),
            ("too-wide.jpg", "15 41 25 2026-03-15"),
            ("too-short.jpg", "15 30 19 2026-03-15"),
            ("too-late.pdf", "15 30 25 2026-03-17"),
            ("low-score.pdf", "9 30 25 2026-03-15"),
            ("high-score.pdf", "21 30 25 2026-03-15"),
        ]
        for (name, data) in fixtures { try Data("\(data)\n".utf8).write(to: root.appending(path: name)) }

        var source = MetadataSourceDefinition()
        source.name = "Search range fixture"
        source.extensions = "jpg, pdf, txt"
        source.fields = [.init(key: "score", name: "Score", type: .integer),
                         .init(key: "dimensions", name: "Dimensions", type: .dimensions),
                         .init(key: "date", name: "Date", type: .date),
                         .init(key: "unused", name: "Unused")]
        source.script = #"""
        extract_range_fixture() {
            local score width height taken
            read -r score width height taken < "$1"
            crossbelt_meta_set score "$score"
            crossbelt_meta_set dimensions "${width}x${height}"
            crossbelt_meta_set date "$taken"
        }
        crossbelt_meta_each extract_range_fixture
        """#
        let fields = MetadataSearchField.options(in: source)
        let score = try #require(fields.first { $0.field.key == "score" })
        let date = try #require(fields.first { $0.field.key == "date" })
        let width = try #require(fields.first { $0.part == .width })
        let height = try #require(fields.first { $0.part == .height })
        let unused = try #require(fields.first { $0.field.key == "unused" })
        let clauses = score.conditions(in: source, bounds: .init(lower: "10", upper: "20"))
            + date.conditions(in: source, bounds: .init(lower: "2026-03-14", upper: "2026-03-16"))
            + width.conditions(in: source, bounds: .init(upper: "40"))
            + height.conditions(in: source, bounds: .init(lower: "20"))
        let groups = MetadataConditionGroup.group(clauses)
        #expect(groups.count == 3)
        let dimensions = try #require(groups.first { $0.id.fieldID == width.field.id })
        #expect(dimensions.bounds(for: .width).upper == "40")
        #expect(dimensions.bounds(for: .height).lower == "20")

        let suite = "CrossbeltTests.SearchRanges.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sources = MetadataSourceStore(defaults: defaults)
        sources.save(source)
        let sort = SearchSort(column: source.columnID(for: score.field), ascending: true)
        var query = SavedSearch(folder: root.path, groups: ["images", "pdf"], sort: sort,
                                metadataConditions: clauses + [unused.condition(in: source)])
        #expect(query.validMetadataFilters(features: .indexed, sources: sources.sources))
        #expect(query.using(.indexed).metadataFilters == clauses)
        let pane = PaneModel(url: root, fileSystems: FileSystems(), metadataSources: sources,
                             externalTools: ExternalToolStore(defaults: defaults), sortDefaults: defaults)
        pane.viewMode = 1
        for ascending in [true, false] {
            query.sort?.ascending = ascending
            pane.applySearch(query)
            try #require(try await waitForPane { !pane.searching })
            let request = try #require(pane.metadataSortRequest)
            await pane.readMetadataSort(request)
            #expect(pane.visibleFiles().map(\.name) == (ascending ? ["b.pdf", "a.jpg"] : ["a.jpg", "b.pdf"]))
        }
    }

    @Test func metadataPresenceChecksDistinguishEmptyCollectionsFromFalseAndZero() throws {
        var source = MetadataSourceDefinition()
        source.fields = [.init(key: "value", name: "Value", type: .json)]
        let field = try #require(MetadataSearchField.options(in: source).first)
        let filled = try #require(MetadataFieldPredicate(field.presenceCondition(in: source, comparison: .filled), source: source))
        let empty = try #require(MetadataFieldPredicate(field.presenceCondition(in: source, comparison: .empty), source: source))
        let emptyValues: [MetadataValue] = [.null, .text(" \n"), .list([]), .object([:])]
        let filledValues: [MetadataValue] = [.integer(0), .boolean(false), .text("0"), .list([.integer(0)])]
        #expect(empty.matches([:]))
        #expect(!filled.matches([:]))
        for value in emptyValues {
            let fields = ["value": FileMetadataValue("", value: value)]
            #expect(empty.matches(fields))
            #expect(!filled.matches(fields))
        }
        for value in filledValues {
            let fields = ["value": FileMetadataValue("", value: value)]
            #expect(filled.matches(fields))
            #expect(!empty.matches(fields))
        }
    }

    @Test @MainActor func metadataPresenceSearchPersistsAndDistinguishesReadFailures() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["filled.txt", "blank.txt", "missing.txt", "failed.txt", "unsupported.pdf"] {
            try Data().write(to: root.appending(path: name))
        }
        var source = MetadataSourceDefinition()
        source.name = "Presence fixture"
        source.extensions = "txt"
        source.fields = [.init(key: "camera", name: "Camera")]
        source.script = #"""
        read_camera() {
            case "${1:t}" in
                filled.txt) crossbelt_meta_set camera IXUS ;;
                blank.txt) crossbelt_meta_set camera '   ' ;;
                failed.txt) return 7 ;;
            esac
            return 0
        }
        crossbelt_meta_each read_camera
        """#
        let suite = "CrossbeltTests.SearchPresence.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sources = MetadataSourceStore(defaults: defaults)
        sources.save(source)
        let field = try #require(MetadataSearchField.options(in: source).first)
        let pane = PaneModel(url: root, fileSystems: FileSystems(), metadataSources: sources,
                             externalTools: ExternalToolStore(defaults: defaults), sortDefaults: defaults)
        let hasCamera = field.presenceCondition(in: source, comparison: .filled)
        let query = SavedSearch(folder: root.path, metadataConditions: [hasCamera])
        #expect(query.using(.indexed).activeMetadataFilters == [hasCamera])
        pane.applySearch(query)
        try #require(await waitForPane { !pane.searching })
        #expect(pane.visibleFiles().map(\.name) == ["filled.txt"])

        let noCamera = field.presenceCondition(in: source, comparison: .empty)
        let saved = SavedSearch(name: "No camera", folder: root.path, metadataConditions: [noCamera])
        let shortcuts = ShortcutPreferences(defaults: defaults)
        SavedSearchStore(defaults: defaults, shortcuts: shortcuts).save(saved)
        let reopened = try #require(SavedSearchStore(defaults: defaults, shortcuts: shortcuts).item(saved.id))
        #expect(reopened.activeMetadataFilters == [noCamera])
        pane.showSaved(reopened)
        try #require(await waitForPane { !pane.tagSearching })
        #expect(pane.visibleFiles().map(\.name).sorted() == ["blank.txt", "missing.txt"])
        #expect(pane.searchError == nil)
    }

    private func cliRecords(_ output: String) throws -> [[String: Any]] {
        try output.split(separator: "\n").map {
            try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    private func sampleItem(_ name: String) -> FileItem {
        let url = FileManager.default.temporaryDirectory.appending(path: name)
        return FileItem(reference: FileReference(url), isDirectory: false)
    }

    private func fixture(_ name: String, _ fileExtension: String) throws -> URL {
        try #require(Bundle(for: MediaFixtureBundle.self).url(forResource: name, withExtension: fileExtension))
    }
}
