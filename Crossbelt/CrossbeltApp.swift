import AppKit
import Combine
import SwiftUI

/// The model of the window that is in front. Menu commands act on it.
struct FocusedAppKey: FocusedValueKey { typealias Value = AppModel }
extension FocusedValues {
    var appModel: AppModel? {
        get { self[FocusedAppKey.self] }
        set { self[FocusedAppKey.self] = newValue }
    }
}

nonisolated struct FileWindowRequest: Codable, Hashable {
    var id = UUID()
    let folder: URL
    let selection: URL
}

/// Content of one window. Every window (⌘N) has its own AppModel, so windows do not mirror each other.
struct WindowRoot: View {
    @Environment(\.openWindow) private var openWindow
    @StateObject private var state: WindowState

    private final class WindowState: ObservableObject {
        let app: AppModel

        init(opening request: FileWindowRequest?) {
            app = AppModel(opening: request)
        }
    }

    init(opening request: FileWindowRequest?) {
        // Create the model and start its folder reads only once for this window.
        _state = StateObject(wrappedValue: WindowState(opening: request))
    }

    var body: some View {
        let app = state.app
        ContentView(app: app)
            .tint(Color.crossbelt)
            .focusedSceneValue(\.appModel, app)
            .onAppear { app.openFileWindow = { [openWindow] in openWindow(value: $0) } }
            .task {
                let issues = await Task.detached(priority: .utility) {
                    LocalFileWorkspace.shared.recoverPreviousSessions()
                }.value
                if !issues.isEmpty { app.alert = issues.joined(separator: "\n\n") }
                app.refresh()
            }
    }
}

@main enum CrossbeltEntryPoint {
    @MainActor static func main() {
        let arguments = CommandLine.arguments.dropFirst()
        if arguments.first == CrossbeltCLI.launchArgument {
            Task.detached {
                let status = await CrossbeltCLI.run(Array(arguments.dropFirst()))
                exit(status)
            }
            dispatchMain()
        }
        CrossbeltApp.main()
    }
}

struct CrossbeltApp: App {
    @NSApplicationDelegateAdaptor(CrossbeltApplicationDelegate.self) private var lifecycle
    static let forkCredit = L10n.text("Fork maintained by Anton Argirov")

    init() {
        // Crossbelt has its own tabs; the system tab bar would draw over the toolbar.
        NSWindow.allowsAutomaticWindowTabbing = false
        SavedSearchStore.shared.addLargeFilesSearchOnce()
        ExternalToolStore.shared.preparePresets(ExternalToolPreset.bundled)
    }

    var body: some Scene {
        WindowGroup(for: FileWindowRequest.self) { $request in
            WindowRoot(opening: request)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 700)
        .commands {
            CrossbeltCommands()
        }
    }
}

@MainActor final class CrossbeltApplicationDelegate: NSObject, NSApplicationDelegate {
    private var terminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        UpdateChecker.shared.start()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        terminating = true
        Task {
            AppModel.releaseRemoteConnectionsForTermination()
            await RemoteFileCopies.shared.finishAll()
            DispatchQueue.global(qos: .utility).async {
                LocalFileWorkspace.shared.finishSession()
                RunLoop.main.perform(inModes: [.default, .modalPanel]) {
                    MainActor.assumeIsolated { NSApp.reply(toApplicationShouldTerminate: true) }
                }
            }
        }
        return .terminateLater
    }
}

struct CrossbeltCommands: Commands {
    @FocusedValue(\.appModel) private var focused: AppModel?
    var body: some Commands {
        CommandGroup(after: .newItem) { menuItems(.file) }
        CommandGroup(replacing: .appInfo) {
            Button(L10n.text("About Crossbelt")) {
                let repo = "github.com/\(UpdateChecker.repo)"
                let credits = NSMutableAttributedString(
                    string: "\(CrossbeltApp.forkCredit)\n\(repo)",
                    attributes: [.font: NSFont.systemFont(ofSize: 11)]
                )
                credits.addAttribute(.link, value: URL(string: "https://\(repo)")!, range: credits.mutableString.range(of: repo))
                let center = NSMutableParagraphStyle()
                center.alignment = .center
                credits.addAttribute(.paragraphStyle, value: center, range: NSRange(location: 0, length: credits.length))
                NSApp.orderFrontStandardAboutPanel(options: [
                    .applicationVersion: UpdateChecker.installedVersionLabel,
                    .version: "",
                    .credits: credits,
                ])
            }
            Button(L10n.text("Check for updates")) { UpdateChecker.shared.check() }
                .disabled(!UpdateChecker.shared.canCheckForUpdates)
            let whatsNew = CommandCatalog["whatsNew"]
            Button(whatsNew.title) {
                if let focused { whatsNew.perform(in: CommandContext.focused(focused)) }
            }
            .disabled(focused == nil)
        }
        CommandGroup(replacing: .undoRedo) { menuItems(.history) }
        CommandGroup(replacing: .appSettings) { menuItems(.settings) }
        CommandGroup(after: .pasteboard) { menuItems(.edit) }
        CommandGroup(after: .toolbar) {
            menuItems(.view)
            if focused != nil { Divider() }
        }
        CommandMenu(L10n.text("Go")) { menuItems(.go) }
        CommandMenu(L10n.text("Tools")) { menuItems(.tools) }
        CommandGroup(replacing: .saveItem) { menuItems(.close) }
    }

    @ViewBuilder private func menuItems(_ location: CommandMenuLocation) -> some View {
        if let app = focused {
            let context = CommandContext.focused(app)
            let commands = CommandCatalog.all.filter { $0.menu == location }
            let groups = Set(commands.map(\.group)).sorted()
            ForEach(groups, id: \.self) { group in
                if group != groups.first { Divider() }
                ForEach(commands.filter { $0.group == group }) { command in
                    menuItem(command, context: context)
                }
            }
            if location == .go || location == .edit || location == .tools {
                let dynamic = CommandCatalog.dynamicGroups(in: app).filter { $0.menu == location }
                if !dynamic.isEmpty { Divider() }
                ForEach(dynamic) { group in
                    Menu(group.title) {
                        ForEach(group.commands) { command in commandButton(command, context: context) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func menuItem(_ command: AppCommand, context: CommandContext) -> some View {
        if command.id == "openWith" {
            Menu(command.title) {
                ForEach(context.app.openApps(for: context.urls), id: \.self) { application in
                    Button(FileManager.default.displayName(atPath: application.path)) {
                        var chosen = CommandContext.focused(context.app)
                        chosen.targetURL = application
                        command.perform(in: chosen)
                    }
                }
            }
            .disabled(!command.canRun(in: context))
        } else if command.id == "sortBy" {
            sortMenu(command, context: context)
        } else {
            commandButton(command, context: context)
        }
    }

    private func sortMenu(_ command: AppCommand, context: CommandContext) -> some View {
        let network = context.pane.location as? NetworkPane
        let current = network?.viewState.sort.column ?? context.pane.currentSort.column
        let fields: [(id: String, title: String)] = network == nil
            ? [("name", L10n.text("Name"))] + FileTableView.Coordinator.optionalColumns
            : [("name", L10n.text("Name")), ("protocol", L10n.text("Protocol"))]
        return Menu(command.title) {
            ForEach(fields, id: \.id) { field in
                Button {
                    var chosen = CommandContext.focused(context.app)
                    chosen.text = field.id
                    command.perform(in: chosen)
                } label: {
                    if current == field.id { Label(field.title, systemImage: "checkmark") }
                    else { Text(field.title) }
                }
            }
        }
        .disabled(!command.canRun(in: context))
    }

    private func commandButton(_ command: AppCommand, context: CommandContext) -> some View {
        Group {
            if command.menuPresentation == .toggle, let state = command.state {
                Toggle(command.title(in: context), isOn: Binding(
                    get: { state(context) },
                    set: { enabled in
                        let current = CommandContext.focused(context.app)
                        if state(current) != enabled { performMenuCommand(command, in: current) }
                    }
                ))
            } else {
                Button {
                    performMenuCommand(command, in: CommandContext.focused(context.app))
                } label: {
                    if command.menuPresentation == .button && command.state?(context) == true {
                        Label(command.title(in: context), systemImage: "checkmark")
                    } else {
                        Text(command.title(in: context))
                    }
                }
            }
        }
        .keyboardShortcut(command.menuShortcut)
        .disabled(!command.canRun(in: context))
    }

    private func performMenuCommand(_ command: AppCommand, in context: CommandContext) {
        if let binding = command.menuBinding, binding.scope == .pane,
           let event = NSApp.currentEvent, event.type == .keyDown, binding.matches(event) {
            let responder = NSApp.keyWindow?.firstResponder
            if let editor = responder as? NSTextView {
                editor.keyDown(with: event)
                return
            }
            guard responder is PaneContentResponder, context.app.canFocusContent(of: context.pane) else { return }
        }
        command.perform(in: context)
    }
}
