import Foundation
import Testing
@testable import Filetor

@Test func externalScriptKeepsFileArgumentsIntactAndRunsEachBatch() {
    let literal = "a file with spaces, an apostrophe ' and a variable $example"
    let script = ExternalScript(directory: FileManager.default.temporaryDirectory,
                                body: #"printf '%s\n' "$@"; [[ "$1" != "fail" ]]"#,
                                arguments: [[.value(literal), .value("another")], [.value("fail")], [.value("last")]])
    let output = script.run()
    #expect(output.failed)
    #expect(output.text.hasPrefix(literal + "\nanother\nfail\nlast\n"))
}

@Test func externalScriptPassesFileListsAsSingleArgumentsAndCleansUp() throws {
    let directory = FileManager.default.temporaryDirectory
    let source = [directory.appending(path: "a file with spaces"), directory.appending(path: "файл.txt")]
    let target = [directory.appending(path: "other pane's file")]
    let script = ExternalScript(directory: directory,
                                body: #"printf '%s\n' "$#" "$1" "$2"; cat "$1" "$2"; exit 7"#,
                                arguments: [[.fileList(source), .fileList(target)]])
    let output = script.run()
    let lines = output.text.components(separatedBy: "\n")
    try #require(lines.count >= 6)
    #expect(output.failed)
    #expect(lines[0] == "2")
    #expect(Array(lines[3..<6]) == (source + target).map(\.path))
    for path in lines[1...2] {
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}

@Test @MainActor func editUsesTheSavedToolForTheSelectedExtension() throws {
    let suite = "ExternalToolTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ExternalToolStore(defaults: defaults)
    let app = AppModel()
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "notes.MD")
    try Data().write(to: file)
    let application = URL(fileURLWithPath: "/Applications/Zed.app")
    let fallback = ExternalTool(name: "General editor", application: application, useForEdit: true)
    let markdown = ExternalTool(name: "Markdown editor", application: application, extensions: ".md, txt", useForEdit: true)
    store.save(fallback)
    store.save(markdown)

    let context = CommandContext(app: app, selection: [FileItem(url: file)])
    #expect(ExternalToolStore(defaults: defaults).editor(in: context)?.id == markdown.id)
}
