import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// Taking things out of the Trash again, and deleting what was picked there.
@MainActor
final class TrashTests: BrowserTestCase {
    private typealias Browser = BrowserWindowController
    override var initialFiles: [String] { ["left/a.txt", "left/b.txt", "left/c.txt", "left/box/inner.txt"] }
    private var pane: FilePaneController { browser.left }

    /// Like the real one, where everything lies side by side.
    override var trash: @Sendable (URL) throws -> URL {
        let bin: URL = bin
        return { url in
            let place = bin.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: place)
            return place
        }
    }

    /// Throws items away and opens the Trash.
    private func throwAway(_ names: Set<String>) async {
        pane.table.selectRowIndexes(IndexSet(pane.rows.indices.filter { names.contains(pane.rows[$0].name) }), byExtendingSelection: false)
        await settle { self.browser.trash() }
        await open(bin, until: { self.pane.rows.count == names.count })
    }

    func testItemsGoBackWhereTheyWere() async throws {
        await throwAway(["a.txt", "b.txt"])
        select("a.txt")
        await settle { self.browser.putBack() }
        XCTAssertEqual(names(left), ["a.txt", "box", "c.txt"])
        XCTAssertEqual(pane.rows.map(\.name), ["b.txt"])
        XCTAssertEqual(pane.selection.map(\.name), ["b.txt"], "the next one is ready")
        XCTAssertEqual(browser.undoTitle, "되돌려 놓기")
        await settle { self.browser.undoFileOperation() }
        XCTAssertEqual(names(left), ["box", "c.txt"])
    }

    /// A disk that sleeps takes its time to show its Trash.
    func testOpeningTheTrashDoesNotTakeAHalfTypedName() async throws {
        browser.showWindow(nil)
        await drainMainQueue()
        select("a.txt")
        browser.openTrash()
        browser.beginRename()
        await look { self.pane.session.url.path == self.bin.path }
        XCTAssertTrue(pane.isRenaming)
        (browser.window?.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        await loaded(pane, until: { self.pane.isTrashItself })
        XCTAssertEqual(names(left), ["a.txt", "b.txt", "box", "c.txt"])
    }

    func testAfterDeletingOneItemTheNextIsReady() async throws {
        await throwAway(["a.txt", "b.txt", "c.txt"])
        browser.confirm = { _ in true }
        let all = pane.rows.map(\.name)
        select(all[0])
        await settle { self.browser.trash() }
        XCTAssertEqual(pane.rows.map(\.name), Array(all.dropFirst()))
        XCTAssertEqual(pane.selection.map(\.name), [all[1]])
    }

    func testDeletingAsksFirstAndTakesOnlyWhatWasPicked() async throws {
        await throwAway(["a.txt", "b.txt"])
        select("a.txt")
        var asked: [Confirmation] = []
        browser.confirm = { asked.append($0); return false }
        browser.trash()
        XCTAssertEqual(asked, [.deleteForever("‘a.txt’")], "in the Trash the key can only mean this")
        XCTAssertFalse(browser.busy)
        browser.confirm = { _ in true }
        await settle { self.browser.trash() }
        XCTAssertEqual(names(bin), ["b.txt"])
        XCTAssertEqual(names(left), ["box", "c.txt"])
        XCTAssertEqual(Confirmation.deleteForever("‘a.txt’").dialog().buttons.map(\.keyEquivalent), ["", "\u{1b}"], "Return deletes nothing")
    }

    func testNothingInTheTrashIsRenamedOrThrownAwayAgain() async throws {
        await throwAway(["a.txt"])
        select("a.txt")
        XCTAssertFalse(browser.canPerform(#selector(Browser.beginRename)))
        XCTAssertFalse(browser.validateMenuItem(Browser.item("", #selector(Browser.trash))))
        XCTAssertTrue(browser.validateMenuItem(Browser.item("", #selector(Browser.deleteForever))))
        XCTAssertTrue(browser.canPerform(#selector(Browser.trash)), "the key still deletes, after asking")
    }

    func testWhatIsDeepInsideTheTrashStaysThere() async throws {
        await throwAway(["box"])
        await open(bin.appendingPathComponent("box"), until: { self.pane.rows.count == 1 })
        select("inner.txt")
        for action in [#selector(Browser.trash), #selector(Browser.putBack), #selector(Browser.deleteForever)] {
            XCTAssertFalse(browser.canPerform(action), action.description)
        }
        XCTAssertTrue(browser.canPerform(#selector(Browser.cut(_:))), "but it can be taken out")
    }

    func testAPaneLeavesAFolderThatWasThrownAway() async throws {
        browser.setDual(true)
        browser.focus(browser.right)
        await open(left.appendingPathComponent("box"))
        browser.focus(pane)
        select("box")
        await loaded(browser.right, until: { self.browser.right.session.url == self.left }, after: { self.browser.trash() })
        XCTAssertEqual(names(left), ["a.txt", "b.txt", "c.txt"])
    }

    func testEveryTabLeavesAFolderThatWasThrownAway() async throws {
        let there = Workspace(left: PaneState(path: left.appendingPathComponent("box").path), right: PaneState(path: right.path), dual: false)
        let tab = Browser(clipboard: browser.clipboard, store: nil, ops: pane.session.ops, workspace: there, shared: browser.shared)
        defer { tab.window?.close() }
        _ = tab.left.view
        await loaded(tab.left)
        select("box")
        await loaded(tab.left, until: { tab.left.session.url == self.left }, after: { self.browser.trash() })
        XCTAssertEqual(tab.left.rows.map(\.name), ["a.txt", "b.txt", "c.txt"])
    }

    /// What comes out of it would be in the Trash as well.
    func testAnArchiveInTheTrashIsNotUnpacked() async throws {
        browser.unpacks = { _ in true }
        await throwAway(["a.txt"])
        select("a.txt")
        browser.openSelection()
        XCTAssertFalse(browser.busy)
        XCTAssertTrue(dismissAlert(), "and it says why")
        XCTAssertEqual(names(bin), ["a.txt"])
    }
}
