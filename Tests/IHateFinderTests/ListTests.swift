import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// What is shown and selected while the folder, or the choice of what to see of it, changes.
@MainActor
final class ListTests: BrowserTestCase {
    override var initialFiles: [String] { ["left/a.txt", "left/b.txt", "left/c.txt"] }
    private var pane: FilePaneController { browser.left }
    private var picked: [String] { pane.selection.map(\.name) }

    override func setUp() async throws {
        try await super.setUp()
        browser.showWindow(nil)
        await drainMainQueue()
    }

    func testAChoiceMadeBeforeTheListCatchesUpCounts() async throws {
        select("a.txt")
        let finished = expectation(description: "operation")
        browser.onSettled = { self.pane.pick(2); finished.fulfill() }
        browser.trash()
        await fulfillment(of: [finished], timeout: 5)
        browser.onSettled = nil
        await loaded(pane, until: { self.pane.rows.count == 2 })
        XCTAssertEqual(picked, ["c.txt"], "and not the neighbor of what went away")
    }

    func testGoingUpTwiceSelectsTheWayBack() async throws {
        try file("left/x/y/z.txt")
        await open(left.appendingPathComponent("x/y"))
        await loaded(pane, until: { self.pane.session.url == self.left }, after: {
            self.pane.goUp()
            self.pane.goUp()
        })
        XCTAssertEqual(picked, ["x"])
    }

    func testAHiddenItemSomeoneAskedForIsShown() async throws {
        let item = try file("left/box/.env")
        await loaded(pane, until: { self.picked == [".env"] }, after: { self.pane.show([item]) })
        XCTAssertTrue(pane.session.includeHidden)
    }

    /// The words are in front of the list, and a click there or files dropped there are for the list.
    func testTheWordsInAnEmptyListAreNotInTheWay() async throws {
        try fm.createDirectory(at: left.appendingPathComponent("empty"), withIntermediateDirectories: true)
        await open(left.appendingPathComponent("empty"))
        browser.window?.contentView?.layoutSubtreeIfNeeded()
        let (message, view) = (pane.emptyMessage, pane.view)
        XCTAssertFalse(message.isHidden)
        let middle = view.convert(NSPoint(x: message.bounds.midX, y: message.bounds.midY), from: message)
        let hit = try XCTUnwrap(view.hitTest(view.superview?.convert(middle, from: view) ?? middle))
        XCTAssertTrue(hit.isDescendant(of: pane.scroll), "\(hit)")
    }

    func testGoingBackInTheOtherListTakesTheKeyboardThere() {
        browser.setDual(true)
        browser.giveKeyboard(to: browser.right)
        XCTAssertTrue(browser.window?.firstResponder === browser.right.table)
        XCTAssertTrue(browser.focused === browser.right)
    }

    func testAnItemThatNeverCameIsNotSelectedMuchLater() async throws {
        select("a.txt")
        pane.selectAfterReload([left.appendingPathComponent("late.txt")])
        await reload()
        XCTAssertNil(pane.pendingReveal, "the folder has been read without it")
        await loaded(pane, until: { self.pane.rows.count == 4 }, after: { _ = try? self.file("left/late.txt") })
        XCTAssertEqual(picked, ["a.txt"])
    }

    /// A name that starts with a period hides the item, and then the old name is free for another one.
    func testAnItemThatGotAnotherNameOutOfSightIsNotSelectedLater() async throws {
        select("a.txt")
        await settle { self.browser.rename(self.left.appendingPathComponent("a.txt"), to: ".a.txt") }
        await loaded(pane, until: { self.pane.rows.map(\.name) == ["a.txt", "b.txt", "c.txt"] }, after: { _ = try? self.file("left/a.txt") })
        select("a.txt")
        await loaded(pane, until: { self.pane.rows.contains { $0.name == ".a.txt" } }, after: { self.browser.toggleHidden() })
        XCTAssertEqual(picked, ["a.txt"])
    }

    /// It is the same item, so the one after it does not take over as when it goes away.
    func testAnItemThatGetsAnotherNameStaysSelectedInTheOtherListToo() async throws {
        browser.setDual(true)
        await loaded(browser.right, until: { self.browser.right.rows.count == 3 }, after: { self.browser.right.navigate(to: self.left) })
        select("a.txt", in: browser.right)
        await settle { self.browser.rename(self.left.appendingPathComponent("a.txt"), to: "z.txt", selects: false) }
        await look { [self.pane, self.browser.right].allSatisfy { $0.rows.contains { $0.name == "z.txt" } } }
        XCTAssertEqual(browser.right.selection.map(\.name), ["z.txt"])
        XCTAssertEqual(picked, [])
    }

    func testAPaneNobodyHasSeenYetFollowsTheChoiceForFolders() {
        let tab = BrowserWindowController(clipboard: browser.clipboard, store: nil, ops: pane.session.ops, workspace: browser.workspace, shared: browser.shared)
        defer { tab.window?.close() }
        browser.toggleFoldersFirst()
        _ = tab.right.view
        XCTAssertFalse(tab.right.session.sort.foldersFirst)
    }

    func testTheGridForgetsTheFolderItShowedLast() async throws {
        for index in 0..<200 { try file("left/many/\(index).txt") }
        try file("left/few/one.txt")
        await open(left.appendingPathComponent("many"))
        browser.showHugePictures()
        browser.window?.contentView?.layoutSubtreeIfNeeded()
        browser.showList()
        await open(left.appendingPathComponent("few"))
        browser.showSmallPictures()
        browser.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(pane.grid.numberOfItems(inSection: 0), 1)
    }

    func testAFlickLeavesNothingBehind() throws {
        let coast = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 60, wheel2: 0, wheel3: 0))
        coast.flags = .maskCommand
        coast.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 2)
        XCTAssertTrue(pane.zoom(try XCTUnwrap(NSEvent(cgEvent: coast))))
        XCTAssertEqual(pane.zoomed, 0)
        XCTAssertFalse(pane.isGrid)
    }

    // MARK: The Trash

    private var opened: URL { URL(fileURLWithPath: bin.path, isDirectory: true).standardizedFileURL }

    func testTheTrashKeepsItsOrderToItself() async throws {
        await open(opened)
        XCTAssertEqual(pane.session.sort.column, .added)
        let again = BrowserWindowController(clipboard: browser.clipboard, store: nil, ops: pane.session.ops, workspace: browser.workspace)
        defer { again.window?.close() }
        _ = again.left.view
        await loaded(again.left)
        await loaded(again.left, until: { again.left.session.url == self.left }, after: { again.left.navigate(to: self.left) })
        XCTAssertEqual(again.left.session.sort.column, .name)
    }

    func testTheTrashLeavesTheChosenColumnsAlone() async throws {
        browser.shared.settings.change { $0.columns = [.modified, .added, .size] }
        await open(opened)
        pane.table.fitToText()
        XCTAssertEqual(browser.shared.settings.current.columns, [.modified, .added, .size])
    }

    // MARK: Drawing a selection

    func testARangeStartsWhereTheRectangleBegan() async throws {
        for name in ["d", "e", "f"] { try file("left/\(name).txt") }
        await reload()
        pane.pick(0)
        let place = { (row: Int) in NSPoint(x: self.pane.table.bounds.maxX - 4, y: self.pane.table.rect(ofRow: row).midY) }
        try drag(pane.table, from: place(2), to: place(3))
        XCTAssertEqual(picked, ["c.txt", "d.txt"])
        pane.pick(4, extending: true)
        XCTAssertEqual(picked, ["c.txt", "d.txt", "e.txt"], "and not where the click before that was")
        browser.showSmallPictures()
        browser.window?.contentView?.layoutSubtreeIfNeeded()
        pane.pick(0)
        let tile = { (row: Int) in self.pane.grid.layoutAttributesForItem(at: IndexPath(item: row, section: 0))?.frame ?? .zero }
        try drag(pane.grid, from: NSPoint(x: tile(2).minX - 2, y: tile(2).minY - 2), to: NSPoint(x: tile(3).midX, y: tile(3).midY))
        XCTAssertEqual(picked, ["c.txt", "d.txt"])
        pane.pick(4, extending: true)
        XCTAssertEqual(picked, ["c.txt", "d.txt", "e.txt"])
    }
}
