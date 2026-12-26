import AppKit
import Foundation
import Testing
@testable import Crossbelt

@Test @MainActor func likeFinderMovesOnlyWhenAllFilesShareTheDestinationVolume() {
    let source = URL(filePath: "/source/file.txt")
    let otherSource = URL(filePath: "/Volumes/other/file.txt")
    let target = URL(filePath: "/destination")
    let remote = URL(string: "sftp://example.test/destination/")!
    let volumes: [URL: NSString] = [source: "local", target: "local", otherSource: "other"]

    func operation(_ urls: [URL], into destination: URL = target) -> NSDragOperation {
        FilePaneDragAction.likeFinder.operation(
            allowed: [.copy, .move], modifiers: [],
            sameVolume: FilePaneDragAction.shareVolume(urls, with: destination) { volumes[$0] }
        )
    }

    #expect(operation([source]) == .move)
    #expect(operation([otherSource]) == .copy)
    #expect(operation([source, otherSource]) == .copy)
    #expect(operation([remote, source]) == .copy)
    #expect(operation([source], into: remote) == .copy)
    #expect(operation([]) == .copy)
}

@Test @MainActor func likeFinderHonorsModifiersAndCopyOnlySources() {
    let action = FilePaneDragAction.likeFinder
    let allowed: NSDragOperation = [.copy, .move]
    #expect(action.operation(allowed: allowed, modifiers: [.command], sameVolume: false) == .move)
    #expect(action.operation(allowed: allowed, modifiers: [.option], sameVolume: true) == .copy)
    #expect(action.operation(allowed: allowed, modifiers: [.option, .command], sameVolume: true) == .copy)
    #expect(action.operation(allowed: [.copy], modifiers: [], sameVolume: true) == .copy)
    #expect(action.operation(allowed: [.copy], modifiers: [.command], sameVolume: true) == .copy)
}

@Test @MainActor func copyAndMovePresetsKeepTheirModifierBehavior() {
    let allowed: NSDragOperation = [.copy, .move]
    #expect(FilePaneDragAction.copy.operation(allowed: allowed, modifiers: [], sameVolume: true) == .copy)
    #expect(FilePaneDragAction.copy.operation(allowed: allowed, modifiers: [.command], sameVolume: true) == .move)
    #expect(FilePaneDragAction.move.operation(allowed: allowed, modifiers: [], sameVolume: false) == .move)
    #expect(FilePaneDragAction.move.operation(allowed: allowed, modifiers: [.command], sameVolume: false) == .copy)
    #expect(FilePaneDragAction.move.operation(allowed: allowed, modifiers: [.option], sameVolume: false) == .copy)
}

@Test @MainActor func likeFinderRecognizesFilesInDifferentFoldersOnTheSameNativeVolume() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appending(path: "file.txt")
    let target = root.appending(path: "Destination", directoryHint: .isDirectory)
    try Data().write(to: source)
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
    #expect(FilePaneDragAction.shareVolume([source], with: target, volumeAt: FileTools.volumeIdentifier(at:)))
}
