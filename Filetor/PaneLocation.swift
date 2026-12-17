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
        return pane.currentURL.standardizedFileURL.path == pane.pathRoot.url.standardizedFileURL.path
            ? pane.pathRoot.name : pane.currentURL.lastPathComponent
    }

    func canGoUp(in pane: PaneModel) -> Bool { pane.currentURL.path != "/" }

    func recordNavigation(from url: URL) {
        backStack.append(url)
        forwardStack.removeAll()
    }

    func goBack(in pane: PaneModel) {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(pane.currentURL)
        pane.restoreFolder(to: previous)
    }

    func goForward(in pane: PaneModel) {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(pane.currentURL)
        pane.restoreFolder(to: next)
    }

    func goUp(in pane: PaneModel) {
        guard canGoUp(in: pane) else { return }
        let child = pane.currentURL
        pane.navigate(to: child.deletingLastPathComponent(), selecting: child)
    }

    func reload(in pane: PaneModel) { pane.load() }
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

    override func title(in pane: PaneModel) -> String { "Network" }
    override func canGoUp(in pane: PaneModel) -> Bool { false }
    override func goBack(in pane: PaneModel) { pane.showFolder() }
    override func goForward(in pane: PaneModel) {}
    override func reload(in pane: PaneModel) { browser.refresh() }

    func connect(_ server: NetworkServer, in pane: PaneModel) {
        browser.connect(server) { [weak self, weak pane] url in
            guard let self, let pane, pane.location === self else { return }
            pane.navigate(to: url)
        }
    }
}

@Observable
final class NetworkPaneState {
    var selectedID: NetworkServer.ID?
    var sort = NetworkServerSort()
}
