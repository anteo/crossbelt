# Changelog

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
