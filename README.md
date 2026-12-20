![Filetor+, a dual-pane file manager for macOS](docs/filetor-plus-banner.png)

# Filetor+

Filetor+ is a free, open-source dual-pane file manager for macOS, written in Swift and SwiftUI. Browse two folders side by side, move files between local and remote locations, and use built-in tools to compare folders, rename files in batches, convert images and organize projects.

I maintain Filetor+ as a fork of [the original Filetor by David Praznik](https://github.com/davidpraznik/Filetor).

![Filetor+ with two panes, tabs, saved searches and network connections](docs/filetor-plus-window.png)

## Features

### Browsing

- Browse two folders side by side, swap the panes or switch to one pane. Use tabs in either pane, drag them to reorder and hover to reveal their close buttons. Open folders and tabs are restored at startup.
- Choose list, icon or column view independently in each pane. List view shares column order and widths across panes. Use disclosure arrows to expand folders inline, or open the info panel for details and a preview.
- Select files by dragging a rectangle in icon or column view. Use Page Up, Page Down, Home and End to navigate long lists and grids.
- The sidebar brings together Favorites, cloud storage such as iCloud Drive, Google Drive, Dropbox and OneDrive, disks with eject controls, network connections, saved searches and Finder tags. Drag sections and Location rows to reorder them. Show or hide sections in **Settings → Window** or from the sidebar’s context menu.
- Right-click a folder in the path bar for the same actions available in the file list. Press the space bar for Quick Look, including a view of what is inside a folder or archive.
- In **View**, toggle hidden files, file extensions and icon previews, keep folders on top, or calculate all folder sizes. Use **Calculate Folder Sizes** to run it on selected folders, including supported remote folders.
- In **Settings → Appearance**, choose Finder or Glass folder icons. Glass adds symbols to common folders such as Documents, Downloads, Pictures, Designs, Code, Public and Applications, with multicolour or single-colour styles.

### Moving and managing files

- Drag and drop between the panes, the sidebar and the Drop Stack. Copy by default, or hold **⌘** to move. The **Drop Stack** lets you collect files from multiple folders before moving or copying them together.
- Use **Copy to Other Pane**, **Move to Other Pane**, **Copy to…** or **Move to…** for transfers with progress and conflict handling.
- Rename in place. **File → New File** creates an empty `untitled.txt` and starts inline renaming. **New Folder** starts inline renaming the same way.
- Undo and redo supported renames, moves to Trash, file and folder creation, copies and moves with **⌘Z** and **⇧⌘Z**. Undo can remove a verified new copy from a network or removable volume. If undo encounters an item it cannot process, you can retry it, skip it or stop.
- Use **Delete Immediately…** (**⌥⌘⌫**) for volumes that cannot move files to the Trash. Filetor+ asks for confirmation.
- **Get Info** (**⌘I**) opens Finder’s info window for the selected local items. **Open With** is available in **File** and the context menu. Share via AirDrop, Mail or Messages from the context menu, or use macOS **Services** from the app menu for supported selections.
- Copy paths, reveal items in Finder, open a folder in Terminal, and compress or extract archives.

### File and image tools

- **Batch Rename** previews text replacement, additions and numbering before you apply them.
- **Find Duplicates** groups files by size and checks their contents by checksum. Review the results and move extra copies to the Trash.
- **Compare Folders** shows what is missing or different between the panes by name, size and date. **Synchronize** copies differences in one or both directions. It defaults to copying newer files over older ones and lets you change the direction per file. Replaced files go to the Trash and extra files on either side are preserved.
- **Large Files** lists the biggest files first. **Touch** sets the modification date of selected files to the current time.
- Rotate images left or right and convert them to PNG, JPEG, HEIC, TIFF or WebP.
- **Optimize** limits the longest side without enlarging the image, adjusts quality, converts to sRGB and can strip metadata. It works with JPEG, PNG, HEIC and WebP, with an optional 256-colour palette for PNG. Save a `name-web` copy beside the original or replace the original with Undo available.
- **Strip Metadata** removes EXIF, location and other metadata and saves a `name-clean` copy.

### Projects and Finder tags

- **New Project Folder** makes a folder tree from a Design project, Web project or Empty template. Choose which subfolders to create, rename them and save your own templates.
- **Archive Project** creates and verifies a dated ZIP next to the project or in a folder you choose. It can move the original project to the Trash after verifying the archive.
- Add, create or remove Finder tags from the context menu. Show them in the **Tags** column and click a tag in the sidebar to see matching files. Folder-based tag searches can scan mounted network drives and cloud folders without relying on Spotlight.

### Sort Downloads

- The optional sorter is off by default. It organizes existing and incoming files in Downloads or any folder you add, including folders on external disks. A disconnected folder is picked up when its disk returns.
- Built-in categories include Images, Documents, Archives, Installers, Video, Audio, 3D Models, Fonts, Design and Scripts. In **Settings → Sorting**, add rules that match a file extension or part of a name and choose its destination. Your rules take precedence.
- The sorter waits for incomplete downloads, preserves existing files and offers Undo after a move.

## Search

Press **⌘F** to focus the toolbar search field. Type a name to filter the active pane, or click the magnifying glass to open **Search Options**. Choose the current folder, include subfolders, or search **This Mac** with Spotlight.

![Search Options over a pane showing matching files](docs/filetor-plus-search.png)

- Turn on **By contents** to search inside files using the same text field. Filetor+ uses Spotlight for indexed contents and can also scan plain-text files in a folder search.
- Combine the text with extensions, modification dates, sizes, multiple Finder tags or file kinds such as images, design files, PDFs, documents, video and folders. The active pane shows the results and applied filters. When searching subfolders, the **Folder** column shows where each match lives, and **Stop** ends the scan.
- **Recent Searches** recalls named queries with their filters and scope. Use **Save** in Search Options to add a reusable search to the sidebar, or start with **+** beside **Searches** to choose a folder and build a search from scratch.
- Press **Return** to focus the results. By default, **Esc** clears the search when the text field has focus and stops a running search from the results pane. **⌘↑** exits the results and returns to the folder.

### AI Search

AI Search is optional and off by default. In **Settings → AI Search**, choose a local model through [Ollama](https://ollama.com) or an OpenAI-compatible provider. Type a request such as “PDFs larger than 5 MB” or “images from last month” and click the sparkles. The model fills in the same filters available in Search Options, and Filetor+ runs the search.

Use the microphone to dictate a query with Apple speech recognition in a supported system language. The text appears in the toolbar and dictation stops after a pause.

## Network connections

Use **Locations → Connections → +** to create a connection. Save it with a name so you can reopen it from the sidebar, or use **Go → Save Connection…** from an open connection. Add a remote folder to **Favorites** to reopen that folder directly.

<img src="docs/filetor-plus-connections.png" alt="Connection editor showing options for an S3-compatible endpoint" width="520">

| Protocol | How Filetor+ connects |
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

Assign shortcuts to individual Favorites, recent folders, saved searches and tags. Actions such as **Focus Left Pane** and **Focus Right Pane** can also have their own bindings.

![Shortcuts editor with multiple bindings for navigation actions](docs/filetor-plus-shortcuts.png)

**⌘K** opens the **Actions** palette. Search for file operations, image and archive tools, project actions, server connections, tabs, panes and settings. The palette dims commands that are unavailable for the current selection. It shows assigned shortcuts and runs the selected command with **Return**. Configured shortcuts also appear in the relevant app menus.

<img src="docs/filetor-plus-actions.png" alt="Actions palette with file commands and their shortcuts" width="640">

## Customizable toolbar

Open **View → Customize Toolbar…** or use **Settings → Window**. Click buttons to add or remove them, or drag them in and out. Drag buttons within the toolbar to reorder them, choose **Icon and Text** to show their names, or use **Restore Defaults** to bring back the original set.

## Settings

- **General** controls launch at login, startup pane layout, hidden files and automatic update checks.
- **Appearance** offers Light, Dark or Auto, seven accent colours plus the system accent, and text sizes from S to Turbo. It also controls folder styles and colours.
- **Rows** controls icon and row size with one slider, alternating row colours, folders first, folder-size calculation, file extensions and previews.
- **Window** controls the status line with item count and free space, which sidebar sections are shown, the info panel and toolbar customization.
- **Shortcuts** manages bindings. **Sorting** controls watched folders and rules. **Folder Access** shows the Full Disk Access status and opens System Settings.
- **AI Search** lets you select Off, Local or Other, configure the endpoint, key and model, and test the connection. **About** shows the installed version and project links.

## Requirements and download

Requires **macOS 14.6 or later**.

Published builds are listed under [Releases](https://github.com/anteo/filetor-plus/releases). Download `Filetor+.zip`, unzip it and move `Filetor+.app` to Applications. See the [changelog](CHANGELOG.md) for what changed.

After installing a version with Sparkle, use **Settings → General → Updates** to check manually or enable automatic download and installation. With automatic installation enabled, updates normally finish installing when you quit Filetor+.

The download is not notarized. If macOS blocks the first launch, use **Open Anyway** under **System Settings → Privacy & Security** after trying to open the app.

**Full Disk Access** is optional. Manage it under **System Settings → Privacy & Security → Full Disk Access**. Filetor+ shows the current status in **Settings → Folder Access**.

## Build from source

1. Clone the repository.
2. Open `Filetor.xcodeproj` and select the **Filetor** scheme in Xcode.
3. Use **Product → Run** (⌘R). Use **Product → Test** (⌘U) to run `FiletorTests`.

Run `make install` to build and install a Debug copy to `/Applications/Filetor+.app`.

## Publish a release

From a clean `local` branch, add the release notes under `## Unreleased` in the changelog and run `make release VERSION=patch` (or use `minor`, `major`, or an explicit higher version). If a release was interrupted after its version commit, rerun `make release` without `VERSION` to resume it.

The release command increments the build number on a version bump, signs the ZIP and the Sparkle appcast, and uploads both to the GitHub release draft before making it public. Installed copies read `appcast.xml` from the latest GitHub release.

Signing uses the Sparkle key in the macOS login keychain under account `com.anteo.Filetor`. Keep a secure backup of that key and import it into the login keychain on a new release machine. Use Sparkle’s [key export and import tools](https://sparkle-project.org/documentation/#eddsa-ed25519-signatures) with `--account com.anteo.Filetor`.

## Privacy

Filetor+ does not collect usage analytics. You can turn off automatic update checks in **Settings → General**. Local server discovery runs while **Network** is open in a pane. When you open a remote connection, browsing and transfer requests go to that server.

During AI Search, the chosen model receives the query and the current date as part of the instructions. The file search itself runs separately without sending file listings or contents to the model. The API key is stored in the macOS Keychain.

## Licence and credits

MIT. See [LICENSE](LICENSE). Original Filetor copyright © 2026 David Praznik.

- [libwebp](https://chromium.googlesource.com/webm/libwebp) (BSD 3-Clause) for WebP encoding.
