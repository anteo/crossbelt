import Foundation
import Testing
@testable import Crossbelt

@Test @MainActor func duplicateSearchGroupsCopiesAndKeepsOne() async throws {
    let fm = FileManager.default
    let fixture = fm.temporaryDirectory.appending(path: UUID().uuidString)
    let root = fixture.appending(path: "Project")
    let archive = root.appending(path: "Archive")
    let drafts = root.appending(path: "Drafts")
    try fm.createDirectory(at: archive, withIntermediateDirectories: true)
    try fm.createDirectory(at: drafts, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: fixture) }
    let documents: [(URL, Int, UInt8)] = [
        (root.appending(path: "Design brief.pdf"), 2_500_000, 1),
        (archive.appending(path: "Design brief (copy).pdf"), 2_500_000, 1),
        (drafts.appending(path: "Design brief final.pdf"), 2_500_000, 1),
        (root.appending(path: "Brand guidelines.pdf"), 900_000, 2),
        (archive.appending(path: "Brand guidelines.pdf"), 900_000, 2),
        (drafts.appending(path: "Other.pdf"), 900_000, 3),
    ]
    for (url, size, byte) in documents {
        try Data(repeating: byte, count: size).write(to: url)
    }

    let app = AppModel()
    let search = DuplicateSearch(pane: app.active, root: root)
    await search.load(scope: search.scope)
    #expect(search.groups.map { $0.files.count } == [3, 2])
    let three = try #require(search.groups.first)
    let two = try #require(search.groups.last)
    search.mark(three.files[0], in: three)
    search.mark(three.files[1], in: three)
    #expect(Set(search.marked) == [three.files[0].id, three.files[1].id])
    search.mark(three.files[2], in: three)
    #expect(Set(search.marked) == [three.files[0].id, three.files[2].id])
    search.mark(two.files[0], in: two)
    search.mark(two.files[1], in: two)
    #expect(Set(search.marked) == [three.files[0].id, three.files[2].id, two.files[1].id])
    #expect(search.markedSize == 5_900_000)
    try #require(search.marked.count == 3)
    let shallow = try await FolderAnalysis.duplicates(in: root, scope: FolderScanScope(includesSubfolders: false))
    #expect(shallow.isEmpty)
}
