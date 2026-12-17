import AppKit
import QuickLookUI
import SwiftUI

enum PaneCommandRequirement {
    case none, fileDirectory, fileSelection, twoFileDirectories, transferSelection

    func allows(_ app: AppModel) -> Bool {
        switch self {
        case .none: true
        case .fileDirectory: app.active.fileDirectory != nil
        case .fileSelection: !app.activeFileSelection.isEmpty
        case .twoFileDirectories: app.filePaneDirectories != nil
        case .transferSelection: app.filePaneDirectories != nil && !app.activeFileSelection.isEmpty
        }
    }
}

/// The context a file presentation must supply. The commands themselves are shared.
@MainActor protocol FilePaneCommandTarget {
    var app: AppModel { get }
    var pane: PaneModel { get }
    func setFileSelection(_ urls: Set<URL>)
}

@MainActor
final class FilePaneCommands: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    enum Action {
        case selectAll, copy, paste, open, rename, preview
    }

    var target: (() -> (any FilePaneCommandTarget)?)?
    weak var responder: NSView?

    private var selectedFiles: [FileItem] {
        target?()?.pane.selectedFiles() ?? []
    }

    func registerPreview(for pane: PaneModel) {
        guard target?()?.pane === pane else { return }
        pane.previewCommands = self
    }

    func previewFromToolbar(in pane: PaneModel) {
        guard responder?.window != nil, target?()?.pane === pane else { return }
        perform(.preview, focusPreviewResponder: true)
    }

    @discardableResult
    func perform(_ action: Action, focusPreviewResponder: Bool = false) -> Bool {
        guard let target = target?(), let drop = FilePaneDrop(app: target.app, pane: target.pane),
              target.app.canFocusContent(of: target.pane) else { return false }
        switch action {
        case .selectAll:
            target.setFileSelection(Set(target.pane.visibleFiles(ordered: false).map(\.url)))
        case .copy:
            writeSelection(to: .general)
        case .paste:
            drop.receive(from: .general, move: false)
        case .open:
            target.pane.open(Set(selectedFiles.map(\.url)))
        case .rename:
            target.app.beginRename(Set(selectedFiles.map(\.url)), in: target.pane)
        case .preview:
            togglePreview(target.app, focusResponder: focusPreviewResponder)
        }
        return true
    }

    func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers == .command {
            if PaneNavigationKey(event) == .down { return perform(.open) }
            let character = event.charactersIgnoringModifiers?.lowercased() ?? ""
            switch character {
            case "a": return perform(.selectAll)
            case "c": return perform(.copy)
            case "v": return perform(.paste)
            default: break
            }
            // Preserve the usual shortcuts with non-Latin layouts without stealing remapped Latin keys.
            guard character.unicodeScalars.contains(where: { !$0.isASCII }) else { return false }
            switch event.keyCode {
            case 0: return perform(.selectAll)
            case 8: return perform(.copy)
            case 9: return perform(.paste)
            default: return false
            }
        }
        guard modifiers.isEmpty else { return false }
        if PaneNavigationKey(event) == .enter { return perform(.rename) }
        if event.keyCode == 49 { return perform(.preview) }
        return false
    }

    func canSendSelection(as type: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Bool {
        guard returnType == nil, let type,
              [.fileURL, .URL, .string, NSPasteboard.PasteboardType("NSFilenamesPboardType")].contains(type) else { return false }
        return !selectedFiles.isEmpty
    }

    @discardableResult
    func writeSelection(to pasteboard: NSPasteboard) -> Bool {
        let urls = selectedFiles.map(\.url)
        guard !urls.isEmpty else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects(urls.map { $0 as NSURL })
    }

    var canPreview: Bool { target?() != nil }

    func beginPreview(in panel: QLPreviewPanel) {
        panel.dataSource = self
        panel.delegate = self
    }

    func endPreview(in panel: QLPreviewPanel) {
        if panel.dataSource === self { panel.dataSource = nil }
        if panel.delegate === self { panel.delegate = nil }
    }

    func reloadPreview() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
              panel.isVisible, panel.dataSource === self else { return }
        panel.reloadData()
    }

    private func togglePreview(_ app: AppModel, focusResponder: Bool) {
        if app.spacePreview != nil {
            app.spacePreview = nil
            return
        }
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
            return
        }
        let files = selectedFiles
        if files.count == 1, let file = files.first, file.expandable || ArchiveKind.isArchive(file.url) {
            app.spacePreview = file.url
        } else if !files.isEmpty {
            if focusResponder {
                // Quick Look finds its data source through the file view's responder chain.
                guard let responder, responder.window?.makeFirstResponder(responder) == true else { return }
            }
            QLPreviewPanel.shared().makeKeyAndOrderFront(nil)
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { selectedFiles.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        let files = selectedFiles
        return files.indices.contains(index) ? files[index].url as NSURL : nil
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, let key = PaneNavigationKey(event), key != .enter, let responder else { return false }
        responder.keyDown(with: event)
        return true
    }
}

struct FilePaneDrop {
    let app: AppModel
    let directory: URL
    let isCurrent: () -> Bool

    init?(app: AppModel, pane: PaneModel, item: FileItem? = nil, column: URL? = nil,
          isCurrent: @escaping () -> Bool = { true }) {
        guard let workingDirectory = pane.fileDirectory else { return nil }
        self.app = app
        let explicitDirectory = item.flatMap { $0.isDirectory ? $0.url : nil } ?? column
        directory = explicitDirectory ?? workingDirectory
        self.isCurrent = { [weak pane] in
            guard let pane, let currentDirectory = pane.fileDirectory, isCurrent() else { return false }
            return explicitDirectory != nil || currentDirectory == workingDirectory
        }
    }

    func operation(allowed: NSDragOperation) -> NSDragOperation {
        guard isCurrent() else { return [] }
        if NSEvent.modifierFlags.contains(.command), allowed.contains(.move) { return .move }
        return allowed.contains(.copy) ? .copy : []
    }

    @discardableResult
    func receive(from pasteboard: NSPasteboard, move: Bool) -> Bool {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                          options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return receive(urls, move: move)
    }

    @discardableResult
    func receive(_ urls: [URL], move: Bool) -> Bool {
        let files = urls.filter(\.isFileURL)
        guard isCurrent(), !files.isEmpty else { return false }
        app.dropTransfer(files, into: directory, move: move)
        return true
    }
}

struct PaneContentBackground: View {
    let fileDrop: FilePaneDrop?
    let pane: PaneModel?
    let onClick: () -> Void

    var body: some View {
        Color(nsColor: .textBackgroundColor)
            .overlay {
                if let fileDrop, let pane {
                    PaneItemInteraction(select: { _ in onClick() }, open: onClick, fileDrop: fileDrop, isCurrent: fileDrop.isCurrent, makeMenu: {
                        onClick()
                        return FileContextMenu.make(app: fileDrop.app, pane: pane, items: [])
                    })
                } else {
                    Color.clear.contentShape(Rectangle()).onTapGesture(perform: onClick)
                }
            }
    }
}
