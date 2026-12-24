<div align="center">

<img src="docs/images/icon.webp" width="128" alt="">

# IHateFinder

**A file manager for macOS, for hands that learned on Windows Explorer.**

![macOS 14 or later](https://img.shields.io/badge/macOS-14%2B-5B4BC4?style=flat-square) ![Swift 6](https://img.shields.io/badge/Swift-6-5B4BC4?style=flat-square) ![AppKit](https://img.shields.io/badge/UI-AppKit-5B4BC4?style=flat-square) ![No dependencies](https://img.shields.io/badge/dependencies-0-5B4BC4?style=flat-square)

[한국어](README.ko.md) | [User guide](docs/guide.md) | [Download](#download)

</div>

<p>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/dual-dark.webp">
  <img src="docs/images/dual-light.webp" alt="Two folders side by side: travel photos on the left, reports on the right, with buttons to copy or move the selection across">
</picture>
</p>

Cut a file, paste it somewhere else, and it moves. Type a path and you are there. Backspace takes you back, with the same files still selected.

If those habits never left you after switching to a Mac, IHateFinder is the file manager that keeps them. It is a native app written in Swift and AppKit.

## Your habits work here

| You want to | Press |
|---|---|
| Move files | **Command-X**, then **Command-V** |
| Open what you selected | **Return** |
| Go back | **Backspace** (**Delete** on a Mac keyboard) |
| Rename | **F2** |
| Type a path | **Command-L**, **Option-D**, or **F4** |
| Refresh | **F5** |
| With two lists, copy or move to the other side | **F5** or **F6** |
| Undo or redo a file operation | **Command-Z** or **Command-Shift-Z** |

Still reaching for Control? **Control-C, X, V, A, Z, Y, F, L, N, T, and W** work too.

On a Mac keyboard, hold **fn** for the F-keys. To do without it, press **Shift-Return** to rename, **Command-R** to refresh, and **Option-5** or **Option-6** to copy or move to the other side.

## Type where you want to go

Click the empty space next to the path and start typing. The address bar suggests folders as you go. Tab completes the name and Return opens it. Paste the path of a file to have it selected, or type `\\server\share` to connect to a server.

<p>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/path-dark.webp">
  <img src="docs/images/path-light.webp" alt="The address bar with a typed path and the folders inside it listed as suggestions">
</picture>
</p>

## Find it, wherever it is

Filter the folder you are in, search the folders below it, or ask Spotlight for the whole Mac. Spotlight also looks inside files, and you can narrow its results by kind and date. In the filter and the subfolder search, patterns such as `*.pdf` work, and so do the initial consonants of Hangul names.

<p>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/search-dark.webp">
  <img src="docs/images/search-light.webp" alt="Search results from the whole Mac, with the original location of each file">
</picture>
</p>

## See pictures as pictures

Switch any list to a grid and turn the wheel with Control held down to resize the pictures. Selecting, renaming, and dragging work the same way in both. Press Space for Quick Look.

<p>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/grid-dark.webp">
  <img src="docs/images/grid-light.webp" alt="A folder of landscape pictures shown as a grid">
</picture>
</p>

## Made to be hard to lose files with

- **Undo covers file operations.** Moves, copies, renames, new items, ZIP archives, and trips to the Trash can be undone and redone, up to the last 50.
- **Replaced files go to the Trash.** When names clash, you see both files and choose to replace, skip, or keep both. Folders can be merged.
- **A cancelled copy cleans up after itself.** Your original files stay as they were.
- **What you threw away finds its way back.** Items in the Trash can return to the folder they came from.
- **Only what is in the Trash can be deleted for good.** The app shows the name or the number of items and asks first.

You also get tabs, windows that come back after a restart, archive extraction, renaming many files at once, disk ejecting, server connections, iCloud Drive, and AirDrop. The [user guide](docs/guide.md) covers all of it.

## Download

**[Download the latest version](https://github.com/pgkim42/ihatefinder/releases/latest)** for macOS 14 or later, on Apple silicon or Intel.

1. Open the DMG and drag `IHateFinder.app` to `Applications`.
2. Open the app. macOS blocks it the first time, because it has no Apple Developer ID signature.
3. Open **System Settings > Privacy & Security**, choose **Open Anyway** next to IHateFinder, and confirm.

macOS asks before the app reads folders such as Desktop and Downloads. The Trash and iCloud Drive can need [one more permission](docs/guide.md#allow-access-to-folders).

### Before you switch

- The app's menus and messages are in Korean only.
- There is no column view.
- Files on a disk without a Trash cannot be deleted here. The app says why and offers a button that opens their folder in Finder.
- Finder still runs the Desktop, and the system Open and Save dialogs do not change. IHateFinder can take over ["Show in Finder" and opening disks](docs/guide.md#use-as-the-default-file-viewer), but macOS 26.4 or later keeps opening folders from other apps in Finder.

## Work on it

You need macOS 14 or later and Xcode. `make run` builds the app and opens it. `make check` also needs SwiftLint (`brew install swiftlint`).

```bash
git clone https://github.com/pgkim42/ihatefinder.git
cd ihatefinder
make run
```

| Command | What it does |
|---|---|
| `make check` | Runs the tests and strict SwiftLint. Tests never touch your real Trash. |
| `make hooks` | Runs `make check` before every push from this clone. |
| `make dmg` | Builds a DMG for Apple silicon and Intel Macs. |
| `make release VERSION=0.2.0` | Checks and builds the pushed `main`, then publishes the tag and DMG with the GitHub CLI (`gh`). |

File operations live in `Sources/IHateFinderCore` and the interface in `Sources/IHateFinder`. The [behavior reference](docs/behavior.md) defines how the app must act, and an [architecture decision](docs/adr/0001-swift-appkit.md) explains why it uses Swift and AppKit. Both are in Korean.
