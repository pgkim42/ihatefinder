import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// The grid does everything the list does.
@MainActor
final class GridTests: BrowserTestCase {
    override var initialFiles: [String] { ["left/box/inner.txt", "left/a.txt", "left/b.txt", "left/c.txt", "left/d.txt"] }
    private var pane: FilePaneController { browser.left }
    private var grid: FileGridView { pane.grid }
    private var picked: [String] { pane.selection.map(\.name) }

    override func setUp() async throws {
        try await super.setUp()
        browser.showWindow(nil)
        await drainMainQueue()
        browser.toggleGrid()
        browser.window?.contentView?.layoutSubtreeIfNeeded()
    }

    private func center(_ name: String) throws -> NSPoint {
        let row = try XCTUnwrap(pane.rows.firstIndex { $0.name == name })
        let frame = try XCTUnwrap(grid.layoutAttributesForItem(at: IndexPath(item: row, section: 0))).frame
        return NSPoint(x: frame.midX, y: frame.midY)
    }

    private func press(_ code: UInt16, _ text: String, flags: NSEvent.ModifierFlags = []) throws {
        let window = try XCTUnwrap(browser.window)
        NSApp.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
    }

    func testClicksPickItemsAsInTheList() throws {
        XCTAssertTrue(browser.window?.firstResponder === grid, "the keyboard follows the view")
        try click(grid, at: center("a.txt"))
        XCTAssertEqual(picked, ["a.txt"])
        try click(grid, at: center("c.txt"), flags: .shift)
        XCTAssertEqual(picked, ["a.txt", "b.txt", "c.txt"])
        try click(grid, at: center("b.txt"), flags: .command)
        XCTAssertEqual(picked, ["a.txt", "c.txt"])
        try click(grid, at: center("d.txt"), flags: .control)
        XCTAssertEqual(picked, ["a.txt", "c.txt", "d.txt"])
        XCTAssertEqual(grid.selectionIndexPaths.count, 3, "the grid shows what is selected")
        try click(grid, at: center("a.txt"))
        XCTAssertEqual(picked, ["a.txt"])
        try click(grid, at: NSPoint(x: grid.bounds.maxX - 3, y: grid.bounds.maxY - 3))
        XCTAssertEqual(picked, [])
    }

    func testKeysMoveSearchAndSelect() throws {
        try click(grid, at: center("a.txt"))
        try press(124, "\u{F703}", flags: [.numericPad, .function])
        XCTAssertEqual(picked, ["b.txt"])
        try press(2, "d")
        XCTAssertEqual(picked, ["d.txt"], "typing finds a name")
        XCTAssertEqual(grid.selectionIndexPaths.map(\.item), Array(pane.table.selectedRowIndexes))
        browser.window?.firstResponder?.tryToPerform(#selector(NSText.selectAll(_:)), with: nil)
        XCTAssertEqual(picked.count, 5)
        browser.cut(nil)
        XCTAssertEqual(grid.cell(at: 1)?.view.alphaValue ?? 1, 0.45, accuracy: 0.01)
        try press(53, "\u{1b}")
        XCTAssertEqual(browser.clipboard.read()?.isCut, false)
    }

    /// It takes the place of the first match, which was selected already.
    func testANewItemUnderAFilterIsShownAsSelected() async throws {
        browser.find()
        pane.filterField.stringValue = "txt"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: pane.filterField)
        pane.pick(0)
        browser.newFolder()
        await look { pane.isRenaming }
        XCTAssertEqual(picked, ["새 폴더"])
        XCTAssertEqual(grid.selectionIndexPaths, [IndexPath(item: 0, section: 0)])
        (browser.window?.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }

    func testADoubleClickEntersAFolderAndBackReturns() async throws {
        let box = try center("box")
        await loaded(pane, until: { self.pane.session.url.lastPathComponent == "box" }, after: { [self] in
            try? click(grid, at: box)
            try? click(grid, at: box, count: 2)
        })
        XCTAssertTrue(pane.isGrid)
        XCTAssertEqual(grid.numberOfItems(inSection: 0), 1)
        await loaded(pane, until: { self.pane.session.url == self.left }, after: { [self] in browser.goBack() })
        XCTAssertEqual(picked, ["box"])
    }

    func testRenamingInTheGrid() async throws {
        try click(grid, at: center("b.txt"))
        browser.beginRename()
        XCTAssertTrue(pane.isRenaming)
        let editor = try XCTUnwrap(browser.window?.firstResponder as? NSTextView)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 1), "the extension stays")
        editor.insertText("new", replacementRange: editor.selectedRange())
        await settle { editor.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
        XCTAssertTrue(names(left).contains("new.txt"))
        XCTAssertFalse(pane.isRenaming)
        XCTAssertEqual(picked, ["new.txt"])
    }

    func testDroppingOnAFolderOrTheBackground() async throws {
        let box = try XCTUnwrap(pane.rows.firstIndex { $0.name == "box" })
        let outside = try file("other/x.txt")
        func drop(_ urls: [URL], row: Int, _ position: NSCollectionView.DropOperation) -> NSDragOperation {
            let drag = FakeDrag(urls, [.copy, .move, .generic])
            var (path, operation) = (NSIndexPath(forItem: row, inSection: 0), position)
            let allowed = pane.collectionView(grid, validateDrop: drag, proposedIndexPath: &path, dropOperation: &operation)
            XCTAssertTrue(pane.collectionView(grid, acceptDrop: drag, indexPath: path as IndexPath, dropOperation: operation))
            return allowed
        }
        await settle { [self] in XCTAssertEqual(drop([left.appendingPathComponent("a.txt")], row: box, .on), .move) }
        XCTAssertEqual(names(left.appendingPathComponent("box")), ["a.txt", "inner.txt"])
        await settle { XCTAssertEqual(drop([outside], row: 1, .on), .move) }
        XCTAssertTrue(names(left).contains("x.txt"), "a file is no folder, so the drop lands beside it")
    }

    func testSortingAndTheViewAreKept() async throws {
        try file("left/a.txt", String(repeating: "x", count: 50))
        await reload()
        select("b.txt")
        await loaded(pane, until: { self.pane.rows[1].name == "a.txt" }, after: { [self] in browser.sortBySize() })
        XCTAssertEqual(pane.rows.first?.name, "box", "folders stay on top")
        await loaded(pane, until: { self.pane.rows.last?.name == "a.txt" }, after: { [self] in browser.sortBySize() })
        XCTAssertEqual(picked, ["b.txt"])
        XCTAssertTrue(browser.workspace.left.grid)
        XCTAssertFalse(browser.workspace.right.grid)
        let again = BrowserWindowController(clipboard: browser.clipboard, store: nil, ops: pane.session.ops, workspace: browser.workspace)
        XCTAssertTrue(again.left.isGrid)
        XCTAssertFalse(again.right.isGrid)
        again.window?.close()
        browser.toggleGrid()
        XCTAssertTrue(browser.window?.firstResponder === pane.table)
        XCTAssertEqual(picked, ["b.txt"])
    }

    func testAPressOnASelectedPictureStaysWithIt() throws {
        pane.pick(try XCTUnwrap(pane.rows.firstIndex { $0.name == "b.txt" }))
        try press(grid, at: try center("b.txt")) {
            try file("left/0.txt")
            pane.session.reload()
        }
        waitForRow("0.txt")
        XCTAssertEqual(picked, ["b.txt"])
    }

    func testDraggingOneOfSeveralPicturesTakesThemAll() throws {
        let watcher = DragWatcher(pane)
        grid.delegate = watcher
        defer { grid.delegate = pane }
        for (chosen, pressed, taken) in [(["a.txt", "b.txt"], "b.txt", ["a.txt", "b.txt"]), (["a.txt"], "b.txt", ["b.txt"])] {
            pane.table.selectRowIndexes(IndexSet(pane.rows.indices.filter { chosen.contains(pane.rows[$0].name) }), byExtendingSelection: false)
            let place = try center(pressed)
            try drag(grid, from: place, to: NSPoint(x: place.x + 40, y: place.y + 40))
            XCTAssertEqual(watcher.taken, taken)
            XCTAssertEqual(watcher.selected, taken, "and they look like it")
        }
    }
}

/// Searching the whole Mac, iCloud and sharing.
@MainActor
final class ReachTests: BrowserTestCase {
    private final class Asked: @unchecked Sendable {
        var expressions: [String] = []
        var folder: URL?
        var found: [URL] = []
        /// Holds back the answer until it opens.
        var gate: DispatchSemaphore?
    }

    private let asked = Asked()

    override func setUp() async throws {
        try await super.setUp()
        let asked = asked
        asked.found = [try file("far/away/회의록.txt")]
        var ops = browser.left.session.ops
        ops.spotlight = { expression, folder, _ in
            asked.expressions.append(expression)
            asked.folder = folder
            asked.gate?.wait()
            return asked.found
        }
        browser.window?.close()
        let workspace = Workspace(left: PaneState(path: left.path), right: PaneState(path: right.path), dual: false)
        browser = BrowserWindowController(clipboard: browser.clipboard, store: nil, ops: ops, workspace: workspace)
        _ = (browser.left.view, browser.right.view)
        await loaded(browser.left)
        await loaded(browser.right)
    }

    func testSearchingTheMacKeepsWordsConditionsAndTheWayBack() async throws {
        let pane = browser.left
        browser.find()
        pane.setLens(.filter("회의"))
        await loaded(pane, until: { pane.rows.count == 1 }, after: { [self] in browser.searchMac() })
        XCTAssertEqual(pane.searchField.stringValue, "회의", "the words typed so far carry over")
        XCTAssertEqual(pane.scope.selectedSegment, 2)
        XCTAssertFalse(pane.macBar.isHidden)
        pane.kinds.selectItem(at: SpotlightQuery.Kind.document.rawValue)
        await loaded(pane, until: { self.asked.expressions.last?.contains("hwp") == true && pane.rows.count == 1 }, after: { pane.changeConditions() })
        XCTAssertNil(asked.folder)
        asked.found.append(try file("left/away/회의록.txt"))
        pane.reach.selectItem(at: 1)
        await loaded(pane, until: { self.asked.folder == self.left && pane.rows.count == 1 }, after: { pane.changeConditions() })
        XCTAssertTrue(pane.summary().0.hasPrefix("이 폴더 안 검색 1개"), pane.summary().0)
        let query = SearchQuery.mac(SpotlightQuery("회의", kind: .document, isInside: true))
        XCTAssertEqual(pane.lens.saved, .search(query))
        select("회의록.txt")
        XCTAssertFalse(browser.canPerform(#selector(BrowserWindowController.paste(_:))))
        await loaded(pane, until: { pane.session.url.lastPathComponent == "away" }, after: { [self] in browser.revealOriginal() })
        XCTAssertTrue(pane.macBar.isHidden)
        await loaded(pane, until: { pane.rows.count == 1 && pane.isSearching }, after: { [self] in browser.goBack() })
        XCTAssertEqual(pane.lens.saved, .search(query))
        XCTAssertTrue(pane.clearLens())
        XCTAssertTrue(pane.macBar.isHidden)
    }

    /// The folder is read again right after an item got its new name, and the search may go on for long.
    func testAResultThatGetsANewNameWhileTheSearchRunsIsSelectedAtItsEnd() async throws {
        let (pane, query) = (browser.left, SearchQuery.mac(SpotlightQuery("회의")))
        for (name, isFound) in [("회의 2.txt", true), ("다른 이름.txt", false)] {
            let (gate, old) = (DispatchSemaphore(value: 0), try file("left/회의 1.txt"))
            asked.gate = gate
            await reload(pane)
            pane.runSearch(query, restoring: nil)
            // As if it had come already.
            pane.lens = .search(query, .running(pane.session.entries.filter { $0.url == old }))
            pane.showRows(selecting: [old], scroll: .top)
            XCTAssertEqual(pane.selection.map(\.url), [old])
            await settle { self.browser.rename(old, to: name) }
            XCTAssertEqual(pane.rows, [])
            asked.found = isFound ? [left.appendingPathComponent(name)] : []
            gate.signal()
            await look { pane.searchJob == nil && pane.updates == 0 }
            XCTAssertEqual(pane.selection.map(\.name), isFound ? [name] : [])
            XCTAssertNil(pane.pendingReveal, "nothing is left to be selected much later")
        }
    }

    func testItemsOnlyInICloudAreMarkedAndNeverReadByLooking() async throws {
        let url = left.appendingPathComponent("사진.png")
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        try XCTUnwrap(bitmap?.representation(using: .png, properties: [:])).write(to: url)
        let entry = { FileEntry(url: url, name: "사진.png", isDirectory: false, size: 10, cloud: $0) }
        let cell = NameCell(.init("name"), delegate: browser.left)
        cell.badge.show(.remote)
        XCTAssertFalse(cell.badge.isHidden)
        XCTAssertEqual(cell.badge.toolTip, "iCloud에만 있음")
        cell.badge.show(.local)
        XCTAssertTrue(cell.badge.isHidden)
        // The window's own inspector follows the selection whenever the folder is read again.
        let inspector = FileInspector {}
        inspector.update([entry(.remote)])
        await inspector.work?.value
        XCTAssertNotNil(inspector.previewImage.contentTintColor, "a symbol stands in, since reading the picture would download it")
        inspector.update([entry(.local)])
        await inspector.work?.value
        XCTAssertNil(inspector.previewImage.contentTintColor, "the picture itself")
        await reload()
        select("사진.png")
        XCTAssertFalse(browser.canPerform(#selector(BrowserWindowController.download)), "not an iCloud item")
        XCTAssertFalse(browser.canPerform(#selector(BrowserWindowController.evict)))
    }

    func testSharingHandsOverTheSelection() async throws {
        let url = try file("left/a.txt")
        await reload()
        XCTAssertFalse(browser.canPerform(#selector(BrowserWindowController.share)))
        var launched: [BrowserWindowController.Launch] = []
        browser.launch = { launched.append($0) }
        select("a.txt")
        browser.share()
        browser.airDrop()
        XCTAssertEqual(launched, [.share([url]), .airDrop([url])])
        XCTAssertFalse(browser.left.selectionFrame.isEmpty)
    }
}

/// Says which pictures a drag would take, and lets none of them go: a real drag needs a real mouse.
@MainActor
private final class DragWatcher: NSObject, NSCollectionViewDelegate {
    private let pane: FilePaneController
    private(set) var taken: [String] = []
    private(set) var selected: [String] = []

    init(_ pane: FilePaneController) { self.pane = pane }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        pane.collectionView(collectionView, didSelectItemsAt: indexPaths)
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        pane.collectionView(collectionView, didDeselectItemsAt: indexPaths)
    }

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
        (taken, selected) = (indexPaths.map(\.item).sorted().map { pane.rows[$0].name }, pane.selection.map(\.name))
        return false
    }
}
