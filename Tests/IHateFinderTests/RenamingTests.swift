import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// Clicks, keys and menus that come while a name is edited, or right after it.
@MainActor
final class RenamingTests: BrowserTestCase {
    override var initialFiles: [String] { ["left/a.txt", "left/b.txt", "left/c.txt", "right/d.txt"] }
    private var pane: FilePaneController { browser.left }
    private var editor: NSTextView? { browser.window?.firstResponder as? NSTextView }
    private var picked: [String] { pane.selection.map(\.name) }

    override func setUp() async throws {
        try await super.setUp()
        browser.showWindow(nil)
        await drainMainQueue()
    }

    /// Starts to rename a.txt.
    private func edit(_ name: String, then command: Selector? = nil) {
        if editor == nil {
            select("a.txt")
            browser.beginRename()
        }
        editor?.string = name
        editor?.didChangeText()
        if let command { editor?.doCommand(by: command) }
    }

    private func point(_ row: Int, _ column: Int = 0) -> NSPoint {
        let cell = pane.table.frameOfCell(atColumn: column, row: row)
        return NSPoint(x: column == 0 ? 40 : cell.midX, y: cell.midY)
    }

    func testAMenuActsOnTheItemItOpenedOn() async throws {
        edit("z.txt")
        let menu = try XCTUnwrap(pane.table.menu)
        await settle {
            self.pane.prepareMenu(at: 1)
            self.pane.menuNeedsUpdate(menu)
        }
        XCTAssertEqual(picked, ["b.txt"])
        await settle { self.browser.trash() }
        XCTAssertEqual(names(left), ["c.txt", "z.txt"])
    }

    /// The folder is read again while the menu is open, and nothing may change what is selected then. The item is still the same one.
    func testAMenuOnTheRenamedItemStaysWithIt() async throws {
        edit("z.txt")
        let (center, menu) = (NotificationCenter.default, try XCTUnwrap(pane.table.menu))
        center.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        await settle {
            self.pane.prepareMenu(at: 0)
            self.pane.menuNeedsUpdate(menu)
        }
        await look { self.pane.rows.contains { $0.name == "z.txt" } }
        XCTAssertEqual(picked, ["z.txt"])
        center.post(name: NSMenu.didEndTrackingNotification, object: menu)
        await drainMainQueue()
        XCTAssertEqual(picked, ["z.txt"])
    }

    func testAPressOnASelectedItemStaysWithIt() throws {
        select("b.txt")
        try press(pane.table, at: point(1)) {
            try file("left/0.txt")
            pane.session.reload()
        }
        waitForRow("0.txt")
        XCTAssertEqual(picked, ["b.txt"])
    }

    func testAClickRightAfterANewNameSelectsWhatWasPressed() throws {
        edit("z.txt")
        try press(pane.table, at: point(1))
        waitForRow("z.txt")
        XCTAssertEqual(picked, ["b.txt"])
    }

    func testAClickOnTheRowThatIsRenamedStaysWithIt() throws {
        edit("z.txt")
        try press(pane.table, at: point(0, 1))
        waitForRow("z.txt")
        XCTAssertEqual(picked, ["z.txt"])
    }

    // MARK: New items

    /// The menu of the sidebar has it too, and results do not have to show what is new.
    func testANewFolderIsShownEvenToSomeoneWhoSearchesThere() async throws {
        await loaded(pane, until: { self.pane.isSearching && self.pane.rows.count == 3 }, after: { self.pane.runSearch(.subfolders("txt"), restoring: nil) })
        let item = NSMenuItem()
        item.representedObject = left
        browser.newFolder(item)
        await look { self.pane.isRenaming }
        XCTAssertFalse(pane.isSearching)
        XCTAssertEqual(picked, ["새 폴더"])
        editor?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }

    func testASkippedRenameShowsTheOldNameAgain() async throws {
        browser.decideConflict = { _, _ in .skip }
        await settle { self.edit("b.txt", then: #selector(NSResponder.insertNewline(_:))) }
        _ = dismissAlert()
        let cell = try XCTUnwrap(pane.table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? NameCell)
        XCTAssertEqual(names(left), ["a.txt", "b.txt", "c.txt"])
        XCTAssertEqual(cell.textField?.stringValue, "a.txt")
    }

    func testSwitchingTheViewTakesTheName() async throws {
        await settle {
            self.edit("z.txt")
            self.browser.toggleGrid()
        }
        XCTAssertEqual(names(left), ["b.txt", "c.txt", "z.txt"])
    }

    // MARK: Preview

    private func preview(_ names: String...) {
        pane.table.selectRowIndexes(IndexSet(pane.rows.indices.filter { names.contains(pane.rows[$0].name) }), byExtendingSelection: false)
        pane.offer(to: nil)
    }

    /// Presses a key in the preview. The panel says which of the items is on screen; without one it is the first.
    private func pressInPreview(_ code: UInt16) {
        XCTAssertTrue(pane.previewPanel(nil, handle: NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .function, timestamp: 0, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)))
    }

    func testAKeyInThePreviewIsAboutTheItemOnScreen() async throws {
        preview("a.txt", "b.txt")
        await settle { self.pressInPreview(117) }
        XCTAssertEqual(names(left), ["b.txt", "c.txt"])
        preview("b.txt", "c.txt")
        pressInPreview(120)
        XCTAssertEqual(editor?.string, "b.txt", "the first of them")
        XCTAssertEqual(picked, ["b.txt"])
        editor?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }

    func testAMenuKeyInThePreviewIsAboutTheItemOnScreenToo() {
        preview("a.txt", "b.txt")
        XCTAssertTrue(pane.aboutItemOnScreen(of: nil) {
            browser.cut(nil)
            return true
        })
        XCTAssertEqual(browser.clipboard.read()?.urls.map(\.lastPathComponent), ["a.txt"])
        XCTAssertEqual(picked, ["a.txt", "b.txt"])
    }

    /// Such a key is about the list and not about one item, so all of them stay selected.
    func testAKeyInThePreviewThatShowsTheListAnewKeepsTheSelection() async throws {
        for act in [browser.toggleGrid, browser.toggleGrid, browser.find, browser.refresh] {
            preview("a.txt", "b.txt")
            _ = pane.aboutItemOnScreen(of: nil) { act(); return true }
            XCTAssertEqual(picked, ["a.txt", "b.txt"])
        }
        await loaded(pane, until: { self.pane.session.url == self.root.standardizedFileURL }, after: {
            _ = self.pane.aboutItemOnScreen(of: nil) { self.browser.goUp(); return true }
        })
        await loaded(pane, until: { self.pane.session.url == self.left }, after: { self.browser.goBack() })
        XCTAssertEqual(picked, ["a.txt", "b.txt"])
    }

    /// The menu sends its command after it has closed, and by then the key that opened it is long over.
    func testAMenuOpenedFromThePreviewIsAboutTheItemOnScreen() async throws {
        let (center, menu) = (NotificationCenter.default, try XCTUnwrap(pane.table.menu))
        preview("a.txt", "b.txt")
        _ = pane.aboutItemOnScreen(of: nil) {
            center.post(name: NSMenu.didBeginTrackingNotification, object: menu)
            pane.menuNeedsUpdate(menu)
            center.post(name: NSMenu.didEndTrackingNotification, object: menu)
            return true
        }
        browser.cut(nil)
        XCTAssertEqual(browser.clipboard.read()?.urls.map(\.lastPathComponent), ["a.txt"])
        await drainMainQueue()
        XCTAssertEqual(picked, ["a.txt", "b.txt"])
        pane.offer(to: nil)
        XCTAssertEqual(pane.offered.count, 2)
        _ = pane.aboutItemOnScreen(of: nil) {
            pane.offer(to: nil)
            return true
        }
        XCTAssertEqual(pane.offered.count, 2, "the preview keeps all of them")
    }

    /// The preview goes on showing what it was given when rows change places, so counting them again would hit another file.
    func testAnotherOrderDoesNotChangeWhatIsOnScreen() async throws {
        preview("a.txt", "b.txt")
        await loaded(pane, until: { self.pane.rows.first?.name == "c.txt" }, after: { self.pane.sortChanged(Sort(.name, ascending: false)) })
        XCTAssertEqual(picked, ["b.txt", "a.txt"])
        await settle { self.pressInPreview(117) }
        XCTAssertEqual(names(left), ["b.txt", "c.txt"])
    }

    func testAnArrowInThePreviewGoesOnFromThere() {
        preview("a.txt", "b.txt")
        pressInPreview(125)
        XCTAssertEqual(picked, ["c.txt"])
        XCTAssertEqual(pane.status.stringValue, pane.summary().0, "the pane tells what is selected now")
    }
}
