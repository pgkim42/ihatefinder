# IHateFinder user guide

[한국어](guide.ko.md) | [Back to the README](../README.md)

How the commands, shortcuts, and settings work. Menu names are shown in Korean, as they appear in the app, with a translation where they first appear. The menus are **파일** (File), **편집** (Edit), **이동** (Go), **보기** (View), and **창** (Window).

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

The Trash and iCloud Drive can need **Full Disk Access**. When you open one of them without that access, the app offers to open **System Settings > Privacy & Security > Full Disk Access**. Turn on IHateFinder there and reopen the app. A new build of this ad-hoc signed app can need the access again. If you build it yourself, you can keep the access by signing with a certificate from your keychain, as in `make run SIGN="Apple Development"`.

## Browse folders

The **focused list** receives keyboard commands and file operations. Click a list or its path field to give it focus. Menus, buttons, and shortcuts are available under the same conditions. Shortcuts also work while a Korean input source is on.

### Move around

| Shortcut | Action |
|---|---|
| Return, Command-Down Arrow, or Command-O | Open the selection. |
| Command-Return or Control-Return | Open the selected folders in tabs behind this one. A Command-double-click and a click with the wheel button do the same. |
| Backspace (Delete on a Mac keyboard), Command-[, or Option-Left Arrow | Go back. |
| Command-] or Option-Right Arrow | Go forward. |
| Command-Up Arrow or Option-Up Arrow | Open the parent folder and select the folder you left. |
| Command-Shift-H, D, O, U | Go to the home folder, Desktop, Documents, Applications. |
| Command-Option-L | Go to Downloads. |
| Command-R, Control-R, or F5 | Refresh. While two lists are shown, F5 copies to the other list instead. |

On a Mac keyboard, hold **fn** for keys such as F2 and F5. To do without it, turn on **Use F1, F2, etc. keys as standard function keys** in **System Settings > Keyboard > Keyboard Shortcuts… > Function Keys**, or use these keys instead:

| To do this | Without fn |
|---|---|
| Rename (F2) | Shift-Return |
| Filter (F3) | Command-F |
| Address bar (F4) | Command-L |
| Refresh (F5) | Command-R |
| Copy or move to the other list (F5, F6) | Option-5, Option-6 |
| Full screen (F11) | Control-Command-F |

At first, macOS uses F11 to show the Desktop. To use it here, turn off **Show Desktop** under **Mission Control** in the same **Keyboard Shortcuts…**.

Back and Forward restore the selection, scroll position, and filter for each visit. The back and forward buttons of a mouse and a sideways swipe on a trackpad work too. Right-click the toolbar's back or forward button for a list of the folders you visited. **최근 폴더** (Recent Folders) in the **이동** menu holds the last 20 folders you opened.

Opening one folder enters it. Files open in their default apps. When you open several selected items at once, each folder among them opens in a tab behind. The app asks before opening more than 20 files or 10 folders. A symbolic link or Finder alias to a folder opens that folder in the same list. To look inside a package such as an app, choose **패키지 내용 보기** (Show Package Contents).

If the folder you are viewing is renamed or moved, the list follows it. If you move it to the Trash here, the list goes to the closest folder above it that is left.

### Address bar

Click the empty space next to the path in the toolbar, or press Command-L, Control-L, Option-D, F4, or Command-Shift-G. Type a path and press Return.

- The path of a file opens its folder and selects the file. For a hidden file, hidden items are turned on as well.
- `~`, `$HOME`, and `%USERPROFILE%` mean your home folder. You can also paste quoted paths, `file://` addresses, and paths copied from Terminal such as `My\ Folder`.
- If there is nothing at the path, the app says why and waits for you to correct it.
- `smb://server/share` or `\\server\share` connects to a server. **서버에 연결…** (Connect to Server, Command-K) fills in the last address you used and suggests the other servers you have connected to.
- `cmd` or `terminal` opens a terminal in the current folder.

As you type, matching subfolders and recent folders appear as suggestions. Pick one with the arrow keys, or press Tab to complete the path. Esc closes the suggestions; press it again to cancel.

Click a folder name in the toolbar to jump to that location. You can also drop items on it. Right-click it for the folder's menu and its subfolders. The empty space next to the names is part of the title bar: drag it to move the window, and double-click it to fill the screen.

### Sidebar

The sidebar holds your favorites, common places, and connected disks. Click the arrow before a folder to see its subfolders without leaving the folder you are in. Click a folder name to open it in the focused list. The free space of the current disk is shown at the bottom.

Drag the edge to change its width. Control-Command-S hides or shows the sidebar. Control-Shift-E opens the sidebar down to the current folder and moves the keyboard focus there. Press Tab or Esc to go back to the list. To open the sidebar that far on every visit, turn on **사이드바가 현재 폴더 따라가기** (Sidebar Follows Current Folder) in the **보기** menu. While one list is shown, Tab moves from the list to the sidebar. Choose a folder there with the arrow keys or by typing, and press Return to open it.

**응용 프로그램** (Applications) also lists the apps that come with macOS, which are stored in `/System/Applications`.

**iCloud Drive** appears when this Mac uses it, and so do services connected to macOS, such as OneDrive, Google Drive, and Dropbox. Symbols next to names show items that are only in iCloud, downloading, or uploading. Right-click an item to download it now (**지금 내려받기**) or to remove its local copy (**내려받은 항목 제거**). Selecting an item does not download it; opening it, copying it, or previewing it with Space does. The per-app folders that Finder adds to iCloud Drive are not shown.

External disks, disk images, and network disks have an eject button. **꺼내기** (Eject) is also in their right-click menu. It ejects every volume on the same device. If a disk is in use, the app says which app is using it and leaves it connected.

### Favorites

1. Open a folder in the focused list.
2. Choose **현재 폴더를 즐겨찾기에 추가** (Add Current Folder to Favorites) in the **파일** menu or in the right-click menu of empty space. To add folders you have selected, choose **선택한 폴더를 즐겨찾기에 추가** (Add Selected Folders to Favorites) in the **파일** menu or **즐겨찾기에 추가** (Add to Favorites) in the right-click menu.
3. Click the new favorite in the sidebar to open that folder.

You can also drag folders to **즐겨찾기** (Favorites) in the sidebar, and drag favorites to reorder them. Right-click a favorite to remove it or move it up or down. Changes appear in other open windows and remain after restart.

Removing a favorite does not change the folder. Favorites store paths; they do not track folders moved or renamed by another app.

### List and grid

Click a column header to sort by it, and click again to reverse the order. Folders always come before files. To mix them, turn off **폴더를 항상 위에** (Folders Always on Top) under **정렬 기준** (Sort By) in the **보기** menu.

Right-click the header to choose the columns, which include date created and date added. Drag a header to reorder the columns, drag an edge to change a width, and double-click an edge to fit the contents. **폴더 크기 계산** (Calculate Folder Sizes) in the same menu adds up every folder in the list in the background. It is off at first.

| Shortcut | View |
|---|---|
| Control-Shift-1, 2, 3, 4 | Huge, large, medium, or small pictures |
| Control-Shift-6 | Details list |
| Command-plus, Command-minus, Control-wheel, or a pinch | One step larger or smaller. The smallest step is the details list. |
| Command-Shift-period | Show or hide hidden items. |

The grid works like the list: select, open, rename, drag, and type a name to find it. Pictures come in six sizes. Each list keeps its own view. All windows share the columns and the picture size.

Type the beginning of a name while the list has focus to select a matching item. For Hangul names, initial consonants are enough.

### Filter or search

| Shortcut | Scope |
|---|---|
| Command-F, Control-F, Control-E, or F3 | Filter names in the current folder. |
| Command-Shift-F or Control-Shift-F | Search names in the current folder and its subfolders. |
| Command-Option-F or Control-Option-F | Search the whole Mac with Spotlight. |

The filter and the subfolder search match names by the same rules.

| Type | To find |
|---|---|
| `report 2026` | Names that contain both words, in any order |
| `"final report"` | Names that contain the phrase with its space |
| `*.pdf`, `IMG_????.*` | Whole names, with their extension, that fit the pattern. `*` stands for any number of characters and `?` for one. |
| `ext:pdf` | Files with the extension pdf |
| `ㅂㄱㅅ` | Hangul names with these initial consonants |

A subfolder search shows results as it finds them. Each result shows its original location, and you can sort by it. Right-click a result and choose **원래 폴더에서 보기** (Show in Its Folder) to open its folder and select it. You can open items, move them, and send them to the Trash right from the results. They are not one folder, so you cannot create or paste items there, but you can right-click a folder among them to paste into it. The search does not look inside app packages or follow symbolic links.

To search the whole Mac, choose **내 Mac** (My Mac) next to the search field. It finds items that contain every word, in their names or contents. Narrow the results by kind and date, or search names only. **이 폴더 안** (In This Folder) looks only in the folder you were in and below it. The asterisks, question marks, quotes, `ext:`, and initial consonants from the table do not work here. Up to 1,000 results are shown. Places that Spotlight does not index are not found. Hidden items are found only while hidden items are shown, and only if Spotlight has indexed them. Use the subfolder search for whatever is not indexed.

Press Return or Down Arrow in either field to go to the list. Press Esc to clear the filter or leave the search. Changes in the folder do not restart a search; Refresh searches again. If subfolders cannot be read, the other results remain visible and the status text at the bottom of the window says how many were skipped. Rest the pointer on it to see where and why.

### Two lists, tabs, and windows

Choose **양쪽 창** (Two Lists) in the **보기** menu or use the toolbar button to show a second list. Each list has its own folder and navigation history. F5 or Option-5 copies the selection to the other list; F6 or Option-6 moves it. Tab goes to the other list.

| Shortcut | Action |
|---|---|
| Command-T or Control-T | Open a tab. |
| Command-N or Control-N | Open a window. |
| Command-1–9 or Control-1–9 | Go to the tab with that number. 9 is the last tab. |
| Control-Tab, Control-Shift-Tab | Go to the next or previous tab. |
| Command-W, Control-W, or Control-F4 | Close the current tab. |
| Command-Shift-W or Option-F4 | Close the window with all its tabs, like the red button. |
| Command-Shift-T or Control-Shift-T | Reopen the tab you closed last. |
| F11 or Control-Command-F | Turn full screen on or off. |

New tabs and windows start in the current folder. You can also right-click a folder and choose **새 탭에서 열기** (Open in New Tab) or **새 창에서 열기** (Open in New Window). Drag a tab out to make it a window.

Each tab has its own lists, selection, and queue of file operations. All windows share the clipboard, favorites, and undo history. They also share the columns, the picture size, folders on top, the sidebar, and the preview panel. Sorting and the grid are set for each list, and hidden items for each tab.

Closing the last window quits the app. Finish or cancel file operations before closing their tab or quitting.

## Inspect files

| Command | Action |
|---|---|
| Space or Command-Y | Open or close Quick Look for the selection. In the menu it is **미리보기 (Space)** (Preview). |
| Option-P | Show or hide the preview panel. |
| Option-Return or Command-I | Show information about the selection. |

While Quick Look is open, the arrow keys go on to the next item, and you can open items, rename them, or move them to the Trash. While you page through several selected items, shortcuts apply only to the one on screen, even Command-C and Command-X. Esc closes Quick Look.

The preview panel appears on the right while one list is shown. It stays hidden in a narrow or low window.

The info sheet shows the name, kind, size, dates, path, and permissions. A folder's contents are added up for its size. With several items selected it shows their total size, and with none selected it describes the current folder. **잠금** (Locked) protects an item from being changed or deleted.

In the list, the sizes of apps and other packages come from Spotlight; `—` means Spotlight has no record.

## Work with files

### Select, create, and rename

| Shortcut or mouse action | Result |
|---|---|
| Command-A or Control-A | Select all visible items. |
| Command-Shift-A | Select nothing. |
| Command-Option-A | Invert the selection. |
| Shift-click or Shift-arrow | Select a range. |
| Command-click or Control-click | Add or remove one item from the selection. |
| Drag from empty space | Select the items you pass. In the details list, everything to the right of a name counts as empty, including dates and sizes. An item that is already selected can be dragged from anywhere. |
| Right-click, two-finger tap, or Shift-F10 | Open the context menu. |
| F2 or Shift-Return | Rename the selection. |
| Command-Shift-N or Control-Shift-N | Create a folder and start editing its name. |
| Command-Option-N or Control-Option-N | Create an empty text file and start editing its name. |
| Control-Command-N | Put the selected items into a new folder. |
| Command-D | Duplicate the selection. |

Control-click changes the selection; it does not open the menu. When you start to rename a file, its name is selected without the extension. Press Tab to accept the name and go on to the next item. The app asks before it changes an extension.

Select several items and press F2 to rename them together. You can number them, replace text, or add text before or after the names. All new names are shown first, and nothing is renamed while one of them clashes or cannot be used.

Right-click the list for **새로 만들기** (New), which creates items in the current folder. Documents you use often can be templates there: choose **템플릿 폴더 열기** (Open Template Folder) and put files in that folder.

### Copy, move, and drag

| Shortcut | Action |
|---|---|
| Command-C, then Command-V | Copy the selection into the focused list's folder. |
| Command-X, then Command-V | Move the selection into the focused list's folder. |
| Esc in the list | Close the filter or search, if there is one. Otherwise cancel a cut; the clipboard still contains the files for copying. |
| Command-Shift-C or Control-Shift-C | Copy the paths of the selection as text. |
| F5 or Option-5 | With two lists, copy to the other list. |
| F6 or Option-6 | With two lists, move to the other list. |

Finder and IHateFinder use the system file clipboard. Files copied from another app are pasted as copies, not moves. A screenshot or a picture copied from the web is pasted as a PNG file. To paste into a folder of the list, right-click it.

Drag items onto a folder, the other list, the sidebar, or a folder in the toolbar. On the same disk, the default action is a move. Across disks, it is a copy. Hold Control or Option to copy, or Shift or Command to move. Dragging from this app to another one always copies. You can also drag in attachments from Mail and pictures from Photos.

Copying an item into its own folder makes a numbered duplicate without asking. If a name is already in use in another folder, choose one option:

- **합치기** (Merge): put the contents of both folders into one. Files with the same name are asked about only when their contents differ. This is offered when both items are folders.
- **둘 다 유지** (Keep both): give the incoming item a numbered name.
- **바꾸기** (Replace): replace the destination item and send the old item to the Trash. A folder is replaced as a whole. On a disk without a Trash, the old item stays next to the new one with a numbered name, and the app says so.
- **건너뛰기** (Skip): leave that item unchanged.
- **전체 작업 취소** (Cancel all): keep completed items and stop the rest.

The conflict dialog shows a picture, the path, type, size, and modification time of both items, and marks the larger and the newer one. Turn on **남은 파일에도 모두 적용** (Apply to All Remaining Files) or **남은 폴더에도 모두 적용** (Apply to All Remaining Folders) to use the same answer for the rest. Files and folders have separate answers.

### Transfer progress and cancellation

During a transfer, the app shows the current item, the item count, the amount moved, the speed, and the time left. The Dock icon shows a progress bar. If the destination lacks space, the app says so before it starts.

You can keep working during a transfer. Long operations such as copies, moves to another disk, and compression run one at a time in each tab, in the order you started them. New items, renaming, moving to the Trash, and moves within a disk do not wait. Items that a running or waiting operation uses cannot be renamed or trashed until it ends. If it copies or compresses them, you can still move them in the same tab, and the move waits for its turn. In another tab, such a move is refused. If it moves them, no other operation can use them until it ends.

An operation that has a question brings its tab or window forward to ask it. While you are editing a name, typing, or have a menu open, it waits until you are done. When there is more than one operation, click **작업 N개** (N Operations) in the status bar to see and cancel each of them. When an operation ends, its results are selected only if you have not gone elsewhere or selected something else.

Click **취소** (Cancel) to cancel. Completed items stay complete. Unfinished copies are cleaned up without changing the original files. If cleanup or recovery fails, the result shows the remaining file locations.

If one item fails, the others go on. The operation stops when the disk is full or disconnected. The result distinguishes completed, skipped, failed, cancelled, and unprocessed items.

Moves to another disk check the original before and after copying, then send it to the Trash. While it is there, its disk gains no free space. If the original or anything in it changed or cannot be verified, or if its disk has no Trash, the original stays in place and the result says where the files are and why. Copying or moving a folder into itself is rejected even through a symbolic link.

Before it moves or renames a locked item or sends it to the Trash, the app asks whether to unlock it. Emptying the Trash and deleting items there for good also delete locked items, without this question.

Where supported, copies on the same APFS volume use clones. These copies initially share data blocks; later edits can require more disk space.

### Trash and undo

Press Command-Delete, fn-Delete, or Control-D to move the selection to the Trash. The Delete key of a Mac keyboard is Backspace, so on its own it goes back. If a disk does not support the Trash, the app reports the problem and deletes nothing.

Click **휴지통** (Trash) in the sidebar to see what is in the Trash, including the Trash of connected disks and of iCloud Drive, with the latest items first. Drag items there to send them to the Trash.

- To put an item back, right-click it and choose **원래 위치로 되돌리기** (Put Back). This also works for items that other apps threw away, if the Trash has a record of where they were.
- To take an item out to another folder, cut and paste it or drag it there.
- To delete only what you selected, press Command-Delete, fn-Delete, or Control-D, or choose **영구히 지우기…** (Delete Forever). The app asks first. You cannot undo this.

Choose **휴지통 비우기…** (Empty Trash) in the **파일** menu, press Command-Shift-Delete, or click **비우기** (Empty) while viewing the Trash to delete its contents. The app shows how many items will be deleted, including hidden ones and those of connected disks and iCloud Drive, and asks first. It deletes only the items it counted. You cannot undo this. There is no command that deletes items outside the Trash for good.

| Shortcut | Action |
|---|---|
| Command-Z or Control-Z | Undo the last file operation. |
| Command-Shift-Z or Control-Y | Redo what you undid. |

You can undo moving to the Trash, putting back, renaming, moving, copying, duplicating, making links, creating items, grouping items into a new folder, pasting a picture, taking in attachments, compressing, and extracting. All windows and tabs share one history of up to 50 operations. It survives closing a tab and is gone when the app quits.

Undo does not overwrite an occupied path. If a path conflict or missing parent folder blocks an item, nothing changes for that item and it stays at the top of the history. Resolve the problem and press Command-Z again, or discard that entry in the result dialog.

Undoing a move across disks keeps edits made after the move. If the app cannot verify an item, or the path now contains a different item, it skips that item and explains why.

### Archives

Double-click an archive to extract it into the same folder. The app opens zip, 7z, rar, tar, gz, and similar archives. If there are several items inside, they go into a folder named after the archive. It asks for the password of a protected ZIP file; protected 7z and rar files cannot be extracted. It also reads Korean names in ZIP files made by older Windows programs. If another app is your default for archives, a double-click opens that app instead. **압축 풀기** (Extract) in the right-click menu still extracts with this app. Take an archive out of the Trash before you extract it.

**압축** (Compress) makes one ZIP file from the selection, next to it. Hangul names stay intact on Windows, and no `.DS_Store` files are included.

You can cancel both, or undo them afterward. Neither overwrites existing files.

### Other file commands

The right-click menu also provides:

- **다른 앱으로 열기** (Open With): choose an app that can open the selected items. **항상 이 앱으로 열기** (Always Open With) changes the default app for that type.
- **바로가기 만들기** (Make Link): make a symbolic link in the same folder. To go to where a link leads, right-click it and choose **원본 위치 보기** (Show Original).
- **공유…** (Share) and **AirDrop으로 보내기** (Send with AirDrop): send the selected items with the macOS share menu or AirDrop. Both are also in the **파일** menu.
- **경로 복사** (Copy Path): copy full paths as text. This replaces the clipboard contents and cancels any cut state.
- **터미널에서 열기** (Open in Terminal): open a terminal in the selected folder or the current location. To use another terminal app, choose it under **터미널로 쓸 앱** (Terminal App) in the app menu.

**Finder에서 열기** (Open in Finder) in the **파일** menu opens the one selected folder, or the current folder, in Finder. Use it for the things IHateFinder does not do.

If Open, Open With, or Open in Terminal fails, the app shows the affected path and the reason.

### Control-key alternatives

When the list has focus, Control works with these keys:

- C, X, V, A, Z, Y, D, L, F, E, N, T, W, R, the digits, Return, Tab, F4
- With Shift: Z, C, N, E, F, T, Tab, period, 1–6
- With Option: N, F

Control-D moves the selection to the Trash. Control-Y and Control-Shift-Z redo.

In a text field, Command and Control both support C, X, V, A, and Z. Command-Shift-Z, Control-Shift-Z, and Control-Y redo typing. Home and End go to the beginning and end of the line. The same keys work in the sheets that rename several items or ask for an archive's password.

## Folder updates and restart

Folder reads run in the background. Changes made by other apps refresh the list. Existing selections remain on the same files; deleted files leave the selection.

On restart, the app reopens every window and tab that was open when you quit, with their positions and sizes. Each tab keeps its two folder paths, sort settings, hidden-item settings, view, and two-list setting. If a window's screen is no longer connected, it opens in the middle.

If a saved folder is unavailable, the app tries your home folder, then the temporary folder. It shows the failed path and the reason. Cut state, transfers, and the undo history are not restored.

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

A request to show an item opens its folder and selects the item. It uses the tab that already shows that folder, or opens a new one next to the current tab, and leaves the folder you were in alone.

Without this setup you can still open folders here: choose **IHateFinder에서 열기** (Open in IHateFinder) in the Services menu of another app, drop a folder or file on the IHateFinder icon in the Dock, or run `open -a IHateFinder .` in Terminal.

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
