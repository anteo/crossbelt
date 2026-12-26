![Crossbelt, a dual-pane file manager for macOS](docs/crossbelt-banner.png)

# Crossbelt

Crossbelt is a free, open-source dual-pane file manager for macOS, written in Swift and SwiftUI. Browse folders and archives side by side, move files between local and remote locations, compare folders, rename files in batches and run your own tools from the file list.

Crossbelt is available in **nine languages** (English, French, German, Italian, Japanese, Brazilian Portuguese, Russian, Simplified Chinese, and Spanish). The interface follows the app language set in macOS.

I maintain Crossbelt as a fork of [the original Filetor by David Praznik](https://github.com/davidpraznik/Filetor).

![Crossbelt with two file panes, Favorites, Glass folder icons, and the Drop Stack and Transfers toolbar buttons](docs/crossbelt-window.png)

## Features

### Browsing

- Browse two folders side by side, swap the panes or switch to one pane. Drag tabs to reorder them and hover to reveal their close buttons. Open folders and tabs are restored at startup.
- Choose List, Icons, Columns, Flat View, or Gallery View independently in each pane. List view shares column order and widths across panes. Use disclosure arrows to expand folders inline, or open the info panel for details and a preview.
- **Flat View** lists files from the current folder and its subfolders together. The **Folder** column shows each file’s location relative to the current folder. [See Flat View](docs/site-media/full/flat-view.webp).
- **Gallery View** shows a large preview of the selected file above a strip of thumbnails. Use the arrow keys to browse.
- Crossbelt remembers the view and sort order for each local folder. At startup it also restores the chain of open folders in column view.
- Select files by dragging a rectangle in icon or column view. Use Page Up, Page Down, Home and End to navigate long lists and grids.
- In Icons and Gallery View, use the slider or the **−** and **+** buttons below the folder path to change icon size. Both views share a saved size. List row height has its own setting.
- The sidebar brings together Favorites, cloud storage such as iCloud Drive, Google Drive, Dropbox and OneDrive, disks with eject controls, network connections, saved searches and Finder tags. Drag sections and Location rows to reorder them. Show or hide sections in **Settings → Window** or from the sidebar’s context menu.
- Enable **Folders** in the sidebar to browse your home folder as a tree. The tree reveals the active pane’s folder and remembers expanded branches.
- Right-click a folder in the path bar for the same actions available in the file list. Press the space bar for Quick Look, including a view of what is inside a folder or archive.
- In **View**, toggle hidden files, file extensions and icon previews, keep folders on top, or calculate all folder sizes. Use **Calculate Folder Sizes** to run it on selected folders, including supported remote folders.
- In **Settings → Appearance**, choose Finder or Glass folder icons. Glass adds symbols to common folders such as Documents, Downloads, Pictures, Designs, Code, Public and Applications, with multicolour or single-colour styles. Glass icons also appear in the sidebar’s **Folders** tree.

![Gallery View with a large photo preview, a thumbnail strip, and an icon-size slider below the folder path](docs/site-media/gallery-view.webp)

### Moving and managing files

- Drag files between panes and folders. In **Settings → General → Drag and drop**, choose **Copy**, **Move**, or **Like Finder**. Like Finder moves files within a volume and copies them between volumes.
- **Drop Stack** opens when you start dragging files. Drop files into it from several folders, then copy or move them together. Use the toolbar button to reopen the stack and see how many files it holds. Drag the panel by its header to move it and use the pin to keep it open.
- Use **Copy to Other Pane**, **Move to Other Pane**, **Copy to…** or **Move to…** for transfers with progress and conflict handling.
- Rename in place. **File → New File** creates an empty `untitled.txt` and starts inline renaming. **New Folder** starts inline renaming the same way.
- Undo and redo supported renames, moves to Trash, file and folder creation, copies and moves with **⌘Z** and **⇧⌘Z**. Undo can remove a verified new copy from a network or removable volume. If undo encounters an item it cannot process, you can retry it, skip it or stop.
- Use **Delete Immediately…** (**⌥⌘⌫**) for volumes that cannot move files to the Trash. Crossbelt asks for confirmation.
- **Get Info** (**⌘I**) opens Finder’s info window for the selected local items. **Open With** is available in **File** and the context menu. Share via AirDrop, Mail or Messages from the context menu, or use macOS **Services** from the app menu for supported selections.
- In **Settings → Context Menu**, reorder built-in commands and External Tools in the same list and set their visibility. Add separators and submenus, or expand **Create Link** to edit its contents. Drag items between groups or use their three-dot menu. **Reset Order** restores the default layout and keeps visibility choices for commands and tools.
- **New Folder with Selection…** moves selected items from one local folder into a new folder with progress. Undo moves the items back and removes the new folder if it is empty.
- **Show Package Contents** opens an app or package as a folder.
- Copy paths, reveal items in Finder or open a folder in Terminal.

![The floating Drop Stack below its toolbar button, with three files from different folders](docs/site-media/drop-stack.webp)

### Transfers

Crossbelt tracks longer file operations in a shared **Transfers** queue. Copies, moves, project archiving, deletion and folder synchronization can run in the background while you keep browsing. Several jobs can run at the same time.

Open **View → Transfers** at any time. The customizable toolbar button counts active operations and shows a warning when a transfer fails. Copies and moves show per-file progress, transfer speed and estimated time remaining when available. You can cancel supported jobs and retry eligible failed items.

![The floating Transfers panel showing a file icon and progress percentage during a copy](docs/site-media/transfers-popup.webp)

Drag the panel by its header or pin it to keep it open. Choose **Move Transfers to Sidebar** for a compact view of overall progress and the current file. Click **Expand Transfers** in the sidebar to return to the detailed list.

### Batch Rename and file metadata

Select several items and press **F2** to start Batch Rename. Add rules in the order you want them applied. Combine text replacement, regex and capture groups, case changes, numbering, dates and metadata. The preview shows original and proposed names side by side, with a warning for each conflict. Drag a column edge to give long filenames more room.

Crossbelt restores the last chain when you reopen the tool, even after restarting the app. Use **Templates → Save as Template…** to name a chain for reuse. After loading a template, choose **Update Template** to save changes to it.

![Batch Rename preview with camera metadata and text replacement rules](docs/site-media/batch-rename.webp)

In **Settings → Metadata Sources**, edit the included **Photo** and **Audio** sources or create your own source by defining fields and a script that reads them. Use **Test on Files…** to preview the values on files you choose. Photo fields include the capture date, dimensions and camera model. Audio fields include the title, artist, album, track number and duration.

Enable columns from **Metadata** in the file list header and click a column heading to sort by its values. Rows fill in as metadata arrives from local files and mounted shares. For longer reads, the pane shows **Reading metadata…** below the folder path. Use **Reload** (**⌥⌘R**) to read metadata again in the active pane.

In Batch Rename, use **Add Metadata** to insert a field from a built-in or custom source. A missing field leaves that rename step unapplied for the item.

### File and image tools

- **Large Files** lists the biggest files first. **Touch** sets the modification date of selected files to the current time.
- **Optimize** limits the longest side without enlarging the image, adjusts quality, converts to sRGB and can strip metadata. It works with JPEG, PNG, HEIC and WebP, with an optional 256-colour palette for PNG. Save a `name-web` copy beside the original or replace the original with Undo available.

### External Tools

Open **Settings → External Tools** and click **Add Tool…**. Choose **Open in Application** to send files to an app, **Run Script** to run a shell script, or **Copy to Folder** or **Move to Folder** to use a preset destination. Available tools appear in the **Actions** palette. Use **Settings → Context Menu** to choose which tools appear in the file menu and where they go. Assign each tool a shortcut in **Settings → Shortcuts**.

![External Tools settings with editable image and archive presets](docs/crossbelt-external-tools.png)

- Filter tools by filename extension (such as `md, txt`) or MIME type (such as `image/*`). Separate entries with commas or spaces. A file can match either field. Leave both blank to match any type.
- Turn on **Use for Edit** to route **Edit File** (**⌘E** by default) to a tool. Matching filters take priority over tools that accept any file type. Drag rows to set the order among tools with the same priority.
- Scripts run in the active local folder. Pass either pane’s folder or selected files as arguments. A selection list passes one temporary file containing one full path per line. Use **Script Helpers…** to edit functions shared by your scripts. Crossbelt shows output on failure or whenever **Always show script output** is enabled.
- Bundled presets convert to PNG, JPEG, HEIC and TIFF, rotate images, compress or decompress archives, and strip metadata. **Strip Metadata** uses ExifTool to create a `name-clean` copy. You can install ExifTool with `brew install exiftool`.

![External tool editor showing the PNG conversion script and its arguments](docs/crossbelt-external-tool-editor.png)

### Projects and Finder tags

- **New Project Folder** makes a folder tree from a Design project, Web project or Empty template. Choose which subfolders to create, rename them and save your own templates.
- **Archive Project** creates and verifies a dated ZIP next to the project or in a folder you choose. It can move the original project to the Trash after verifying the archive.
- Add, create or remove Finder tags from the context menu. Show them in the **Tags** column and click a tag in the sidebar to see matching files. Folder-based tag searches can scan mounted network drives and cloud folders without relying on Spotlight.

### Sort Downloads

- The optional sorter is off by default. It organizes existing and incoming files in Downloads or any folder you add, including folders on external disks. A disconnected folder is picked up when its disk returns.
- Built-in categories include Images, Documents, Archives, Installers, Video, Audio, 3D Models, Fonts, Design and Scripts. In **Settings → Sorting**, add rules that match a file extension or part of a name and choose its destination. Your rules take precedence.
- The sorter waits for incomplete downloads, preserves existing files and offers Undo after a move.

## Browse and edit archives

Double-click a ZIP, TAR, 7z or RAR archive to browse it in a pane. Open individual files directly or copy them to the other pane. TAR archives can use gzip, bzip2 or xz compression. RAR support includes older solid archives.

Copy files and folders into writable local ZIP and TAR archives, delete entries or use **Edit File** (**⌘E**) to save edits back into the archive. Crossbelt rewrites the archive once for a batch of additions or deletions. **Transfers** shows progress for longer archive operations.

Password-protected ZIP, 7z and RAR archives can be read after you enter the password. Crossbelt asks when you open an encrypted archive listing or first access an encrypted file. Password-protected archives, 7z, RAR and archives opened over SFTP or S3 are read-only.

## Compare and synchronize folders

Open a local folder in each pane and choose **Tools → Compare Folders…**. Crossbelt shows missing and changed files by relative path, size and modification date. You can include subfolders and hidden files.

Choose a direction for the synchronization. **Both ways** proposes copying newer versions and filling in missing files. Review each row, change its action or skip it, then click **Synchronize**. Replaced files go to the Trash. One-way synchronization can also move files that have no counterpart to the Trash when you enable that option.

![Compare Folders with proposed changes in both directions](docs/crossbelt-compare-folders.png)

## Find duplicate files

Open a local folder and choose **Tools → Find Duplicates…**. Crossbelt groups files with matching contents so you can compare their names, locations and modification dates. Turn on **Subfolders** to scan the folder tree.

Mark the copies you want to remove across groups, review the total space they take up and move them to the Trash together. Crossbelt keeps at least one copy in each group.

![Find Duplicates with matching files grouped and extra copies marked](docs/crossbelt-duplicates.png)

## Search

Press **⌘F** to focus the toolbar search field. Type a name to filter the active pane, or click the magnifying glass to open **Search Options**. Choose the current folder, include subfolders, or search **This Mac** with Spotlight.

![Search Options over a pane showing matching files](docs/crossbelt-search.png)

- Turn on **By contents** to search inside files using the same text field. Crossbelt uses Spotlight for indexed contents and can also scan plain-text files in a folder search.
- Combine the text with extensions, modification dates, sizes, multiple Finder tags or file kinds such as images, design files, PDFs, documents, video and folders. The active pane shows the results and applied filters. When searching subfolders, the **Folder** column shows where each match lives, and **Stop** ends the scan.
- For folder searches on local disks and mounted shares, use **Add Condition → Metadata** to filter by a metadata field. Compare text, numbers or dates, or use **Has a Value** and **Is Empty** to filter by the presence of a value.
- **Recent Searches** recalls queries with their filters and scope, including searches made up entirely of filters. Use **Save** in Search Options to add a reusable search to the sidebar, or start with **+** beside **Searches** to choose a folder and build a search from scratch.
- From search or tag results, use **Show in Folder**, **Containing Folder in New Tab** or **Containing Folder in New Window**. Crossbelt selects the item once its folder loads.
- Press **Return** to focus the results. By default, **Esc** clears the search when the text field has focus and stops a running search from the results pane. **⌘↑** exits the results and returns to the folder.

### Quick Select

Press **⌘S** to select files and folders in the active pane. With an empty field, choose **Select All** or **Deselect All**. Type part of a name or a wildcard pattern such as `*.zip` to preview matches, then choose **Select Matches**, **Add to Selection** or **Remove from Selection**. Use **↑** and **↓** to choose a command and **Return** to run it.

The **Actions** palette (**⌘K**) also offers **Select Files**, **Select Folders** and **Invert Selection**.

### AI Search

AI Search is optional and off by default. In **Settings → AI Search**, choose a local model through [Ollama](https://ollama.com) or an OpenAI-compatible provider. Type a request such as “PDFs larger than 5 MB” or “images from last month” and click the sparkles. The model fills in the same filters available in Search Options, and Crossbelt runs the search.

Use the microphone to dictate a query with Apple speech recognition in a supported system language. The text appears in the toolbar and dictation stops after a pause.

## Network connections

Use **Locations → Connections → +** to create a connection. Save it with a name so you can reopen it from the sidebar, or use **Go → Save Connection…** from an open connection. Add a remote folder to **Favorites** to reopen that folder directly.

![Connection editor showing options for an S3-compatible endpoint](docs/crossbelt-connections.png)

| Protocol | How Crossbelt connects |
| --- | --- |
| SMB, WebDAV, NFS, AFP | Mounts the share through macOS and browses it as a volume. |
| SFTP | Connects directly over SSH. Supports passwords and OpenSSH Ed25519 keys. |
| S3 | Connects directly to Amazon S3 and S3-compatible storage. Set the endpoint, bucket, region and optional prefix, with path-style addressing when required. |

- Copy files between local folders and SFTP or S3 connections with progress, cancellation and conflict prompts. Preview remote files or open them in a local editor. Changes can be uploaded back when the connection permits writing.
- SFTP supports renaming and deleting files and folders. S3 supports renaming individual objects and recursively deleting folders, subject to the account’s permissions.
- SFTP and S3 credentials can be saved in the macOS Keychain. Open **Locations → Network** to discover local file servers, then double-click a server to connect.
- **Go to…** (**⇧⌘G**) accepts paths and server addresses such as `smb://`, `afp://`, `nfs://`, `https://`, `sftp://` and `s3://`. It lists recent folders and recent or saved servers, with clickable examples to start typing. **Connect to…** opens the same field with `smb://` already entered.

## Keyboard shortcuts and Actions

Open **Settings → Shortcuts** to edit shortcuts. **⌥⌘K** opens a quick reference with an **Edit Shortcuts…** button. In the editor, search by action or shortcut, then click a combination to replace it. Click an empty spot in the shortcut column or choose **Add Shortcut…** from the row menu to add another. Editable actions support up to three combinations. The editor flags conflicts and lets you restore defaults.

Assign shortcuts to individual Favorites, recent folders, saved searches, tags and settings pages. Actions such as **Focus Left Pane** and **Focus Right Pane** can also have their own bindings. To use **Return** to open items, remove it from **Rename…** and assign it to **Open**. You can also assign **Delete** without modifiers to **Move to Trash** in file panes.

![Shortcuts editor with multiple bindings for navigation actions](docs/crossbelt-shortcuts.png)

**⌘K** opens the **Actions** palette. Search for file operations, External Tools, project actions, server connections, tabs and panes. Search for a settings page by name to open it directly. The palette dims unavailable commands and shows assigned shortcuts. Press **Return** to run the selected command.

![Actions palette with file commands and their shortcuts](docs/crossbelt-actions.png)

## Customizable toolbar

Open **View → Customize Toolbar…** or use **Settings → Window**. Click buttons to add or remove them, or drag them in and out. Drag buttons within the toolbar to reorder them, choose **Icon and Text** to show their names, or use **Restore Defaults** to bring back the original set.

## Settings

- **General** controls launch at login, startup pane layout, hidden files and automatic updates.
- **Appearance** offers Light, Dark or Auto, seven accent colours plus the system accent, and text sizes from S to XL. It also controls folder styles and colours.
- **Rows** controls icon and row size with one slider, alternating row colours, folders first, folder-size calculation, file extensions and previews. Choose whether to shorten long filenames at the end or in the middle. File-list dates can use abbreviated, numeric or ISO format, with system, 24-hour or 12-hour time. Choose whether to show the time with every date and whether to use **Today** and **Yesterday**.
- **Window** controls the status line with item count and free space, which sidebar sections are shown, the info panel and toolbar customization.
- **Shortcuts** manages bindings. **Sorting** controls watched folders and rules. **Folder Access** shows the Full Disk Access status and opens System Settings.
- **AI Search** lets you select Off, Local or Other, configure the endpoint, key and model, and test the connection. **About** shows the installed version and links to the Crossbelt website, GitHub and release notes.

## Requirements and download

Requires **macOS 14.6 or later**.

Published builds are listed under [Releases](https://github.com/anteo/crossbelt/releases). Download `Crossbelt.zip`, unzip it and move `Crossbelt.app` to Applications. See the [changelog](CHANGELOG.md) for what changed.

After installing a version with Sparkle, use **Settings → General → Updates** to check manually or enable automatic download and installation. With automatic installation enabled, updates normally finish installing when you quit Crossbelt.

The download is not notarized. If macOS blocks the first launch, use **Open Anyway** under **System Settings → Privacy & Security** after trying to open the app.

**Full Disk Access** is optional. Manage it under **System Settings → Privacy & Security → Full Disk Access**. Crossbelt shows the current status in **Settings → Folder Access**.

## Build from source

1. Clone the repository.
2. Open `Crossbelt.xcodeproj` and select the **Crossbelt** scheme in Xcode.
3. Use **Product → Run** (⌘R). Use **Product → Test** (⌘U) to run `CrossbeltTests`.

Run `make install` to build and install a Debug copy to `/Applications/Crossbelt.app`.

## Privacy

Crossbelt does not collect usage analytics. You can turn off automatic update checks in **Settings → General**. Local server discovery runs while **Network** is open in a pane. When you open a remote connection, browsing and transfer requests go to that server.

During AI Search, the chosen model receives the query and the current date as part of the instructions. The file search itself runs separately without sending file listings or contents to the model. The API key is stored in the macOS Keychain.

## Licence and credits

MIT. See [LICENSE](LICENSE). Original Filetor copyright © 2026 David Praznik.

- [libwebp](https://chromium.googlesource.com/webm/libwebp) (BSD 3-Clause) for WebP encoding.
- Crossbelt uses macOS libarchive and bundles XADMaster and UniversalDetector for archive support. See [archive library notices](Crossbelt/ThirdPartyLicenses/ArchiveLibraries.txt).
