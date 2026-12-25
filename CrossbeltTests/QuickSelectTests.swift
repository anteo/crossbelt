import Foundation
import Testing
@testable import Crossbelt

struct QuickSelectTests {
    private let files = ["GAMES01.TRD", "MUSIC01.trd", "GAMES10.png", "README"].map {
        FileItem(reference: FileReference(URL(filePath: "/sample/\($0)")), isDirectory: false)
    }

    @Test func matchesLiteralTextAndWholeNameMasksRegardlessOfCase() {
        #expect(QuickSelection.matches(" tr ", in: files).map(\.name) == ["GAMES01.TRD", "MUSIC01.trd"])
        #expect(QuickSelection.matches("games??.TRD", in: files).map(\.name) == ["GAMES01.TRD"])
        #expect(QuickSelection.matches("*.trd", in: files).map(\.name) == ["GAMES01.TRD", "MUSIC01.trd"])
        #expect(QuickSelection.matches("games?.trd", in: files).isEmpty)
        #expect(QuickSelection.matches("  ", in: files).isEmpty)
    }

    @Test func appliesMatchesToTheExistingSelection() {
        let matches = Set(files.prefix(2).map(\.url))
        let selected = Set([files[0].url, files[2].url])
        #expect(QuickSelection.replace.apply(matches, to: selected) == matches)
        #expect(QuickSelection.add.apply(matches, to: selected) == Set(files.prefix(3).map(\.url)))
        #expect(QuickSelection.remove.apply(matches, to: selected) == [files[2].url])
        #expect(QuickSelection.invert.apply(matches, to: selected) == [files[1].url, files[2].url])
    }
}
