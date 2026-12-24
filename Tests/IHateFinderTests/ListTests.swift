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

    func testTheGridForgetsTheFolderItShowedLast() async throws {
        for index in 0..<200 { try file("left/many/\(index).txt") }
        try file("left/few/one.txt")
        await open(left.appendingPathComponent("many"))
        browser.toggleGrid()
        browser.window?.contentView?.layoutSubtreeIfNeeded()
        browser.toggleGrid()
        await open(left.appendingPathComponent("few"))
        browser.toggleGrid()
        browser.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(pane.grid.numberOfItems(inSection: 0), 1)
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
        browser.toggleGrid()
        browser.window?.contentView?.layoutSubtreeIfNeeded()
        pane.pick(0)
        let tile = { (row: Int) in self.pane.grid.layoutAttributesForItem(at: IndexPath(item: row, section: 0))?.frame ?? .zero }
        try drag(pane.grid, from: NSPoint(x: tile(2).minX - 2, y: tile(2).minY - 2), to: NSPoint(x: tile(3).midX, y: tile(3).midY))
        XCTAssertEqual(picked, ["c.txt", "d.txt"])
        pane.pick(4, extending: true)
        XCTAssertEqual(picked, ["c.txt", "d.txt", "e.txt"])
    }
}
