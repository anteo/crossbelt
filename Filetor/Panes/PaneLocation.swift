import Foundation
import Observation

/// Owns the folder history for a tab. Other locations can supply their own navigation and reload behavior.
@Observable
class PaneLocation {
    private var backStack: [URL] = []
    private var forwardStack: [URL] = []

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    func title(in pane: PaneModel) -> String {
        if let tag = pane.tagFilter { return tag }
        return FileReference(pane.currentURL).sameLocation(as: pane.pathRoot.url)
            ? pane.pathRoot.name : pane.currentURL.lastPathComponent
    }

    func canGoUp(in pane: PaneModel) -> Bool { enclosingFolder(in: pane) != nil }

    func recordNavigation(from url: URL) {
        backStack.append(url)
        forwardStack.removeAll()
    }

    func forgetFileSystem(at root: URL) {
        backStack.removeAll { FileReference($0).root == root }
        forwardStack.removeAll { FileReference($0).root == root }
    }

    func goBack(in pane: PaneModel) {
        while let previous = backStack.popLast() {
            guard pane.fileSystems.handles(previous) else { continue }
            forwardStack.append(pane.currentURL)
            pane.restoreFolder(to: previous)
            return
        }
    }

    func goForward(in pane: PaneModel) {
        while let next = forwardStack.popLast() {
            guard pane.fileSystems.handles(next) else { continue }
            backStack.append(pane.currentURL)
            pane.restoreFolder(to: next)
            return
        }
    }

    func goUp(in pane: PaneModel) {
        guard let (folder, child) = enclosingFolder(in: pane) else { return }
        pane.navigate(to: folder, selecting: child)
    }

    private func enclosingFolder(in pane: PaneModel) -> (URL, URL)? {
        let current = FileReference(pane.currentURL)
        let child = current.path == "/" ? pane.fileSystems.backingItem(for: current.url) : current.url
        guard let child else { return nil }
        let parent = FileReference(child).parentDirectory
        guard pane.fileSystems.allows(.list, at: parent) else { return nil }
        return (parent, child)
    }

    func reload(in pane: PaneModel) { pane.reloadDisplayedContent() }
}

final class NetworkPane: PaneLocation {
    let browser: NetworkBrowser
    let viewState = NetworkPaneState()

    init(browser: NetworkBrowser) {
        self.browser = browser
        super.init()
    }

    override var canGoBack: Bool { true }
    override var canGoForward: Bool { false }

    override func title(in pane: PaneModel) -> String { L10n.text("Network") }
    override func canGoUp(in pane: PaneModel) -> Bool { false }
    override func goBack(in pane: PaneModel) { pane.showFolder() }
    override func goForward(in pane: PaneModel) {}
    override func reload(in pane: PaneModel) { browser.refresh() }
}

@Observable
final class NetworkPaneState {
    var selectedID: NetworkServer.ID?
    var sort = NetworkServerSort()
}
