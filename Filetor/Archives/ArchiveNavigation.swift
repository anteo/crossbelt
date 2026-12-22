import Foundation

extension AppModel {
    func openArchive(_ item: FileItem, in pane: PaneModel) {
        let generation = pane.navigationGeneration
        let mode = pane.viewMode
        Task {
            do {
                let native = fileSystems.nativeURL(at: item.url)
                let source = if let native {
                    await Task.detached { native.resolvingSymlinksInPath() }.value
                } else {
                    item.url
                }
                guard pane.isCurrentFileView(generation, mode: mode) else { return }
                if let root = fileSystems.containerRoot(backedBy: source) {
                    pane.navigate(to: root)
                    return
                }
                let provider = try await transfers.trackOperation(L10n.format("Opening %@", "\(item.name)")) {
                    let copy = native != nil ? nil : try await fileSystems.stageRemoteFile(item, in: .shared).0
                    let archive = copy?.url ?? source
                    var password: String?
                    while pane.isCurrentFileView(generation, mode: mode) {
                        do {
                            return try await Task.detached(priority: .userInitiated) { [archiveBackend, password] in
                                try ArchiveFileSystem(archive: archive, exportedCopy: copy, backend: archiveBackend, password: password)
                            }.value
                        } catch ArchiveFailure.passwordRequired, ArchiveFailure.incorrectPassword {
                            guard pane.isCurrentFileView(generation, mode: mode) else { throw CancellationError() }
                            password = try await transfers.archivePasswords.ask(root: source, name: item.name, retry: password != nil)
                        }
                    }
                    throw CancellationError()
                }
                guard pane.isCurrentFileView(generation, mode: mode) else { return }
                if let root = fileSystems.containerRoot(backedBy: source) {
                    pane.navigate(to: root)
                } else {
                    openFileSystem(provider, backedBy: source, in: pane)
                }
            } catch is CancellationError {
                return
            } catch {
                if pane.isCurrentFileView(generation, mode: mode) { alert = error.localizedDescription }
            }
        }
    }
}
