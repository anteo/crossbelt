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
    }
}

@main struct FiletorApp: App {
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

struct FiletorCommands: Commands {
    @FocusedValue(\.appModel) private var focused: AppModel?
    @AppStorage("hiddenSidebarSections") private var hiddenSidebarSections = ""
    @AppStorage("textSize") private var textSize = 1

    private var scaleIndex: Int { UIScale.clampedIndex(textSize) }

    var body: some Commands {
        CommandGroup(after: .newItem) {
            if let app = focused {
                Button("New Tab") { app.newTab() }
                    .keyboardShortcut("t", modifiers: .command)
            }
        }
        CommandGroup(replacing: .appInfo) {
            Button("About Filetor") {
                let link = "https://github.com/\(UpdateChecker.repo)"
                let credits = NSMutableAttributedString(
                    string: "github.com/\(UpdateChecker.repo)",
                    attributes: [
                        .link: URL(string: link)!,
                        .font: NSFont.systemFont(ofSize: 11),
                    ]
                )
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
                    .disabled(!PaneCommandRequirement.fileDirectory.allows(app))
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
                .disabled(app.activeFileSelection.isEmpty)
                Divider()
                Button("New Folder") { app.newFolder() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(!PaneCommandRequirement.fileDirectory.allows(app))
                Button("New Project Folder…") { app.openProjectFolder() }
                    .disabled(!PaneCommandRequirement.fileDirectory.allows(app))
                Button("Rename…") { app.beginRename(app.activeFileSelection) }
                    .keyboardShortcut(.f2, modifiers: [])
                    .disabled(!PaneCommandRequirement.fileSelection.allows(app))
                Divider()
                Button("Duplicate") { app.duplicate(app.activeFileSelection) }
                    .keyboardShortcut("d", modifiers: .command)
                    .disabled(app.activeFileSelection.isEmpty)
                Button("Copy to…") { app.chooseFolderAndTransfer(app.activeFileSelection, move: false) }
                    .disabled(app.activeFileSelection.isEmpty)
                Button("Move to…") { app.chooseFolderAndTransfer(app.activeFileSelection, move: true) }
                    .disabled(app.activeFileSelection.isEmpty)
                Button("Move to Trash") { app.trash(app.activeFileSelection) }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(app.activeFileSelection.isEmpty)
                Button("Delete Immediately…") { app.deleteImmediately(app.activeFileSelection) }
                    .keyboardShortcut(.delete, modifiers: [.command, .option])
                    .disabled(app.activeFileSelection.isEmpty)
                Divider()
                Button("Copy to Other Pane") { app.transfer(app.activeFileSelection, move: false) }
                    .keyboardShortcut(.f5, modifiers: [])
                    .disabled(!PaneCommandRequirement.transferSelection.allows(app))
                Button("Move to Other Pane") { app.transfer(app.activeFileSelection, move: true) }
                    .keyboardShortcut(.f6, modifiers: [])
                    .disabled(!PaneCommandRequirement.transferSelection.allows(app))
                if app.isDropStackVisible(hiddenSections: hiddenSidebarSections) {
                    Button("Add to Drop Stack") {
                        app.addToDropStack(app.activeFileSelection.sorted { $0.path < $1.path })
                    }
                    .keyboardShortcut(.f9, modifiers: [])
                    .disabled(app.activeFileSelection.isEmpty)
                }
                Divider()
                Button("Get Info") { app.getInfo(app.activeFileSelection) }
                    .keyboardShortcut("i", modifiers: .command)
                    .disabled(app.activeFileSelection.isEmpty)
                let calculateSizes = CommandCatalog.calculateFolderSizes
                Button(calculateSizes.title) { calculateSizes.run(app) }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(!calculateSizes.canRun(in: app))
                Button("Compress") { app.compress(app.activeFileSelection) }
                    .disabled(app.activeFileSelection.isEmpty)
                Button("Decompress") { app.decompress(app.activeFileSelection) }
                    .disabled(app.activeFileSelection.isEmpty)
                Divider()
                Button("Rotate Left") { app.rotateImages(app.activeFileSelection, degrees: 270) }
                    .disabled(app.activeFileSelection.isEmpty)
                Button("Rotate Right") { app.rotateImages(app.activeFileSelection, degrees: 90) }
                    .disabled(app.activeFileSelection.isEmpty)
                Menu("Convert Image") {
                    Button("PNG") { app.convertImages(app.activeFileSelection, format: "png", ext: "png") }
                    Button("JPEG") { app.convertImages(app.activeFileSelection, format: "jpeg", ext: "jpg") }
                    Button("HEIC") { app.convertImages(app.activeFileSelection, format: "heic", ext: "heic") }
                    Button("TIFF") { app.convertImages(app.activeFileSelection, format: "tiff", ext: "tiff") }
                    if FileTools.canWriteWebP {
                        Button("WebP") { app.convertImages(app.activeFileSelection, format: "webp", ext: "webp") }
                    }
                }
                .disabled(app.activeFileSelection.isEmpty)
                Button("Optimize…") { app.optimizeImages(app.activeFileSelection) }
                    .disabled(app.activeFileSelection.isEmpty)
                Button("Strip Metadata") { app.stripMetadata(app.activeFileSelection) }
                    .disabled(app.activeFileSelection.isEmpty)
                Divider()
                Button("Find Duplicates…") { app.findDuplicates() }
                    .disabled(!PaneCommandRequirement.fileDirectory.allows(app))
                Button("Large Files…") { app.findLargeFiles() }
                    .disabled(!PaneCommandRequirement.fileDirectory.allows(app))
                Button("Compare Folders…") { app.compareFolders() }
                    .disabled(!PaneCommandRequirement.twoFileDirectories.allows(app))
                Button("Synchronize…") { app.synchronize() }
                    .disabled(!PaneCommandRequirement.twoFileDirectories.allows(app))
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
