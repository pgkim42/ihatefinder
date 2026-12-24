import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// Copying paths and pictures, and keys whose meaning depends on what is open.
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

    func testAPictureBecomesAFile() async throws {
        let board = NSPasteboard(name: .init("ihf-picture-\(UUID())"))
        let clipboard = FileClipboard(board)
        let picture = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        board.clearContents()
        board.writeObjects([picture])
        XCTAssertTrue(clipboard.hasPicture)
        let png = try XCTUnwrap(clipboard.picture)
        XCTAssertNotNil(NSBitmapImageRep(data: png))
        let tab = Browser(clipboard: clipboard, store: nil, ops: browser.left.session.ops, workspace: browser.workspace)
        defer { tab.window?.close() }
        await loaded(tab.left)
        XCTAssertTrue(tab.canPerform(#selector(Browser.paste(_:))))
        let settled = expectation(description: "operation")
        tab.onSettled = { settled.fulfill() }
        tab.paste(nil)
        await fulfillment(of: [settled], timeout: 5)
        XCTAssertEqual(names(left).filter { $0.hasSuffix(".png") }, ["클립보드 이미지.png"])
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

    func testALockedFileThatStaysLockedIsStillCut() async throws {
        let item = left.appendingPathComponent("a.txt")
        try fm.setAttributes([.immutable: true], ofItemAtPath: item.path)
        defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: item.path) }
        browser.decideUnlock = { _ in false }
        select("a.txt")
        browser.cut(nil)
        browser.setDual(true)
        browser.focus(browser.right)
        await settle { self.browser.paste(nil) }
        XCTAssertEqual(names(right), [])
        XCTAssertEqual(browser.clipboard.read()?.isCut, true, "nothing has happened yet, so it can be pasted again")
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

    func testTheWheelAndTheKeysChangeTheSizeOfPictures() {
        let settings = browser.shared.settings
        XCTAssertFalse(browser.left.isGrid)
        browser.zoomIn()
        XCTAssertTrue(browser.left.isGrid)
        XCTAssertEqual(settings.current.pictureSize, 48)
        browser.zoomIn()
        XCTAssertEqual(settings.current.pictureSize, 64)
        browser.zoomOut()
        browser.zoomOut()
        XCTAssertFalse(browser.left.isGrid, "the list is the smallest step")
        browser.showHugePictures()
        XCTAssertEqual(settings.current.pictureSize, 240)
        browser.zoomIn()
        XCTAssertEqual(settings.current.pictureSize, 240)
        select("a.txt")
        browser.showSmallPictures()
        XCTAssertEqual(browser.left.selection.map(\.name), ["a.txt"])
    }
}
