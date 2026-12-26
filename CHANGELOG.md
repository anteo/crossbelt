# Changelog

## Unreleased

- Gallery View preloads nearby photos from mounted network volumes. Quick Look also reads nearby photos ahead of time when you browse with the space bar. [Crossbelt `939eb85`](https://github.com/anteo/crossbelt/commit/939eb85d9f3cf704a9ee4054f77ab96f20d4edcb)

- Gallery View reuses the same Quick Look viewer as you browse files. [Crossbelt `6aa477a`](https://github.com/anteo/crossbelt/commit/6aa477a96e0c77bdfb4e9a152e80589aa653a0de)

- Opening Gallery View expands the active pane. The split returns when you leave Gallery View, and you can bring back the second pane at any time from the View menu or toolbar. [Crossbelt `4f0bc5f`](https://github.com/anteo/crossbelt/commit/4f0bc5fafbea298909a8d9af2e05bf7123b13a48)

## 2.1.0

### Improvements

- File previews in list and icon views have rounded corners and a subtle shadow. Square text previews appear on a portrait page, while other previews keep their proportions. [Crossbelt `50f465a`](https://github.com/anteo/crossbelt/commit/50f465a92ad9aec75554074a08e07330b459c105)

- Clearing Drop Stack and removing items from it use the same **Undo** and **Redo** history as file operations. **Clear** closes an unpinned stack. [Crossbelt `4294db5`](https://github.com/anteo/crossbelt/commit/4294db5ec3836b576ae6a6ce80ba5aa0084d7930), [Crossbelt `8b1041c`](https://github.com/anteo/crossbelt/commit/8b1041cc862aa562935cb91a4219d7a5e837368f)

- Drop Stack remembers where you scrolled when you close and reopen it. [Crossbelt `4294db5`](https://github.com/anteo/crossbelt/commit/4294db5ec3836b576ae6a6ce80ba5aa0084d7930)

- An unpinned Drop Stack closes after a successful copy or move from the stack. Moved items leave the stack, and Undo of a move restores the entries alongside the original files. [Crossbelt `4294db5`](https://github.com/anteo/crossbelt/commit/4294db5ec3836b576ae6a6ce80ba5aa0084d7930), [Crossbelt `8b1041c`](https://github.com/anteo/crossbelt/commit/8b1041cc862aa562935cb91a4219d7a5e837368f)

- Adding files focuses Drop Stack, selects the added items, and scrolls to show them. [Crossbelt `4294db5`](https://github.com/anteo/crossbelt/commit/4294db5ec3836b576ae6a6ce80ba5aa0084d7930)

- Tab keeps focus in the file list when only one pane is visible. [Crossbelt `489dae1`](https://github.com/anteo/crossbelt/commit/489dae142e249665e2923719cb303c0ca8f882a9)

- The Network server list uses the selected Crossbelt accent for highlighted rows. [Crossbelt `0fae69c`](https://github.com/anteo/crossbelt/commit/0fae69cc1a902a17dcc9fc802b33469e80ab540b)

- Drag the Drop Stack and Transfers panels by their headers, including outside the Crossbelt window. Pin either panel to keep it open until you close it with its close button. Both panels return to their default positions when reopened. [Crossbelt `8b1041c`](https://github.com/anteo/crossbelt/commit/8b1041cc862aa562935cb91a4219d7a5e837368f)

- Customize the Transfers toolbar button and see active operations and errors at a glance. Open Transfers from the View menu at any time, including when there are no active transfers. [Crossbelt `0b002e6`](https://github.com/anteo/crossbelt/commit/0b002e68889d6f46014a01d1d735f004658c9348)

- Transfer rows show the file icon and status, with error details spanning the space below the file path. [Crossbelt `d1f1a80`](https://github.com/anteo/crossbelt/commit/d1f1a80b985cc1f71fce2077f56c62028ea14467)

- Customize Toolbar now lists built-in controls only. Saved layouts drop external actions and keep the order of the remaining buttons. [Crossbelt `e782214`](https://github.com/anteo/crossbelt/commit/e782214198d240c7b3d424d1aa1502376636759f)

- Use the icon-size slider in Gallery View to resize the thumbnail strip. Gallery View and Icons share the same saved size. [Crossbelt `97da754`](https://github.com/anteo/crossbelt/commit/97da754ac471fdd5f96a011da2571b48c65694c2)

- Choose which columns to show in Flat View and click a column heading to sort, just as in List View. [Crossbelt `68be3e7`](https://github.com/anteo/crossbelt/commit/68be3e758d557f22b0783e9083c47b0d9f383a08)

### Adapted from upstream Filetor 1.5.1

- Keep floating panel backgrounds inside their rounded corners. [Crossbelt `3e2af9f`](https://github.com/anteo/crossbelt/commit/3e2af9fe2d42573bdc8d6524ca1d9d2c61ddff81), [Filetor `7d2c164`](https://github.com/davidpraznik/Filetor/commit/7d2c16480507d09a315e931d97685e51ff2ac4f1)

- Choose **Like Finder** in **Settings → General** to move dragged files within a volume and copy them between volumes. [Crossbelt `528cc9e`](https://github.com/anteo/crossbelt/commit/528cc9e86c3b92a290d9734e6273e4ae379931cf), [Filetor `23e94a9`](https://github.com/davidpraznik/Filetor/commit/23e94a93a752601a63965f5c3b1c61fc10be73d0)

### Adapted from upstream Filetor 1.6.1

- Describe what the AI Search model receives in Settings and remove the unused file-content switch. [Crossbelt `59023e0`](https://github.com/anteo/crossbelt/commit/59023e0debbbaafef42a6cf130df6494729733ac), [Filetor `99b3fdd`](https://github.com/davidpraznik/Filetor/commit/99b3fdd75534e67b8e8217541baf80bca5043479)

### Adapted from upstream Filetor 1.7.0

- Use **Flat View** to list files in the current folder and its subfolders together. The **Folder** column shows each file’s location relative to the current folder. [Crossbelt `065f44d`](https://github.com/anteo/crossbelt/commit/065f44dc86bba88c3a4d6d7333df80b7094624ae), [Filetor `8b84591`](https://github.com/davidpraznik/Filetor/commit/8b84591a8d2524122275f008c3baa37bca0a78e0)

- Use **Gallery View** to preview a selected file above a strip of thumbnails. Use the left and right arrow keys to browse. [Crossbelt `8f475e9`](https://github.com/anteo/crossbelt/commit/8f475e9303b62458c6479900a2da9098a17f26f1), [Filetor `f284ef1`](https://github.com/davidpraznik/Filetor/commit/f284ef1f937e6c93b7ac441d3020a1a5be720b3d)

- **Drop Stack** opens below its toolbar button when you drag files. The button shows the number of collected files and reopens the stack after you close it. [Crossbelt `b988ead`](https://github.com/anteo/crossbelt/commit/b988eadf6b1ca0a24cef1e2700c56af2d01bb073), [Filetor `454e3ce`](https://github.com/davidpraznik/Filetor/commit/454e3ce2e35ceb00c1d1db259b3e18668af26617)

- Animate the Drop Stack toolbar badge as the file count changes. [Crossbelt `8a2c021`](https://github.com/anteo/crossbelt/commit/8a2c021d8ba1cc2ff22a84743c9a5250261d7724), [Filetor `454e3ce`](https://github.com/davidpraznik/Filetor/commit/454e3ce2e35ceb00c1d1db259b3e18668af26617)

## 2.0.0

### Branding

- Filetor+ is now **Crossbelt**, with a new app icon and refreshed branding on the website and in the README.

### Languages

- Crossbelt now supports German, French, Spanish, Brazilian Portuguese, Simplified Chinese, Japanese, and Italian, alongside English and Russian. Choose your interface language in **System Settings → General → Language & Region → Applications**. **Settings → General** in Crossbelt shows the active language.

### Bug fixes

- Fix high CPU usage while idle by reusing each window's model across interface updates. This prevents unnecessary folder reads on local disks and mounted shares.

## 1.6.0

### Features

- In icon view, adjust icon size with the slider or its − and + buttons in the status row beneath the folder path. Filetor+ remembers this size independently of list row height.
- Create scripted **Metadata Sources** and preview the extracted values on selected files. The included **Photo** and **Audio** sources are editable and use the same editor and column settings as custom sources.
- Use `filetor_cli metadata` in External Tools and metadata scripts to stream photo and audio metadata as one JSON result per file. Pass `--fields` to select native fields, or use the fields declared by the source with `--stdin`.
- Add fields from metadata sources as file list columns. Sort by a metadata column as values arrive, and stop reading from the status line below the folder path. Metadata columns and sorting are available for local folders and mounted shares.
- Add metadata conditions in **Search Options** for text, numbers, dates and whether a field has a value. Filter and sort results on local disks and mounted shares, and save the conditions with the search.
- In **Batch Rename**, insert values from configured metadata sources, including custom fields. Existing templates using photo or audio metadata are linked to the included sources.
- Create submenus in **Settings → Context Menu** and move commands, External Tools and separators between them and the main menu. The built-in **Create Link** submenu can be edited in the same list.
- Assign shortcuts to individual settings pages. In **Settings → Shortcuts**, you can also assign Delete without modifiers to **Move to Trash** in file panes.

### Improvements

- Photo and video thumbnails preserve their proportions in icon view. Photo thumbnails also preserve orientation and have rounded corners and a subtle shadow.
- Metadata columns, search and Batch Rename share a background cache. Rows show cached values immediately during scrolling, and new values appear as each file finishes. The pane’s status line shows **Reading metadata…** when column extraction takes longer than 150 ms.
- Keyboard navigation reuses the current row order, keeping arrow keys and Fn-arrow shortcuts responsive in large folders.
- **Search Options** keeps common controls visible and adds other filters through **Add Condition**. Recent searches include searches that contain only conditions and use the same name generator as saved searches. Long labels are shortened in the middle.
- Dropdowns in settings and search use a consistent neutral style.

### Bug fixes

- Start a selection rectangle in the space around or between icons and filenames, including the empty parts of a selected icon’s background. Icons and names are highlighted separately.

### Adapted from upstream Filetor 1.4.1

- Filetor+ remembers the view and sort order for each local folder and restores open column-view branches on launch.
- Enable **Folders** from the sidebar’s context menu or **Settings → Window** to browse the home folder as a tree. The tree reveals the active pane’s folder and remembers expanded branches. The section is hidden by default.
- Use **Settings → Context Menu** to hide optional built-in items. Each external tool can also be hidden from the context menu. Add **Copy to Folder** or **Move to Folder** actions in **External Tools** to transfer selected files to a preset destination with progress and Undo.
- Long Undo and Redo operations appear in Transfers while they run.
- Full Disk Access instructions explain how to add Filetor+ with the **+** button in macOS Privacy & Security settings.

### Adapted from upstream Filetor 1.5.0

- Reorder built-in commands and External Tools together in **Settings → Context Menu**. Change visibility in the same list, add or remove separators, and use **Reset Order** to restore the default layout while keeping visibility settings.
- Use **New Folder with Selection…** to move selected items from the same local folder into a new one with progress and Undo.
- Use **Show Package Contents** to browse an app or another package as a folder.
- From search and tag results, open a selected item's containing folder in the current pane, in a new tab or in a new window. Filetor+ selects the item once the folder loads.
- The sidebar’s **Folders** tree uses Glass icons when Glass is selected in **Settings → Appearance**.
- In **Settings → Rows**, choose where to shorten long filenames and how dates and times appear in the file list. Numeric dates use two digits for both the day and the month. Time can follow the system or use a 24-hour or 12-hour clock. You can show the time with every date and turn **Today** and **Yesterday** on or off.
- Settings adapts its height to the available display space. **About** links to the Filetor+ website.

## 1.5.0

### Features

- **Batch Rename** applies rules in order and previews the original and proposed names alongside conflict warnings. Combine text or regex replacement, text insertion, case changes, numbering, dates and media metadata. Filetor+ remembers the last chain, and you can save named templates for reuse.
- Enable **Metadata** columns from the file list header for capture dates, image dimensions, camera models and audio titles, artists, albums, track numbers and durations. **Reload** reads those values again for the active pane. An SFTP or S3 listing never downloads a file to fill these columns.

### Improvements

- **Open With** lists applications by name and falls back to applications configured in **External Tools** when macOS has no suggestions. A shortcut assigned directly to an application tool also works on files outside its type filter.
- Place **Open With** next to **Open**, and group **Create Link**, **Tags** and **Archive Project** with related context menu actions.

### Bug fixes

- Indent rows according to their position in the expanded folder tree, including when a folder was opened through a different spelling of the same path.

## 1.4.0

### Features

- Press **⌘S** to open **Quick Select** in the active pane. Select or deselect everything, or preview files and folders by name or wildcard pattern and replace, extend or narrow the current selection.
- Search SFTP and S3 folders by name, file type, extension, size or modification date. Combine filters and optionally include subfolders. These searches use metadata and can run with an empty name field. Unreadable folders stay visible with a warning.
- Compare and synchronize folders across local disks, mounted shares, SFTP and S3. Review differences as a folder tree, choose actions for individual files or entire branches, and see the total size by direction.
- Synchronization history tracks previously synchronized copies and remembers manual Skip and copy choices. In **Both ways**, review conflicting edits and choose whether to restore a removed file or move its remaining local copy to Trash.

### Improvements

- File dialogs use the same style for renaming, deletion confirmations and error messages.

### Bug fixes

- **New Folder** asks for a name before creating the folder on S3 and reports when that name is already in use.

### Internal changes

- File operations, archive navigation and editor integration use capabilities reported by storage providers.

## 1.3.0

### Features

#### Archives

- Browse ZIP, TAR (including gzip, bzip2 and xz), 7z and RAR archives directly in a pane. Open individual files or copy them out, including from archives on SFTP and S3. Older solid RAR archives are supported.
- Add, replace or delete entries in writable local ZIP and TAR archives. Save editor changes back into the archive. Filetor+ rewrites each archive once per batch and shows progress in **Transfers**.
- Read password-protected ZIP, 7z and RAR archives. Filetor+ prompts for a password when opening an encrypted listing or accessing an encrypted file, with the option to retry or cancel.

#### File management

- Use **Create Link** in the file context menu to make Finder aliases or symbolic links for selected files and folders in the current or opposite pane. Filetor+ selects the new links in the destination.
- Enable the **Permissions**, **Owner** and **Group** columns from the file list header. The columns support sorting for local and SFTP files. Permissions appear in symbolic and octal form, and SFTP shows numeric owner and group IDs.

### Bug fixes

- Finder aliases and symbolic links to folders now open in the current Filetor+ pane.
- Saving successive edits to the same file inside a ZIP now writes each version in full.

## 1.2.0

### External Tools

- Add tools that open files in an application or run a shell script. Filter tools by extension or MIME type and launch them from the file context menu, the Actions palette or a custom shortcut.
- Use **Edit File** (**⌘E**) with your preferred editors and scripts. Matching file-type filters take priority, and list order breaks ties.
- Pass folders, selected files or temporary selection lists from either pane. Edit shared script helpers, use syntax highlighting and automatic indentation, and see script errors in a dedicated output window.
- Edit the bundled presets for image conversion, rotation, compression and decompression. **Strip Metadata** uses ExifTool to create a clean copy. Decompression avoids duplicate nesting when an archive already contains a matching top-level folder.

### File management and search

- Compare folders and synchronize differences from the same window. Review the proposed changes and choose which direction to copy each file.
- Find duplicates in grouped results and move selected copies across groups to the Trash in one action.
- Save reusable folder searches in the sidebar. The built-in **Large Files** search lists the biggest files first.
- Use **Clone Pane** to open the current folder in the other pane.
- Keep both folder headers aligned by showing both tab bars when either pane has multiple tabs.

### Settings and updates

- Check for and install updates from **Settings → General**. You can enable automatic downloads and installation when you quit Filetor+.
- Open individual settings pages from the Actions palette. The selection highlight stays visible on unavailable commands while you browse.
- Filetor+ supports multiple interface languages and follows the app language set in macOS. English and Russian are available.
- Related appearance settings are grouped after **General**, and scrollbars leave room for the controls beside them.

## 1.1.0

### Browsing and search

- Type a file or folder name directly in a pane to select a match. The quick search indicator shows the query and match count. Use Up and Down to browse matches and Return to open one.
- Press Down in the toolbar search field to focus the first result as soon as it appears. Clearing the search also resets Search Subfolders. The field prompts are now **Search** and **Search or ask AI**.
- **Go to…** shows a scrollable list of files and folders as you type, including for relative paths. Command-Up and Command-Down move by a page, and Command-Left and Command-Right jump to either end. Tab completes the highlighted suggestion or a single match. Choosing a file reveals it in its folder.
- **Connect to…** opens the same field with `smb://` already entered. **Browse Network** opens the Network pane, where local servers are discovered while the pane is open.
- Assign Backspace to **Enclosing Folder** in Settings. Shortcut labels now use the same text size as action names.

### Transfers and file operations

- Move Transfers to the sidebar to see overall progress and the current file for each active transfer, with a cancel button on each row. Filetor+ remembers your preferred placement.
- Brief operations finish without flashing the progress UI. Scroll through the full list in the Transfers window and use **Dismiss All** to clear finished entries. A toolbar warning keeps failed transfers accessible.
- Transfer errors show a file icon, path and error message for each failed item. Conflict prompts show both paths and put **Apply to all** alongside the action buttons. Batch Rename and previews also show file paths.
- Completed copies, moves and duplicates select their results in the destination pane when it is still showing the same folder and selection. Trashing or deleting selected files moves selection to an adjacent item.
- In **Settings → General**, turn on **Move files by default on drag and drop** to move files between Filetor+ panes and windows. Hold Command during a drag to switch between Copy and Move.

## 1.0.0

The first Filetor+ release brings together the changes made since the original Filetor 1.3.0.

### Network connections

- Save named SMB, WebDAV, NFS, AFP, SFTP and S3 connections in the sidebar. Add a folder on a connection to Favorites to reopen it directly.
- Browse SFTP servers and S3-compatible storage within Filetor+ without mounting them as disks. SFTP supports passwords and OpenSSH Ed25519 keys. S3 supports custom endpoints, regions, prefixes and path-style addressing. Credentials can be stored in the macOS Keychain.
- Copy and move files across supported locations with progress, cancellation and conflict prompts. Preview remote files or open them in a local editor, with changes uploaded back where supported.
- Rename and delete files and folders over SFTP. On S3, rename individual objects and delete folders recursively. Calculate folder sizes on supported remote locations.

### Search

- Search from the toolbar with Command-F. The active pane shows matching files and the applied filters, with a Folder column for results from subfolders.
- Search by name or file contents. Combine the text with file kind, extensions, dates, size and multiple Finder tags. Use Spotlight for indexed contents or scan plain-text files in a folder.
- Use the same filters for toolbar search, Saved Searches and optional AI Search. AI fills in filters from a typed or dictated request, and the same search engine finds the files.
- Recall named queries with their full filters and scope from Recent Searches, or save them to the sidebar. Stop a running search with Escape or return to the folder with Command-Up.

### Shortcuts, actions and menus

- Edit keyboard shortcuts in Settings. Assign up to three combinations to an action, check for conflicts and restore defaults. Bind keys directly to Favorites, recent folders, Saved Searches, tags and individual panes.
- See current shortcuts in app menus and the Actions palette. Related items are grouped in the File, View, Go and Tools menus. Common display options, such as filename extensions and icon previews, are available directly from View.
- Create an empty text file with New File and rename it in place. New File and New Folder are available from the File menu, the Actions palette and the folder context menu.

### Browsing and layout

- Reorder tabs by dragging and close them with a button that appears on hover. Use rectangle selection in icon and column views and see items become selected as you drag.
- Use Home, End, Page Up and Page Down across the file views. The list keeps the keyboard selection visible while you hold an arrow key. Command-Up selects the folder you just left.
- See the active pane at a glance and view the current location, selection and free space together in the pane header. The toolbar adapts to narrow windows, and the pane divider snaps to the centre.
- Use the Drop Stack to collect files from multiple folders, select the ones to transfer and copy or move them with keyboard shortcuts. The stack can be pinned in the sidebar.

### File operations and reliability

- Undo verified copies on network and removable volumes. When an undo step fails for one item, retry, skip it or stop the operation.
- Protect files that change during a transfer or after replacement. Recover interrupted local file operations and roll back incomplete batch renames where possible.
- Keep row stripes, selections and thumbnails stable during refreshes and keyboard navigation. Load directory metadata, folder sizes and icons in the background to keep browsing responsive.
