import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

@MainActor
final class PaneTests: BrowserTestCase {
    private var pane: FilePaneController { browser.left }

    func testFilterNarrowsTheListAndEscapeEndsIt() async throws {
        try file("left/apple.txt")
        try file("left/banana.txt")
        await reload()
        select("apple.txt", "banana.txt")
        pane.showFilter()
        pane.filterField.stringValue = "APP"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: pane.filterField)
        XCTAssertEqual(pane.rows.map(\.name), ["apple.txt"])
        XCTAssertEqual(pane.selection.map(\.name), ["apple.txt"], "hidden rows leave the selection")
        XCTAssertTrue(pane.summary().0.hasPrefix("2개 중 1개 표시"))
        pane.session.reload()
        XCTAssertTrue(pane.session.isLoading)
        XCTAssertTrue(pane.summary().0.hasPrefix("2개 중 1개 표시"), "reading the same folder again keeps the status")
        XCTAssertTrue(pane.clearLens())
        XCTAssertTrue(pane.filterField.isHidden)
        XCTAssertEqual(pane.rows.count, 2)
        XCTAssertFalse(pane.clearLens())
    }

    func testSearchFindsSubfolderItemsAndBackRestoresIt() async throws {
        try file("left/deep/er/target.txt")
        try file("left/target-top.txt")
        await reload()
        pane.showSearch()
        pane.searchField.stringValue = "target"
        await loaded(pane, until: { self.pane.rows.count == 2 }, after: { [self] in
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: pane.searchField)
        })
        XCTAssertNotNil(pane.table.tableColumn(withIdentifier: .init("location")))
        select("target.txt")
        let nested = left.appendingPathComponent("deep/er/target.txt")
        await loaded(pane, until: { self.pane.selectedURLs == [nested] }, after: { [self] in pane.revealOriginal() })
        XCTAssertFalse(pane.isSearching)
        await loaded(pane, until: { self.pane.rows.count == 2 }, after: { [self] in pane.session.goBack() })
        XCTAssertEqual(pane.lens.saved, .search(.subfolders("target")))
        XCTAssertEqual(pane.selectedURLs, [nested])
    }

    func testAFolderChangeKeepsTheSearchAndRefreshRepeatsIt() async throws {
        try file("left/deep/target.txt")
        await reload()
        await loaded(pane, until: { self.pane.rows.count == 1 }, after: { [self] in pane.runSearch(.subfolders("target"), restoring: nil) })
        select("target.txt")
        try file("left/target-later.txt")
        await reload()
        XCTAssertEqual(pane.rows.map(\.name), ["target.txt"], "a change in the folder does not repeat the search")
        XCTAssertEqual(pane.selection.map(\.name), ["target.txt"])
        await loaded(pane, until: { self.pane.rows.count == 2 }, after: { [self] in browser.refresh() })
        XCTAssertEqual(pane.selection.map(\.name), ["target.txt"])
    }

    func testAPackageWithoutASpotlightRecordShowsNoSize() async throws {
        try file("left/Demo.app/Contents/MacOS/Demo", String(repeating: "x", count: 9000))
        try file("left/a.txt")
        await reload()
        let sizeColumn = try XCTUnwrap(pane.table.tableColumn(withIdentifier: .init("size")))
        let row = try XCTUnwrap(pane.rows.firstIndex { $0.name == "Demo.app" })
        let cell = try XCTUnwrap(pane.tableView(pane.table, viewFor: sizeColumn, row: row) as? NameCell)
        XCTAssertEqual(cell.textField?.stringValue, "—")
        select("Demo.app", "a.txt")
        XCTAssertEqual(pane.summary().0, "2개 항목 · 선택 2개")
    }

    func testGoingUpOrClickingAParentSelectsWhereYouCameFrom() async throws {
        try file("left/a/b/c/file.txt")
        let deep = left.appendingPathComponent("a/b/c")
        await loaded(pane, until: { self.pane.session.url == deep }, after: { [self] in pane.navigate(to: deep) })
        await loaded(pane, until: { self.pane.session.url.lastPathComponent == "b" }, after: { [self] in pane.goUp() })
        XCTAssertEqual(pane.selection.map(\.name), ["c"])
        await loaded(pane, until: { self.pane.session.url == self.left }, after: { [self] in pane.navigatePathComponent(to: left) })
        XCTAssertEqual(pane.selection.map(\.name), ["a"])
    }

    func testSortingByColumnKeepsTheSelection() async throws {
        try file("left/a.txt", "aaaa")
        try file("left/b.txt", "b")
        await reload()
        select("b.txt")
        await loaded(pane, until: { self.pane.rows.first?.name == "a.txt" && self.pane.session.sort.column == .size }, after: { [self] in
            pane.table.sortDescriptors = [NSSortDescriptor(key: "size", ascending: false)]
        })
        XCTAssertEqual(pane.selection.map(\.name), ["b.txt"])
        XCTAssertEqual(pane.tableView(pane.table, typeSelectStringFor: nil, row: 1), "b.txt")
    }
}

final class KeyAndClipboardTests: XCTestCase {
    private func action(_ code: UInt16, _ characters: String = "", _ flags: NSEvent.ModifierFlags = [], text: Bool = false, list: Bool = true) -> Selector? {
        KeyBinding.action(code: code, characters: characters, flags: flags, inText: text, inList: list)
    }

    @MainActor
    func testWindowsSwitcherKeys() {
        typealias Browser = BrowserWindowController
        XCTAssertEqual(action(51), #selector(Browser.goBack))
        XCTAssertEqual(action(51, "", .command), #selector(Browser.trash))
        XCTAssertEqual(action(117, "", .function), #selector(Browser.trash))
        XCTAssertNil(action(51, list: false), "Backspace edits text outside the list")
        XCTAssertEqual(action(120), #selector(Browser.beginRename))
        XCTAssertEqual(action(36, "", .option), #selector(Browser.showInfo))
        XCTAssertEqual(action(8, "c", .control, text: true), #selector(NSText.copy(_:)))
        XCTAssertEqual(action(45, "N", [.control, .shift], list: false), #selector(Browser.newFolder))
        XCTAssertNil(action(45, "N", [.control, .shift], text: true))
        XCTAssertEqual(action(37, "l", .command, text: true), #selector(Browser.focusPath))
        XCTAssertEqual(action(37, "ㅣ", .control), #selector(Browser.focusPath))
        XCTAssertEqual(action(3, "ㄹ", [.shift, .control]), #selector(Browser.search))
        XCTAssertNil(action(37, "ㅣ"), "Plain Hangul stays with the input method")
        XCTAssertEqual(action(96), #selector(Browser.copyOrRefresh))
        XCTAssertEqual(action(99), #selector(Browser.find))
        XCTAssertNil(action(53), "Escape belongs to the list itself")
        XCTAssertEqual(action(17, "ㅅ", .control, text: true), #selector(NSResponder.newWindowForTab(_:)))
        XCTAssertEqual(action(13, "w", .control), #selector(Browser.closeTab(_:)))
        XCTAssertEqual(action(48, "\t", .control), #selector(NSWindow.selectNextTab(_:)))
        XCTAssertNil(action(48, "\t"), "Tab alone switches lists")
        XCTAssertEqual(action(3, "ㄹ", [.option, .control]), #selector(Browser.searchMac))
    }

    @MainActor
    func testCutIntentLastsOnlyWhileThePasteboardHoldsIt() throws {
        let pasteboard = NSPasteboard(name: .init("ihf-clip-\(UUID())"))
        let clipboard = FileClipboard(pasteboard)
        let (a, b) = (URL(fileURLWithPath: "/tmp/a"), URL(fileURLWithPath: "/tmp/b"))
        XCTAssertTrue(clipboard.write([a, b], cut: true))
        let contents = clipboard.read()
        XCTAssertEqual(contents?.isCut, true)
        XCTAssertTrue(clipboard.isCut(a))
        clipboard.consume([a], from: try XCTUnwrap(contents))
        XCTAssertEqual(clipboard.read()?.urls, [b])
        XCTAssertTrue(clipboard.cancelCut())
        XCTAssertEqual(clipboard.read()?.isCut, false, "Escape keeps the files as a copy")
        clipboard.write([a], cut: true)
        pasteboard.clearContents()
        XCTAssertFalse(clipboard.hasFiles)
        pasteboard.writeObjects([b as NSURL])
        XCTAssertTrue(clipboard.hasFiles, "another app can still be writing after it clears the pasteboard")
        XCTAssertFalse(clipboard.isCut(a))
        pasteboard.clearContents()
        pasteboard.setString("someone else", forType: .string)
        XCTAssertFalse(clipboard.hasFiles)
        XCTAssertNil(clipboard.read(), "text is never a file operation")
        XCTAssertFalse(clipboard.isCut(a))
        pasteboard.clearContents()
        pasteboard.writeObjects([URL(string: "https://example.com/a")].compactMap { $0 as NSURL? })
        XCTAssertNil(clipboard.read())
    }

    @MainActor
    func testSidebarListsOnlyFoldersWithLinksAsLeaves() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ihf-tree-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["b10", "b2", "App.app", ".hidden"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        FileManager.default.createFile(atPath: root.appendingPathComponent("file.txt").path, contents: nil)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: root.appendingPathComponent("b2"))
        let folders = try FolderTreeController.subfolders(root, includeHidden: false)
        XCTAssertEqual(folders.map(\.url.lastPathComponent), ["b2", "b10", "link"])
        XCTAssertEqual(folders.map(\.expandable), [true, true, false])
        XCTAssertEqual(try FolderTreeController.subfolders(root, includeHidden: true).count, 4)
    }
}
