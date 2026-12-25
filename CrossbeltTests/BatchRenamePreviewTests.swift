import Foundation
import Testing
@testable import Crossbelt

@Test @MainActor func batchRenameDraftRestoresRuleOrderAndParameters() throws {
    let suite = "BatchRenameTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = BatchRenameTemplateStore(defaults: defaults)
    #expect(store.draft.rules.map(\.operation) == [.replace])

    let rules = [
        BatchRenameRule(operation: .date, target: .entireName, position: .beginning, dateSource: .created,
                        dateFormat: .custom, customDateFormat: "yyyy_MM", datePrefix: "[", dateSuffix: "]"),
        BatchRenameRule(operation: .replaceRegex, target: .extensionWithDot, find: #"\.(.*)"#,
                        text: "$1", caseSensitive: false),
        BatchRenameRule(operation: .number, start: "8", step: "-2", digits: "3")
    ]
    store.remember(.init(rules: rules))
    let reopened = BatchRenameTemplateStore(defaults: defaults)
    #expect(reopened.draft.rules == rules)

    reopened.remember(.init(rules: []))
    #expect(BatchRenameTemplateStore(defaults: defaults).draft.rules.isEmpty)
}

@Test @MainActor func batchRenameTemplateStaysIndependentOfEditsUntilUpdated() async throws {
    let suite = "BatchRenameTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    let store = BatchRenameTemplateStore(defaults: defaults)
    let rule = BatchRenameRule(operation: .add, position: .beginning, text: "photo-")
    let template = try #require(store.addTemplate(named: "  Photos  ", rules: [rule]))
    #expect(template.name == "Photos")
    #expect(store.addTemplate(named: "photos", rules: [rule]) == nil)
    #expect(store.addTemplate(named: "  ", rules: [rule]) == nil)

    var changedRule = rule
    changedRule.text = "draft-"
    store.remember(.init(rules: [changedRule], templateID: template.id))
    let reopened = BatchRenameTemplateStore(defaults: defaults)
    #expect(reopened.draft == .init(rules: [changedRule], templateID: template.id))
    let saved = try #require(reopened.templates.first)
    #expect(saved.rules == [rule])

    let url = root.appending(path: "new-selection.jpg")
    try Data().write(to: url)
    let preview = try await BatchRenamePreview.load(urls: [url], nativeURLs: [url])
    #expect(try await preview.rows(for: saved.rules).map(\.name) == ["photo-new-selection.jpg"])

    reopened.updateTemplate(saved.id, rules: reopened.draft.rules)
    let updated = BatchRenameTemplateStore(defaults: defaults)
    #expect(updated.templates.first?.rules == [changedRule])
    updated.deleteTemplate(saved.id)
    let afterDeletion = BatchRenameTemplateStore(defaults: defaults)
    #expect(afterDeletion.templates.isEmpty)
    #expect(afterDeletion.draft == .init(rules: [changedRule]))
}

@Test @MainActor func batchRenameMigratesLegacyMetadataRulesInDraftAndTemplates() throws {
    let suite = "BatchRenameTests.LegacyMetadata.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let sources = MetadataSourceStore(defaults: defaults)
    let photo = try #require(sources.sources.first { $0.mimeTypes == "image/*" })
    let audio = try #require(sources.sources.first { $0.mimeTypes == "audio/*" })
    let date = try #require(photo.fields.first { $0.key == "captureDate" })
    let artist = try #require(audio.fields.first { $0.key == "artist" })
    let dateRule = BatchRenameRule(operation: .metadata, position: .beginning, dateSuffix: "_")
    let artistRule = BatchRenameRule(operation: .metadata, datePrefix: "_")
    let templateID = UUID()
    let encoder = JSONEncoder()
    let oldDraft = BatchRenameTemplateStore.Draft(rules: [dateRule], templateID: templateID)
    defaults.set(try encoder.encode(oldDraft), forKey: "batchRename.lastDraft")

    let saved = BatchRenameTemplateStore.Template(id: templateID, name: "Artist", rules: [artistRule])
    let raw = try JSONSerialization.jsonObject(with: encoder.encode([saved]))
    var templates = try #require(raw as? [[String: Any]])
    var rules = try #require(templates[0]["rules"] as? [[String: Any]])
    rules[0]["contentField"] = "Artist"
    templates[0]["rules"] = rules
    defaults.set(try JSONSerialization.data(withJSONObject: templates), forKey: "batchRename.templates")

    let migrated = BatchRenameTemplateStore(defaults: defaults, metadataSources: sources)
    var expectedDate = dateRule
    expectedDate.metadataField = .init(sourceID: photo.id, fieldID: date.id)
    var expectedArtist = artistRule
    expectedArtist.metadataField = .init(sourceID: audio.id, fieldID: artist.id)
    #expect(migrated.draft == .init(rules: [expectedDate], templateID: templateID))
    #expect(migrated.templates.first?.id == templateID)
    #expect(migrated.templates.first?.name == "Artist")
    #expect(migrated.templates.first?.rules == [expectedArtist])

    sources.delete(photo.id)
    let reopened = BatchRenameTemplateStore(defaults: defaults, metadataSources: sources)
    #expect(reopened.draft == migrated.draft)
    reopened.remember(.init(rules: [dateRule]))
    #expect(BatchRenameTemplateStore(defaults: defaults, metadataSources: sources).draft.rules == [dateRule])
}

@Test func batchRenameReadsCustomMetadataInBatchesAndReusesTheSourceCache() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let urls = ["warm.txt", "cold.txt", "plain.txt"].map { root.appending(path: $0) }
    for url in urls { try Data().write(to: url) }
    let systems = FileSystems()
    let project = MetadataSourceDefinition.Field(key: "project", name: "Project")
    let take = MetadataSourceDefinition.Field(key: "take", name: "Take", type: .integer)
    var source = MetadataSourceDefinition()
    source.name = "Production tags"
    source.extensions = "txt"
    source.fields = [project, take]
    source.script = #"""
    read_project() {
        print -r -- "$$:${1:t}" >> "${1:h}/reads.log"
        [[ "${1:t}" != "plain.txt" ]] || return 0
        crossbelt_meta_set project "$(project_name)"
        crossbelt_meta_set take 7
    }
    crossbelt_meta_each read_project
    """#
    let helpers = "project_name() { print -r -- Studio; }"
    let item = try await systems.item(at: urls[0])
    let warm = await systems.fileMetadata(for: [item], using: source, helpers: helpers)
    #expect(warm[item.url]?["project"]?.display == "Studio")

    let rules = [
        BatchRenameRule(operation: .metadata, position: .beginning, dateSuffix: "_",
                        metadataField: .init(sourceID: source.id, fieldID: project.id)),
        BatchRenameRule(operation: .metadata, datePrefix: "-",
                        metadataField: .init(sourceID: source.id, fieldID: take.id)),
        BatchRenameRule(operation: .add, text: "-final"),
    ]
    let preview = try await BatchRenamePreview.load(urls: urls, nativeURLs: urls, using: systems)
    let request = BatchRenamePreview.Request(rules: rules, metadataSources: [source], scriptHelpers: helpers)
    for _ in 0..<2 {
        let result = try await request.evaluate(in: preview)
        #expect(result.rows.map(\.name) == ["Studio_warm-7-final.txt", "Studio_cold-7-final.txt", "plain-final.txt"])
        #expect(result.conflictCount == 0)
    }
    let reads = try String(contentsOf: root.appending(path: "reads.log"), encoding: .utf8).split(separator: "\n")
    #expect(reads.map { $0.split(separator: ":").last } == ["warm.txt", "cold.txt", "plain.txt"])
    #expect(Set(reads.dropFirst().map { $0.split(separator: ":").first }).count == 1)
}

@Test func batchRenamePreviewAppliesRulesInOrderAndNumbersInPreviewOrder() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let urls = ["photo A.JPG", "photo B.JPG"].map { root.appending(path: $0) }
    for url in urls { try Data().write(to: url) }
    let preview = try await BatchRenamePreview.load(urls: urls, nativeURLs: urls)
    let add = BatchRenameRule(operation: .add, position: .beginning, text: "RAW ")
    let replace = BatchRenameRule(operation: .replace, find: "RAW photo", text: "Studio")
    let lowerExtension = BatchRenameRule(operation: .changeCase, target: .fileExtension)
    let number = BatchRenameRule(operation: .number, start: "3", step: "2", digits: "3")

    let first = try await preview.rows(for: [add, replace, lowerExtension, number])
    let second = try await preview.rows(for: [replace, add, lowerExtension, number])
    #expect(first.map(\.name) == ["Studio A 003.jpg", "Studio B 005.jpg"])
    #expect(second.map(\.name) == ["RAW photo A 003.jpg", "RAW photo B 005.jpg"])
    #expect(first.allSatisfy { $0.problem == nil })
}

@Test func batchRenameRegexUsesCaptureGroupsInRuleOrder() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let urls = ["IMG_0042_Море🌊.JPG", "img_0007_Лес🌲.JPG"].map { root.appending(path: $0) }
    for url in urls { try Data().write(to: url) }
    let preview = try await BatchRenamePreview.load(urls: urls, nativeURLs: urls)
    let regex = BatchRenameRule(operation: .replaceRegex, find: #"^IMG_0*([0-9]+)_(.+)$"#,
                                text: "$2 $1", caseSensitive: false)
    let add = BatchRenameRule(operation: .add, position: .beginning, text: "Photo ")
    let lowerExtension = BatchRenameRule(operation: .changeCase, target: .fileExtension)

    let renamed = try await preview.rows(for: [regex, add, lowerExtension])
    let reordered = try await preview.rows(for: [add, regex, lowerExtension])
    #expect(renamed.map(\.name) == ["Photo Море🌊 42.jpg", "Photo Лес🌲 7.jpg"])
    #expect(reordered.map(\.name) == ["Photo IMG_0042_Море🌊.jpg", "Photo img_0007_Лес🌲.jpg"])
    #expect(renamed.allSatisfy { $0.problem == nil })
}

@Test func batchRenameInvalidRegexIdentifiesTheRuleAndBlocksPreviewUntilFixed() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appending(path: "notes.txt")
    try Data().write(to: url)
    let preview = try await BatchRenamePreview.load(urls: [url], nativeURLs: [url])
    let add = BatchRenameRule(operation: .add, position: .beginning, text: "draft-")
    let regex = BatchRenameRule(operation: .replaceRegex, find: "(", text: "final-")

    let error = await #expect(throws: BatchRenameRule.InvalidPattern.self) {
        try await preview.rows(for: [add, regex])
    }
    #expect(error?.ruleID == regex.id)

    var repairedRegex = regex
    repairedRegex.find = "^draft-"
    let repaired = try await preview.rows(for: [add, repairedRegex])
    #expect(repaired.map(\.name) == ["final-notes.txt"])
    #expect(repaired.first?.problem == nil)
}

@Test func batchRenamePreviewFlagsOccupiedDuplicateAndInvalidNames() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let urls = ["alpha.txt", "beta.txt"].map { root.appending(path: $0) }
    for url in urls + [root.appending(path: "occupied.txt")] { try Data().write(to: url) }
    let preview = try await BatchRenamePreview.load(urls: urls, nativeURLs: urls)
    let occupied = try await preview.rows(for: [BatchRenameRule(find: "alpha", text: "occupied")])
    #expect(occupied[0].problem != nil)
    #expect(occupied[1].problem == nil)

    let duplicate = try await preview.rows(for: [BatchRenameRule(find: "alpha", text: "beta")])
    #expect(duplicate.allSatisfy { $0.problem != nil })

    let invalid = try await preview.rows(for: [BatchRenameRule(find: "alpha", text: "../outside")])
    #expect(invalid[0].problem != nil)
    #expect(invalid[1].problem == nil)
}

@Test func batchRenamePreviewUsesFileMetadataAndKeepsDottedFoldersIntact() async throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let folder = root.appending(path: "assets.v1", directoryHint: .isDirectory)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    let file = root.appending(path: "notes.txt")
    try Data().write(to: file)
    let date = try #require(Calendar.current.date(from: DateComponents(year: 2020, month: 11, day: 27, hour: 12)))
    try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    let urls = [folder, file]
    let preview = try await BatchRenamePreview.load(urls: urls, nativeURLs: urls)
    let results = try await preview.rows(for: [BatchRenameRule(operation: .add, text: "-final")])
    #expect(results.map(\.name) == ["assets.v1-final", "notes-final.txt"])

    let dated = try await preview.rows(for: [BatchRenameRule(operation: .date, position: .beginning)])
    #expect(dated[1].name == "2020-11-27notes.txt")

    let replacedDot = try await preview.rows(for: [BatchRenameRule(target: .extensionWithDot, find: ".", text: "-")])
    #expect(replacedDot.map(\.name) == ["assets.v1", "notes-txt"])

    let removedExtension = try await preview.rows(for: [BatchRenameRule(target: .extensionWithDot, find: ".txt")])
    #expect(removedExtension.map(\.name) == ["assets.v1", "notes"])
}

@Test func batchRenameDateFormatsUseEitherPositionAndWorkInAChain() async throws {
    let root = try temporaryDirectory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let file = root.appending(path: "notes.TXT")
    try Data().write(to: file)
    let calendar = Calendar(identifier: .gregorian)
    let created = try #require(calendar.date(from: DateComponents(year: 2020, month: 11, day: 27, hour: 10)))
    let modified = try #require(calendar.date(from: DateComponents(year: 2020, month: 12, day: 1, hour: 14, minute: 5)))
    try fm.setAttributes([.creationDate: created, .modificationDate: modified], ofItemAtPath: file.path)
    let preview = try await BatchRenamePreview.load(urls: [file], nativeURLs: [file])
    let before = BatchRenameRule(operation: .date, position: .beginning, dateSource: .created, dateFormat: .dayMonthYear,
                                 datePrefix: "[", dateSuffix: "] ")
    let after = BatchRenameRule(operation: .date, dateFormat: .custom, customDateFormat: "yyyyMMdd_'at'_HH-mm",
                                datePrefix: " (", dateSuffix: ")")
    let lowerExtension = BatchRenameRule(operation: .changeCase, target: .fileExtension)

    let result = try await preview.rows(for: [before, after, lowerExtension])
    #expect(result.first?.name == "[27.11.2020] notes (20201201_at_14-05).txt")
    #expect(result.first?.problem == nil)
}

@Test func batchRenameDateRejectsAnEmptyFormatAndAnInvalidResultingName() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "notes.txt")
    try Data().write(to: file)
    let preview = try await BatchRenamePreview.load(urls: [file], nativeURLs: [file])
    let empty = BatchRenameRule(operation: .date, dateFormat: .custom, customDateFormat: "   ")

    let error = await #expect(throws: BatchRenameRule.InvalidPattern.self) {
        try await preview.rows(for: [empty])
    }
    #expect(error?.ruleID == empty.id)

    let slashes = BatchRenameRule(operation: .date, dateFormat: .custom, customDateFormat: "yyyy/MM/dd")
    let invalidName = try await preview.rows(for: [slashes])
    #expect(invalidName.first?.problem != nil)
}

@Test func batchRenamePreviewAllowsANameVacatedByTheSameBatch() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let first = root.appending(path: "a.txt")
    let second = root.appending(path: "aa.txt")
    let third = root.appending(path: "aaa.txt")
    try Data([1]).write(to: first)
    try Data([2]).write(to: second)
    let urls = [first, second]
    let preview = try await BatchRenamePreview.load(urls: urls, nativeURLs: urls)
    let rows = try await preview.rows(for: [BatchRenameRule(operation: .add, position: .beginning, text: "a")])
    #expect(rows.allSatisfy { $0.problem == nil })

    let plan = try BatchRenamePlan(rows.map { ($0.url, $0.name) })
    try #require(plan.perform() == nil)
    #expect(try Data(contentsOf: second) == Data([1]))
    #expect(try Data(contentsOf: third) == Data([2]))
    try #require(plan.perform(undo: true) == nil)
    #expect(try Data(contentsOf: first) == Data([1]))
    #expect(try Data(contentsOf: second) == Data([2]))
}

@Test func batchRenameRapidTypingCancelsPendingRequestsAndWaitsForFinalInput() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "notes.txt")
    try Data().write(to: file)
    let preview = try await BatchRenamePreview.load(urls: [file], nativeURLs: [file])
    let clock = ContinuousClock()
    var previous = BatchRenameRule(find: "", text: "")
    var requests: [Task<BatchRenamePreview.Result, any Error>] = []
    let startedAt = clock.now

    for (find, replacement) in [("n", "d"), ("no", "dr"), ("not", "dra"), ("notes", "draft")] {
        requests.last?.cancel()
        var updated = previous
        updated.find = find
        updated.text = replacement
        let request = BatchRenamePreview.Request(rules: [updated], waitsForTyping: updated.isTextEdit(of: previous))
        #expect(request.waitsForTyping)
        requests.append(Task { try await request.evaluate(in: preview) })
        previous = updated
    }

    for obsolete in requests.dropLast() {
        await #expect(throws: CancellationError.self) { try await obsolete.value }
    }
    let latest = try #require(requests.last)
    let result = try await latest.value
    #expect(startedAt.duration(to: clock.now) >= .milliseconds(200))
    #expect(result.rows.map(\.name) == ["draft.txt"])
    var changedOption = previous
    changedOption.caseSensitive.toggle()
    #expect(!changedOption.isTextEdit(of: previous))
}

@Test func batchRenameLargePreviewCancelsCalculationAndCountsChangesAndConflicts() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let photos = (0..<5_000).map { root.appending(path: "photo-\($0).jpg") }
    let unchanged = [root.appending(path: "archive-1.jpg")]
        + (1..<5_000).map { root.appending(path: "note-\($0).txt") }
    let urls = photos + unchanged
    for url in urls { try Data().write(to: url) }
    try Data().write(to: root.appending(path: "archive-0.jpg"))
    let preview = try await BatchRenamePreview.load(urls: urls, nativeURLs: urls)

    let slow = BatchRenamePreview.Request(rules: (0..<100).map {
        BatchRenameRule(find: "photo", text: "photo\($0)")
    })
    let (started, notification) = AsyncStream.makeStream(of: Void.self)
    let obsolete = Task {
        notification.yield()
        notification.finish()
        return try await slow.evaluate(in: preview)
    }
    var signals = started.makeAsyncIterator()
    _ = await signals.next()
    try await Task.sleep(for: .milliseconds(15))
    obsolete.cancel()
    await #expect(throws: CancellationError.self) { try await obsolete.value }

    let latest = BatchRenamePreview.Request(rules: [BatchRenameRule(find: "photo-", text: "archive-")])
    let result = try await latest.evaluate(in: preview)
    #expect(result.rows.count == 10_000)
    #expect(result.changedCount == 5_000)
    #expect(result.conflictCount == 3)
    #expect(result.changedOrConflictingRows.count == 5_001)
    #expect(result.changedOrConflictingRows.last?.name == "archive-1.jpg")
    #expect(result.changedOrConflictingRows.last?.problem != nil)
}

@Test func batchRenamePreviewSizesLongNamesAndPreservesManualWidthsAfterRecalculation() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "notes.txt")
    let suffix = String(repeating: "W", count: 48)
    try Data().write(to: file)
    try Data().write(to: root.appending(path: "notes\(suffix).txt"))
    let preview = try await BatchRenamePreview.load(urls: [file], nativeURLs: [file])

    let original = try await BatchRenamePreview.Request(rules: []).evaluate(in: preview)
    let add = BatchRenameRule(operation: .add, text: suffix)
    let renamed = try await BatchRenamePreview.Request(rules: [add]).evaluate(in: preview)
    let viewport: CGFloat = 500
    let automatic = BatchRenamePreviewColumn.widths(measured: renamed.columnWidths, manual: [:], available: viewport)
    #expect(automatic.values.reduce(0, +) > viewport)
    #expect(automatic[.proposed, default: 0] > original.columnWidths[.proposed, default: 0])
    #expect(renamed.conflictCount == 1)
    #expect(automatic[.conflict] == BatchRenamePreviewColumn.conflict.minimumWidth)

    let manual: [BatchRenamePreviewColumn: CGFloat] = [.proposed: 225]
    for result in [original, renamed] {
        let widths = BatchRenamePreviewColumn.widths(measured: result.columnWidths, manual: manual, available: viewport)
        #expect(widths[.proposed] == manual[.proposed])
    }
}
