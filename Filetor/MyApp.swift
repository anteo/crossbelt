import AppKit
import SwiftUI

/// The model of the window that is in front. Menu commands act on it.
struct FocusedAppKey: FocusedValueKey { typealias Value = AppModel }
extension FocusedValues {
    var appModel: AppModel? {
        get { self[FocusedAppKey.self] }
        set { self[FocusedAppKey.self] = newValue }
    }
}

/// Content of one window. Every window (⌘N) has its own AppModel, so windows do not mirror each other.
struct WindowRoot: View {
    @State private var app = AppModel()

    var body: some View {
        ContentView(app: app)
            .focusedSceneValue(\.appModel, app)
            .task {
                let issues = await Task.detached(priority: .utility) {
                    LocalFileWorkspace.shared.recoverPreviousSessions()
                }.value
                if !issues.isEmpty { app.alert = issues.joined(separator: "\n\n") }
                app.refresh()
            }
    }
}

@main struct FiletorApp: App {
    @NSApplicationDelegateAdaptor(FiletorApplicationDelegate.self) private var lifecycle
    static let forkCredit = "Fork maintained by Anton Argirov"

    init() {
        // Filetor has its own tabs; the system tab bar would draw over the toolbar.
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    var body: some Scene {
        WindowGroup {
            WindowRoot()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 700)
        .commands {
            FiletorCommands()
        }
    }
}

@MainActor final class FiletorApplicationDelegate: NSObject, NSApplicationDelegate {
    private var terminating = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        terminating = true
        DispatchQueue.global(qos: .utility).async {
            LocalFileWorkspace.shared.finishSession()
            RunLoop.main.perform(inModes: [.default, .modalPanel]) {
                MainActor.assumeIsolated { NSApp.reply(toApplicationShouldTerminate: true) }
            }
        }
        return .terminateLater
    }
}

struct FiletorCommands: Commands {
    @FocusedValue(\.appModel) private var focused: AppModel?
    @AppStorage("hiddenSidebarSections") private var hiddenSidebarSections = ""
    @AppStorage("textSize") private var textSize = 1

    private var scaleIndex: Int { UIScale.clampedIndex(textSize) }

    var body: some Commands {
        CommandGroup(after: .newItem) {
            if let app = focused {
                let folder = CommandCatalog.newFolder
                let file = CommandCatalog.newFile
                Button(folder.title) { folder.run(app) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(!folder.canRun(in: app))
                Button(file.title) { file.run(app) }
                    .keyboardShortcut("n", modifiers: [.command, .shift, .option])
                    .disabled(!file.canRun(in: app))
                Divider()
                Button("New Tab") { app.newTab() }
                    .keyboardShortcut("t", modifiers: .command)
            }
        }
        CommandGroup(replacing: .appInfo) {
            Button("About Filetor") {
                let repo = "github.com/\(UpdateChecker.repo)"
                let credits = NSMutableAttributedString(
                    string: "\(FiletorApp.forkCredit)\n\(repo)",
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
        }
        CommandGroup(replacing: .undoRedo) {
            if let app = focused {
                Button(app.undoTitle ?? "Undo") { app.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                Button(app.redoTitle ?? "Redo") { app.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
            }
        }
        CommandGroup(replacing: .appSettings) {
            if let app = focused {
                Button("Settings…") { app.showSettings = true }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
        CommandGroup(after: .toolbar) {
            Button("Increase Interface Size") { textSize = UIScale.clampedIndex(scaleIndex + 1) }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(scaleIndex == UIScale.factors.count - 1)
            Button("Decrease Interface Size") { textSize = UIScale.clampedIndex(scaleIndex - 1) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(scaleIndex == 0)
            if let app = focused {
                Button(app.showInfo ? "Hide Info Panel" : "Show Info Panel") { app.showInfo.toggle() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                Button(app.showShortcuts ? "Hide Keyboard Shortcuts" : "Show Keyboard Shortcuts") { app.showShortcuts.toggle() }
                    .keyboardShortcut("k", modifiers: [.command, .option])
                Button("Actions…") { app.showPalette.toggle() }
                    .keyboardShortcut("k", modifiers: .command)
                Button("Search") { app.activateSearch() }
                    .keyboardShortcut("f", modifiers: .command)
                    .disabled(!PaneCommandRequirement.directory(.list).allows(app))
                Button("Go to Folder…") { app.openGoTo() }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Customize Toolbar…") { app.showCustomize = true }
                Button("Restore Toolbar Defaults") { app.toolbarModel.restoreDefaults() }
            }
        }
        CommandMenu("Commands") {
            if let app = focused {
                Menu("Open with") {
                    ForEach(app.openApps(for: app.activeFileSelection), id: \.self) { appURL in
                        Button(FileManager.default.displayName(atPath: appURL.path)) {
                            app.open(app.activeFileSelection, with: appURL)
                        }
                    }
                }
                .disabled(!PaneCommandRequirement.localSelection.allows(app))
                Divider()
                let folder = CommandCatalog.newFolder
                let file = CommandCatalog.newFile
                Button(folder.title) { folder.run(app) }
                    .disabled(!folder.canRun(in: app))
                Button(file.title) { file.run(app) }
                    .disabled(!file.canRun(in: app))
                Button("New Project Folder…") { app.openProjectFolder() }
                    .disabled(!PaneCommandRequirement.destination(.createDirectory, local: true).allows(app))
                Button("Rename…") { app.beginRename(app.activeFileSelection) }
                    .keyboardShortcut(.f2, modifiers: [])
                    .disabled(!PaneCommandRequirement.selection(.rename).allows(app))
                Divider()
                Button("Duplicate") { app.duplicate(app.activeFileSelection) }
                    .keyboardShortcut("d", modifiers: .command)
                    .disabled(!PaneCommandRequirement.duplicate.allows(app))
                Button("Copy to…") { app.chooseFolderAndTransfer(app.activeFileSelection, move: false) }
                    .disabled(!PaneCommandRequirement.chooseTransfer(move: false).allows(app))
                Button("Move to…") { app.chooseFolderAndTransfer(app.activeFileSelection, move: true) }
                    .disabled(!PaneCommandRequirement.chooseTransfer(move: true).allows(app))
                Button("Move to Trash") { app.trash(app.activeFileSelection) }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(!PaneCommandRequirement.selection(.trash).allows(app))
                Button("Delete Immediately…") { app.deleteImmediately(app.activeFileSelection) }
                    .keyboardShortcut(.delete, modifiers: [.command, .option])
                    .disabled(!PaneCommandRequirement.selection(.delete).allows(app))
                Divider()
                Button("Copy to Other Pane") { app.transfer(app.activeFileSelection, move: false) }
                    .keyboardShortcut(.f5, modifiers: [])
                    .disabled(!PaneCommandRequirement.transfer(move: false).allows(app))
                Button("Move to Other Pane") { app.transfer(app.activeFileSelection, move: true) }
                    .keyboardShortcut(.f6, modifiers: [])
                    .disabled(!PaneCommandRequirement.transfer(move: true).allows(app))
                if app.isDropStackVisible(hiddenSections: hiddenSidebarSections) {
                    Button("Add to Drop Stack") {
                        app.addToDropStack(app.activeFileSelection.sorted { $0.path < $1.path })
                    }
                    .keyboardShortcut(.f9, modifiers: [])
                    .disabled(!PaneCommandRequirement.localSelection.allows(app))
                }
                Divider()
                Button("Get Info") { app.getInfo(app.activeFileSelection) }
                    .keyboardShortcut("i", modifiers: .command)
                    .disabled(!PaneCommandRequirement.localSelection.allows(app))
                let calculateSizes = CommandCatalog.calculateFolderSizes
                Button(calculateSizes.title) { calculateSizes.run(app) }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(!calculateSizes.canRun(in: app))
                Button("Compress") { app.compress(app.activeFileSelection) }
                    .disabled(!PaneCommandRequirement.archiveOutput(.createFile).allows(app))
                Button("Decompress") { app.decompress(app.activeFileSelection) }
                    .disabled(!PaneCommandRequirement.archiveOutput(.createDirectory).allows(app))
                Divider()
                Button("Rotate Left") { app.rotateImages(app.activeFileSelection, degrees: 270) }
                    .disabled(!PaneCommandRequirement.localSelection.allows(app))
                Button("Rotate Right") { app.rotateImages(app.activeFileSelection, degrees: 90) }
                    .disabled(!PaneCommandRequirement.localSelection.allows(app))
                Menu("Convert Image") {
                    Button("PNG") { app.convertImages(app.activeFileSelection, format: "png", ext: "png") }
                    Button("JPEG") { app.convertImages(app.activeFileSelection, format: "jpeg", ext: "jpg") }
                    Button("HEIC") { app.convertImages(app.activeFileSelection, format: "heic", ext: "heic") }
                    Button("TIFF") { app.convertImages(app.activeFileSelection, format: "tiff", ext: "tiff") }
                    if FileTools.canWriteWebP {
                        Button("WebP") { app.convertImages(app.activeFileSelection, format: "webp", ext: "webp") }
                    }
                }
                .disabled(!PaneCommandRequirement.localSelection.allows(app))
                Button("Optimize…") { app.optimizeImages(app.activeFileSelection) }
                    .disabled(!PaneCommandRequirement.localSelection.allows(app))
                Button("Strip Metadata") { app.stripMetadata(app.activeFileSelection) }
                    .disabled(!PaneCommandRequirement.localSelection.allows(app))
                Divider()
                Button("Find Duplicates…") { app.findDuplicates() }
                    .disabled(!PaneCommandRequirement.localDirectory.allows(app))
                Button("Large Files…") { app.findLargeFiles() }
                    .disabled(!PaneCommandRequirement.localDirectory.allows(app))
                Button("Compare Folders…") { app.compareFolders() }
                    .disabled(!PaneCommandRequirement.localDirectories.allows(app))
                Button("Synchronize…") { app.synchronize() }
                    .disabled(!PaneCommandRequirement.localSyncDirectories.allows(app))
            }
        }
        CommandGroup(replacing: .saveItem) {
            if let app = focused {
                Button("Close Tab") { app.closeTab() }
                    .keyboardShortcut("w", modifiers: .command)
            }
        }
    }
}
