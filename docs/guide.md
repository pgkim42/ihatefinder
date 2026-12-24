# IHateFinder user guide

[한국어](guide.ko.md) | [Back to the README](../README.md)

How the commands, shortcuts, and settings work. Menu names are shown in Korean, as they appear in the app.

- [Install from a DMG](#install-from-a-dmg)
- [Allow access to folders](#allow-access-to-folders)
- [Browse folders](#browse-folders)
- [Inspect files](#inspect-files)
- [Work with files](#work-with-files)
- [Folder updates and restart](#folder-updates-and-restart)
- [Use as the default file viewer](#use-as-the-default-file-viewer)

## Install from a DMG

Download the DMG from the [latest release](https://github.com/pgkim42/ihatefinder/releases/latest), or create one with `make dmg`. The app in it runs on macOS 14 or later, on Apple silicon and Intel Macs.

1. Open the DMG and drag `IHateFinder.app` to `Applications`.
2. Open the app. macOS blocks it the first time because the app has no Apple Developer ID signature.
3. Open **System Settings > Privacy & Security**, choose **Open Anyway** next to IHateFinder, and confirm.

You can also remove the download flag in Terminal instead of steps 2 and 3:

```bash
xattr -dr com.apple.quarantine /Applications/IHateFinder.app
```

After you install a new version, macOS can ask again for access to your folders.

## Allow access to folders

macOS can ask for access to Desktop, Documents, Downloads, or connected disks. Choose **Allow** to browse those locations. If access is denied, the app shows an error and keeps the previous folder open.

The Trash and iCloud Drive can need **Full Disk Access**. When you open one of them without that access, the app offers to open **System Settings > Privacy & Security > Full Disk Access**. Turn on IHateFinder there and reopen the app. A new build of this ad-hoc signed app can need the access again.

## Browse folders

The **focused list** receives keyboard commands and file operations. Click a list or its path field to give it focus.

Buttons above the lists expose New Folder, Cut, Copy, Paste, Rename, Trash, Quick Look, and Search Subfolders. They follow the focused list and enable according to selection and operation state. File actions are disabled during rename; creation and paste buttons are disabled in search results.

| Shortcut | Action |
|---|---|
| Command-L, Control-L, or Option-D | Edit the path. |
| Return in the path field | Open the typed path or the selected folder candidate. |
| Return or Command-Down Arrow in the list | Open the selection. |
| Backspace, Command-[, or Option-Left Arrow | Go back. |
| Command-] or Option-Right Arrow | Go forward. |
| Command-Up Arrow or Option-Up Arrow | Open the parent folder and select the folder you left. |
| Command-Shift-period | Show or hide hidden items. |
| Command-R or Control-R | Refresh the current list and expanded sidebar folders. |

Use `~` for your home folder. The path field lists matching folders as you type. Use the arrow keys to select a candidate, or press Tab to complete the path. Press Return to open it. Esc closes the candidates; press Esc again to cancel path editing.

Back and Forward restore the selection, scroll position, and filter for each visit. Items that no longer exist are not selected.

Expand a sidebar arrow to inspect subfolders without navigating. Click a folder name to open it in the focused list. The tree loads one level at a time in the background and follows the hidden-item setting. It excludes app packages and does not expand symbolic links. A read error appears at the affected location; Refresh retries it.

**응용 프로그램** also lists the apps that come with macOS, which are stored in `/System/Applications`.

**iCloud Drive** appears in the sidebar when this Mac uses it. Symbols next to names show items that are only in iCloud, downloading, or uploading. Right-click an item to download it now (**지금 내려받기**) or to remove its local copy (**내려받은 항목 제거**). Selecting an item does not download it; opening or copying it does. The per-app folders that Finder adds to iCloud Drive are not shown.

External disks, disk images, and network disks have an eject button in the sidebar. **꺼내기** is also in their right-click menu. It ejects every volume on the same device. If a disk is in use, the app says why and leaves it connected.

Type the beginning of a name while the list has focus to select a matching visible item, including filtered lists and search results. Copy and Cut preserve the selection and scroll position.

Return opens one selected folder or all selected files. In a mixed selection, it opens only the files. The app asks before opening more than 20 files. It does not open multiple selected folders together. A symbolic link or Finder alias to a folder opens that folder in the same list.

Click a folder name below the address field to jump to that location. Jumping to an ancestor selects the child folder on the path you left. Clicking the current folder keeps your selection and history.

### Filter or search

| Shortcut | Scope |
|---|---|
| Command-F or F3 | Filter names in the current folder. |
| Command-Shift-F or Control-Shift-F | Search names in the current folder and its subfolders. |
| Command-Option-F or Control-Option-F | Search the whole Mac with Spotlight. |

For a filter, type part of a name. Only matching items stay in the list. The filter does not search subfolders. Its menu command is **이 폴더에서 이름 거르기**.

For a search, choose **하위 폴더에서 이름 검색** or press Command-Shift-F. Results show each item's original location. Right-click a result and choose **원래 폴더에서 보기** to open its folder and select it.

To search the whole Mac, choose **내 Mac** next to the search field. It finds items that contain every word, in their names or contents. Narrow the results by kind and date, or search names only. Up to 1,000 results are shown. Places that Spotlight does not index and hidden items are not found; use the subfolder search for those.

Subfolder search follows the hidden-item setting. If the starting folder is reached through a symbolic link, search uses its real location. It does not follow links found inside that folder or search inside app packages. You can open a result or perform file operations on the original item.

Press Return in either field to return focus to the list. Press Esc to clear the filter or leave the search. A new query replaces the previous search; leaving the search cancels it. Back and Forward restore the search query and selection. Sorting results preserves the selection without searching the file system again. Changes in the folder do not restart a search; Refresh searches again. If a subfolder cannot be read, accessible results remain visible with the skipped locations and reasons.

### Two lists, tabs, and windows

Choose **양쪽 창** in the View menu or use the toolbar button to show a second list. Each list has its own folder and navigation history. F5 copies the selection to the other list; F6 moves it.

Press Command-T or Control-T to open a tab in the same window, or Command-N to open a separate window. Both start in the current folder. Right-click a folder in a list or the sidebar and choose **새 탭에서 열기** to open it in a tab. Control-Tab and Control-Shift-Tab switch tabs. Drag a tab out to make it a window.

Each tab has its own lists, selection, file operations, and undo history. The clipboard and favorites are shared.

Command-W closes the current tab. The red button or Command-Shift-W closes the window with all its tabs. Closing the last window quits the app. Finish or cancel file operations before closing their tab or quitting.

### Favorites

1. Open a folder in the focused list.
2. Choose **현재 폴더를 즐겨찾기에 추가** in the File menu or the right-click menu.
3. Click the new sidebar shortcut to open that folder.

You can also drag folders to **즐겨찾기** in the sidebar, and drag favorites to reorder them.

Right-click a favorite to open it, remove it, or move it up or down. Changes appear in other open windows and remain after restart.

Adding the same path twice creates only one shortcut. Removing a shortcut does not change the folder. Favorites store paths; they do not track folders moved or renamed by another app.

## Inspect files

| Command | Action |
|---|---|
| Space or Command-Y | Open or close Quick Look for the selection. |
| Esc in Quick Look | Close Quick Look. |
| View > **격자 보기** | Show files as large pictures with names. Choose it again to return to the details list. |
| Option-Return | Show information about one selected item. |

The grid works like the list: select, open, rename, drag, and type a name to find it. Each list keeps its own view after restart. Sort either view from the View menu; choosing the current order again reverses it.

The info sheet shows the name, kind, dates, path, and permissions. It also shows a file's size or a folder's immediate item count. It does not calculate the total size of a folder or change permissions. App and other package sizes come from Spotlight; `—` or a missing size means Spotlight has no record.

## Work with files

### Select, create, and rename

| Shortcut or mouse action | Result |
|---|---|
| Command-A | Select all visible items. |
| Shift-click | Select a range. |
| Command-click or Control-click | Add or remove one item from the selection. |
| Right-click or two-finger tap | Open the context menu. |
| F2 | Rename the selected item. |
| Command-Shift-N | Create a folder and start editing its name. |
| Command-Option-N | Create an empty text file and start editing its name. |

Control-click changes the selection; it does not open the menu. While renaming a file, the app selects the name without its extension. Folder names and dotfile names are selected in full.

New items start with the names `새 폴더` and `새 텍스트 문서.txt`. If a name is already in use, the app adds a number.

### Copy, move, and drag

| Shortcut | Action |
|---|---|
| Command-C, then Command-V | Copy the selection into the focused list's folder. |
| Command-X, then Command-V | Move the selection into the focused list's folder. |
| Esc in the list | Cancel a cut after any active filter or search is cleared. The clipboard still contains the files for copying. |
| F5 | Copy to the other list. |
| F6 | Move to the other list. |

F5 and F6 require two visible lists. The same commands are in the Edit menu and the right-click menu, with the destination folder name.

Finder and IHateFinder use the system file clipboard. Files copied from another app are pasted as copies, not moves.

Drag items onto a folder, the other list, or a sidebar folder. On the same disk, the default action is a move. Across disks, it is a copy. Hold Option to copy or Command to move, when the drag source permits that action.

Copying an item into its own folder makes a numbered duplicate without asking. If a name is already in use in another folder, choose one option:

- **바꾸기** (Replace): replace the destination item and send the old item to the Trash. On a disk without a Trash, the old item stays next to the new one with a numbered name, and the app says so.
- **건너뛰기** (Skip): leave that item unchanged.
- **둘 다 유지** (Keep both): give the incoming item a numbered name.

The conflict dialog shows both paths, types, sizes, and modification times. Replacing a folder replaces the whole destination folder; it does not merge contents. You can apply the same choice to the remaining conflicts, or choose **전체 작업 취소** to cancel the transfer while keeping completed items.

### Transfer progress and cancellation

During a transfer, the app shows the current item and item count. It shows byte progress when the amount of data is known. If the destination lacks space, the app says so before it starts.

You can keep working during a transfer. Copies, moves, compression, emptying the Trash, and undo run one at a time in each tab, in the order you started them. New items, renaming, and moving to the Trash do not wait. Items that a running or waiting operation uses cannot be moved, renamed, or trashed until it ends.

When there is more than one operation, click **작업 N개** in the status bar to see and cancel each of them. When an operation ends, its results are selected only if you have not gone elsewhere or selected something else.

Click **취소** to cancel. Completed items stay complete. Unfinished copies are cleaned up without replacing the original files. If cleanup or recovery fails, the result shows the remaining file locations.

If one item fails, the others go on. The operation stops when the disk is full or disconnected. The result distinguishes completed, skipped, failed, cancelled, and unprocessed items.

Moves to another disk check the original before and after copying, then send it to the Trash. While it is there, its disk gains no free space. If the original or anything in it changed or cannot be verified, or if its disk has no Trash, the original stays in place and the result says where the files are and why. Copying or moving a folder into itself is rejected even through a symbolic link.

Locked items cannot be moved, renamed, replaced, or sent to the Trash. The app leaves them as they are and says so; unlock them in Finder first. Emptying the Trash also deletes locked items.

Where supported, copies on the same APFS volume use clones. These copies initially share data blocks; later edits can require more disk space.

### Trash and undo

Press Command-Delete or fn-Delete to move the selection to the Trash. Backspace alone goes back. Emptying the Trash is the only way the app deletes files permanently. If a disk does not support Trash, the app reports the problem instead.

Click **휴지통** in the sidebar to see what is in the Trash, including the Trash of connected disks. Drag items there to send them to the Trash. To take an item out, cut and paste it or drag it to a folder.

Choose **휴지통 비우기** in the File menu, press Command-Shift-Delete, or click **비우기** while viewing the Trash to delete its contents. The app shows how many items will be deleted, including hidden ones and those on connected disks, and asks first. It deletes only the items it counted. You cannot undo this.

Command-Z or Control-Z undoes the last file operation in the current tab. Supported operations are Trash, rename, move, copy, create, and compress. Each tab keeps up to 50 operations. Closing that tab discards its history. Undo waits until running operations end.

Undo does not overwrite an occupied path. If a path conflict or missing parent folder blocks an item, nothing changes for that item and it stays at the top of the undo history. Resolve the problem, then press Command-Z again. Items already restored are not repeated.

Undoing a move across disks keeps edits made after the move. If the app cannot verify an item, or the path now contains a different item, it skips that item and explains why.

File operations have no Redo command. In a text field, Undo and Redo apply to typing instead.

### Other file commands

The right-click menu also provides:

- **다른 앱으로 열기**: choose an app that can open the selected items.
- **압축**: create a ZIP archive from one selected item without overwriting an existing archive. You can cancel the operation or undo it afterward.
- **공유…** and **AirDrop으로 보내기**: send the selected items with the macOS share menu or AirDrop. Both are also in the File menu.
- **경로 복사**: copy full paths as text. This replaces the clipboard contents and cancels any cut state.
- **정보 보기**: open the info sheet for one item.
- **터미널에서 열기**: open Terminal for the selected folder or the current location. For a search result, it uses the original location.

If Open, Open With, or Open in Terminal fails, the app shows the affected path and the reason.

### Control-key alternatives

When the list has focus, Control can replace Command for C, X, V, A, L, F, Z, Shift-N, Option-N, and Shift-period.

In a text field, Command and Control both support C, X, V, A, and Z. Add Shift to Command-Z or Control-Z to redo typing.

## Folder updates and restart

Folder reads run in the background. Changes made by other apps refresh the list. Existing selections remain on the same files; deleted files leave the selection. If the folder you are viewing is renamed or moved, the list follows it.

On restart, the app reopens every window and tab that was open when you quit, with their positions and sizes. Each tab keeps its two folder paths, sort settings, hidden-item settings, and two-list setting. If a window's screen is no longer connected, it opens in the middle.

If a saved folder is unavailable, the app tries your home folder, then the temporary folder. It shows the failed path and the reason. Cut state, transfer jobs, and file undo history are not restored.

## Use as the default file viewer

This optional setup changes macOS settings. IHateFinder does not make these changes itself.

| Request | Opens in |
|---|---|
| "Show in Finder" in another app | IHateFinder |
| Opening a disk | IHateFinder |
| Another app opening a folder | Finder on macOS 26.4 or later, which does not let another app take over folders |
| The Desktop, and the system Open and Save dialogs | Finder and macOS |

Apps that explicitly target Finder still open Finder.

### Set up

1. Put `IHateFinder.app` in `/Applications` and open it once.
2. Send "Show in Finder" requests to IHateFinder:

   ```bash
   defaults write -g NSFileViewer -string study.ihatefinder
   ```

3. Open disks in IHateFinder. If macOS asks which app to use, choose IHateFinder:

   ```bash
   osascript -l JavaScript -e "ObjC.import('CoreServices'); \$.LSSetDefaultRoleHandlerForContentType(\$('public.volume'), 0xFFFFFFFF, \$('study.ihatefinder'))"
   ```

4. Quit and reopen apps that were already running.

A request for a folder opens it in the focused list. A request for a file opens its parent folder and selects the file.

### Open folders too, before macOS 26.4

On macOS 26.4 or later, this command has no effect. On earlier versions, run it, then log out and back in:

```bash
defaults write com.apple.LaunchServices/com.apple.launchservices.secure LSHandlers -array-add '{LSHandlerContentType="public.folder";LSHandlerRoleAll="study.ihatefinder";}'
```

### Return to Finder

1. Remove the file-viewer setting:

   ```bash
   defaults delete -g NSFileViewer
   ```

2. Open disks in Finder again. When macOS asks, choose Finder:

   ```bash
   osascript -l JavaScript -e "ObjC.import('CoreServices'); \$.LSSetDefaultRoleHandlerForContentType(\$('public.volume'), 0xFFFFFFFF, \$('com.apple.finder'))"
   ```

If you also ran the folder command, remove its entry:

1. Show the entries:

   ```bash
   /usr/libexec/PlistBuddy -c "Print :LSHandlers" ~/Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist
   ```

2. Find the entry with `LSHandlerContentType = public.folder` and `LSHandlerRoleAll = study.ihatefinder`. Its index starts at 0.
3. Remove that entry. Replace `<index>` with its index:

   ```bash
   /usr/libexec/PlistBuddy -c "Delete :LSHandlers:<index>" ~/Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist
   ```

4. Log out and back in, or restart the Mac.

Remove only matching IHateFinder entries. If there is more than one, remove them from the highest index to the lowest.
