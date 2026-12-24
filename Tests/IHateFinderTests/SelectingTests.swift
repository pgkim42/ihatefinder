import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// Choosing items with the keyboard and the mouse in the list.
@MainActor
final class SelectingTests: BrowserTestCase {
    override var initialFiles: [String] { (1...30).map { String(format: "left/%02d.txt", $0) } + ["left/하늘.txt", "left/한글.txt"] }
    private var pane: FilePaneController { browser.left }
    private var picked: [String] { pane.selection.map { $0.name.replacingOccurrences(of: ".txt", with: "") } }

    override func setUp() async throws {
        try await super.setUp()
        browser.showWindow(nil)
        await drainMainQueue()
        browser.window?.contentView?.layoutSubtreeIfNeeded()
    }

    private func row(_ name: String) throws -> Int { try XCTUnwrap(pane.rows.firstIndex { $0.name == name + ".txt" }) }

    private func place(_ name: String) throws -> NSPoint {
        let frame = pane.table.frameOfCell(atColumn: 0, row: try row(name))
        return NSPoint(x: frame.minX + 50, y: frame.midY)
    }

    func testArrowsPagesAndTheEnds() throws {
        try press(125)
        XCTAssertEqual(picked, ["01"], "the first press picks the first one")
        try press(125)
        try press(125, flags: .shift)
        XCTAssertEqual(picked, ["02", "03"])
        try press(126, flags: .shift)
        XCTAssertEqual(picked, ["02"], "the way back takes them out again")
        try press(119)
        XCTAssertEqual(picked, ["한글"])
        try press(115, flags: .shift)
        XCTAssertEqual(picked.count, 32)
        try press(115)
        XCTAssertEqual(picked, ["01"])
        try press(121)
        let page = try XCTUnwrap(pane.table.selectedRowIndexes.first)
        XCTAssertGreaterThan(page, 5)
        try press(116)
        XCTAssertEqual(picked, ["01"])
        try press(126)
        XCTAssertEqual(picked, ["01"], "there is nothing above")
    }

    /// The list already has the keyboard, so AppKit has nothing to tell about it.
    func testAClickAlwaysTurnsTheCommandsToItsList() throws {
        try press(125)
        browser.focus(browser.right)
        try click(pane.table, at: try place("02"))
        XCTAssertTrue(browser.focused === browser.left)
    }

    func testTypingFindsNamesInHangulToo() throws {
        try press(5, "ㅎ")
        XCTAssertEqual(picked, ["하늘"])
        try press(5, "ㅎ")
        XCTAssertEqual(picked, ["한글"], "the same letter goes on to the next one")
        XCTAssertFalse(pane.isRenaming)
    }

    func testARangeStartsAtTheItemAndNotAtItsRow() async throws {
        pane.pick(try row("05"))
        try file("left/00.txt")
        await reload()
        XCTAssertEqual(picked, ["05"])
        pane.pick(try row("07"), extending: true)
        XCTAssertEqual(picked, ["05", "06", "07"])
    }

    func testCommandAndShiftTogetherAddARange() throws {
        try click(pane.table, at: place("01"))
        try click(pane.table, at: place("04"), flags: .command)
        try click(pane.table, at: place("06"), flags: [.command, .shift])
        XCTAssertEqual(picked, ["01", "04", "05", "06"])
        try click(pane.table, at: place("03"), flags: .shift)
        XCTAssertEqual(picked, ["03", "04"], "Shift alone starts over from the same item")
    }

    func testTheSelectionCanBeTurnedAround() throws {
        select("01.txt", "02.txt")
        browser.invertSelection()
        XCTAssertEqual(picked.count, 30)
        XCTAssertFalse(picked.contains("01"))
        browser.deselect()
        XCTAssertEqual(picked, [])
        XCTAssertFalse(browser.canPerform(#selector(BrowserWindowController.deselect)))
    }

    func testADrawnRectangleAddsToWhatIsKept() throws {
        pane.pick([4, 5, 6], besides: [0], from: 4)
        XCTAssertEqual(picked, ["01", "05", "06", "07"])
        pane.pick([4], besides: [0], from: 4)
        XCTAssertEqual(picked, ["01", "05"], "it shrinks again with the pointer")
    }

    func testHoldingAKeyDownNeverThrowsMoreAway() throws {
        select("01.txt")
        try press(117, "\u{F728}", flags: .function, isRepeat: true)
        XCTAssertFalse(browser.busy)
        try press(125, isRepeat: true)
        XCTAssertEqual(picked, ["02"], "moving goes on")
        browser.clipboard.write([left.appendingPathComponent("02.txt")], cut: false)
        for flags in [NSEvent.ModifierFlags.control, .command] { try press(9, "v", flags: flags, isRepeat: true) }
        XCTAssertFalse(browser.busy, "nor does it paste once more")
    }

    func testTheMenuActsOnWhatIsUnderThePointer() throws {
        select("01.txt", "02.txt")
        pane.prepareMenu(at: try row("02"))
        XCTAssertEqual(picked, ["01", "02"])
        pane.prepareMenu(at: try row("05"))
        XCTAssertEqual(picked, ["05"])
        pane.prepareMenu(at: nil)
        XCTAssertEqual(picked, [], "on empty space it is about the folder")
    }
}
