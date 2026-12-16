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
                NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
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
                Button("Go to Folder…") { app.openGoTo() }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Customize Toolbar…") { app.showCustomize = true }
                Button("Restore Toolbar Defaults") { app.toolbarModel.restoreDefaults() }
            }
        }
        CommandMenu("Commands") {
            if let app = focused {
                Menu("Open with") {
                    ForEach(app.openApps(for: app.active.selection), id: \.self) { appURL in
                        Button(FileManager.default.displayName(atPath: appURL.path)) {
                            app.open(app.active.selection, with: appURL)
                        }
                    }
                }
                .disabled(app.active.selection.isEmpty)
                Divider()
                Button("New Folder") { app.newFolder() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("New Project Folder…") { app.projectDialog = true }
                Button("Rename…") { app.beginRename(app.active.selection) }
                    .keyboardShortcut(.f2, modifiers: [])
                Divider()
                Button("Duplicate") { app.duplicate(app.active.selection) }
                    .keyboardShortcut("d", modifiers: .command)
                    .disabled(app.active.selection.isEmpty)
                Button("Copy to…") { app.chooseFolderAndTransfer(app.active.selection, move: false) }
                    .disabled(app.active.selection.isEmpty)
                Button("Move to…") { app.chooseFolderAndTransfer(app.active.selection, move: true) }
                    .disabled(app.active.selection.isEmpty)
                Button("Move to Trash") { app.trash(app.active.selection) }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(app.active.selection.isEmpty)
                Button("Delete Immediately…") { app.deleteImmediately(app.active.selection) }
                    .keyboardShortcut(.delete, modifiers: [.command, .option])
                    .disabled(app.active.selection.isEmpty)
                Divider()
                Button("Copy to Other Pane") { app.transfer(app.active.selection, move: false) }
                    .keyboardShortcut(.f5, modifiers: [])
                Button("Move to Other Pane") { app.transfer(app.active.selection, move: true) }
                    .keyboardShortcut(.f6, modifiers: [])
                if app.isDropStackVisible(hiddenSections: hiddenSidebarSections) {
                    Button("Add to Drop Stack") {
                        app.addToDropStack(app.active.selection.sorted { $0.path < $1.path })
                    }
                    .keyboardShortcut(.f9, modifiers: [])
                    .disabled(app.active.selection.isEmpty)
                }
                Divider()
                Button("Get Info") { app.getInfo(app.active.selection) }
                    .keyboardShortcut("i", modifiers: .command)
                    .disabled(app.active.selection.isEmpty)
                Button("Compress") { app.compress(app.active.selection) }
                    .disabled(app.active.selection.isEmpty)
                Button("Decompress") { app.decompress(app.active.selection) }
                    .disabled(app.active.selection.isEmpty)
                Divider()
                Button("Rotate Left") { app.rotateImages(app.active.selection, degrees: 270) }
                    .disabled(app.active.selection.isEmpty)
                Button("Rotate Right") { app.rotateImages(app.active.selection, degrees: 90) }
                    .disabled(app.active.selection.isEmpty)
                Menu("Convert Image") {
                    Button("PNG") { app.convertImages(app.active.selection, format: "png", ext: "png") }
                    Button("JPEG") { app.convertImages(app.active.selection, format: "jpeg", ext: "jpg") }
                    Button("HEIC") { app.convertImages(app.active.selection, format: "heic", ext: "heic") }
                    Button("TIFF") { app.convertImages(app.active.selection, format: "tiff", ext: "tiff") }
                    if FileTools.canWriteWebP {
                        Button("WebP") { app.convertImages(app.active.selection, format: "webp", ext: "webp") }
                    }
                }
                .disabled(app.active.selection.isEmpty)
                Button("Optimize…") { app.optimizeImages(app.active.selection) }
                    .disabled(app.active.selection.isEmpty)
                Button("Strip Metadata") { app.stripMetadata(app.active.selection) }
                    .disabled(app.active.selection.isEmpty)
                Divider()
                Button("Find Duplicates…") { app.findDuplicates() }
                Button("Large Files…") { app.findLargeFiles() }
                Button("Compare Folders…") { app.compareFolders() }
                Button("Synchronize…") { app.synchronize() }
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
