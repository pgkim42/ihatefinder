import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// Copying paths, and keys whose meaning depends on what is open.
@MainActor
final class PastingTests: BrowserTestCase {
    private typealias Browser = BrowserWindowController
    override var initialFiles: [String] { ["left/a.txt", "left/한글.txt"] }

    func testPathsAreCopiedAsPeopleReadThem() throws {
        let board = NSPasteboard(name: .init("ihf-paths-\(UUID())"))
        let tab = Browser(clipboard: FileClipboard(board), store: nil, ops: browser.left.session.ops, workspace: browser.workspace)
        defer { tab.window?.close() }
        tab.copyPath()
        XCTAssertEqual(board.string(forType: .string), left.path, "without a selection it is the open folder")
        let decomposed = left.appendingPathComponent("한글.txt".decomposedStringWithCanonicalMapping)
        tab.copyPath(Browser.item("", nil, decomposed))
        XCTAssertEqual(board.string(forType: .string)?.utf16.count, (left.path + "/한글.txt").utf16.count)
    }

    func testPastingACutWhereItIsOnlyEndsTheCut() async throws {
        select("a.txt")
        browser.cut(nil)
        await settle { self.browser.paste(nil) }
        XCTAssertEqual(names(left).count, 2)
        XCTAssertEqual(browser.clipboard.read()?.urls, [left.appendingPathComponent("a.txt")])
        XCTAssertEqual(browser.clipboard.read()?.isCut, false, "the file no longer looks as if it were about to go")
        XCTAssertNil(browser.undoTitle)
    }

    func testF5CopiesAcrossOrReadsTheFolderAgain() async throws {
        select("a.txt")
        await loaded(browser.left, until: { !self.browser.busy }, after: { self.browser.copyOrRefresh() })
        XCTAssertEqual(names(right), [])
        browser.setDual(true)
        await settle { self.browser.copyOrRefresh() }
        XCTAssertEqual(names(right), ["a.txt"])
        browser.deselect()
        browser.copyOrRefresh()
        XCTAssertFalse(browser.busy, "without a selection there is nothing to copy")
    }
}
