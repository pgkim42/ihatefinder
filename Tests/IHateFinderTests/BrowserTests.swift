import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

@MainActor
final class BrowserTests: BrowserTestCase {
    func testCopyThenPasteDuplicatesAndCutThenPasteMoves() async throws {
        try file("left/a.txt")
        try file("left/b.txt")
        await reload()
        select("a.txt")
        browser.copy(nil)
        browser.focus(browser.right)
        await settle { [self] in browser.paste(nil) }
        XCTAssertEqual(names(left), ["a.txt", "b.txt"])
        XCTAssertEqual(names(right), ["a.txt"])
        browser.focus(browser.left)
        select("b.txt")
        browser.cut(nil)
        XCTAssertTrue(browser.clipboard.isCut(left.appendingPathComponent("b.txt")))
        browser.focus(browser.right)
        await settle { [self] in browser.paste(nil) }
        XCTAssertEqual(names(left), ["a.txt"])
        XCTAssertEqual(names(right), ["a.txt", "b.txt"])
        XCTAssertNil(browser.clipboard.read(), "a finished move empties the cut")
    }

    func testConflictChoicesAndCancellingTheBatch() async throws {
        try file("left/a.txt", "new")
        try file("left/b.txt", "new")
        try file("right/a.txt", "old")
        try file("right/b.txt", "old")
        await reload()
        var asked: [String] = []
        browser.decideConflict = { _, existing in
            asked.append(existing.lastPathComponent)
            return nil
        }
        select("a.txt", "b.txt")
        await settle { [self] in browser.transfer(browser.focused.selectedURLs, to: right, move: false) }
        XCTAssertEqual(asked, ["a.txt"], "cancelling stops the rest of the batch")
        XCTAssertEqual(browser.lastOutcomes.map(\.label), ["취소", "미처리"])
        XCTAssertEqual(names(right), ["a.txt", "b.txt"])
        browser.decideConflict = { _, _ in .keepBoth }
        await settle { [self] in browser.transfer(browser.focused.selectedURLs, to: right, move: false) }
        XCTAssertEqual(names(right), ["a (1).txt", "a.txt", "b (1).txt", "b.txt"])
    }

    func testTrashThenUndoRestoresAndSelectsTheItem() async throws {
        try file("left/a.txt")
        await reload()
        select("a.txt")
        await settle { [self] in browser.trash() }
        XCTAssertEqual(names(left), [])
        XCTAssertEqual(browser.undoTitle, "휴지통으로 보내기")
        let menuItem = NSMenuItem(title: "", action: #selector(FileTableView.undo(_:)), keyEquivalent: "")
        XCTAssertTrue(browser.left.table.validateMenuItem(menuItem))
        XCTAssertEqual(menuItem.title, "실행 취소 휴지통으로 보내기")
        await settle { [self] in browser.left.table.undo(nil) }
        XCTAssertEqual(names(left), ["a.txt"])
        XCTAssertEqual(browser.left.selectedURLs, [left.appendingPathComponent("a.txt")])
        XCTAssertNil(browser.undoTitle)
        XCTAssertFalse(browser.left.table.validateMenuItem(menuItem))
    }

    func testABlockedUndoStaysOnTheStack() async throws {
        try file("left/a.txt", "A")
        await reload()
        select("a.txt")
        XCTAssertFalse(browser.canPerform(#selector(BrowserWindowController.moveToOther)), "F6 is off while only one pane shows")
        browser.setDual(true)
        await settle { [self] in browser.moveToOther() }
        XCTAssertEqual(names(right), ["a.txt"])
        try file("left/a.txt", "obstacle")
        await settle { [self] in browser.undoFileOperation() }
        XCTAssertEqual(browser.undoTitle, "옮기기")
        try fm.removeItem(at: left.appendingPathComponent("a.txt"))
        await settle { [self] in browser.undoFileOperation() }
        XCTAssertEqual(names(left), ["a.txt"])
        XCTAssertNil(browser.undoTitle)
    }

    func testNewFolderIsSelectedAndRenamed() async throws {
        browser.showWindow(nil)
        browser.window?.makeFirstResponder(browser.left.table)
        await settle { [self] in browser.newFolder() }
        XCTAssertEqual(browser.left.selection.map(\.name), ["새 폴더"])
        await drainMainQueue()
        XCTAssertTrue(browser.left.isRenaming)
        XCTAssertEqual(browser.undoTitle, "새로 만들기")
    }

    func testCommandsAreEnabledByTheSelectionAndState() async throws {
        try file("left/a.txt")
        try file("left/b.txt")
        await reload()
        XCTAssertFalse(browser.canPerform(#selector(BrowserWindowController.copy(_:))))
        select("a.txt", "b.txt")
        XCTAssertTrue(browser.canPerform(#selector(BrowserWindowController.trash)))
        XCTAssertTrue(browser.canPerform(#selector(BrowserWindowController.beginRename)), "several items are renamed together")
        XCTAssertFalse(browser.canPerform(#selector(BrowserWindowController.copyToOther)))
        browser.setDual(true)
        XCTAssertTrue(browser.canPerform(#selector(BrowserWindowController.copyToOther)))
        let gate = hold()
        XCTAssertTrue(browser.canPerform(#selector(BrowserWindowController.trash)), "work goes on beside a long operation")
        XCTAssertFalse(browser.canPerform(#selector(BrowserWindowController.undoFileOperation)))
        await settle { gate.signal() }
        let item = NSMenuItem(title: "", action: #selector(BrowserWindowController.copyToOther), keyEquivalent: "")
        _ = browser.validateMenuItem(item)
        XCTAssertEqual(item.title, "반대쪽 right으로 복사 (F5, Option-5)")
    }

    func testOpenEntersAFolderAndLaunchesFiles() async throws {
        try file("left/folder/inner.txt")
        try file("left/a.txt")
        await reload()
        var (launched, behind): ([BrowserWindowController.Launch], [String]) = ([], [])
        browser.launch = { launched.append($0) }
        browser.onBackgroundTab = { behind.append($0.left.path) }
        select("a.txt", "folder")
        browser.openSelection()
        XCTAssertEqual(launched, [.files([left.appendingPathComponent("a.txt")])])
        XCTAssertEqual(behind, [left.appendingPathComponent("folder").path], "a folder beside a file is not forgotten")
        select("folder")
        await loaded(browser.left, until: { [left] in self.browser.left.session.url == left?.appendingPathComponent("folder") }, after: { [self] in
            browser.openSelection()
        })
        browser.openInTerminal()
        XCTAssertEqual(launched.last, .terminal(left.appendingPathComponent("folder")))
    }

    func testOpeningALinkOrAliasToAFolderEntersIt() async throws {
        try file("right/inside.txt")
        let link = left.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: right)
        let bookmark = try right.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(bookmark, to: left.appendingPathComponent("alias"))
        await reload()
        var launched: [BrowserWindowController.Launch] = []
        browser.launch = { launched.append($0) }
        let opening = { (name: String) in { [self] in select(name); browser.openSelection() } }
        for go in [opening("link"), opening("alias"), { [self] in browser.open(link) }] {
            await loaded(browser.left, until: { [right] in self.browser.left.session.url == right }, after: go)
            XCTAssertEqual(browser.left.rows.map(\.name), ["inside.txt"])
            await loaded(browser.left, until: { [left] in self.browser.left.session.url == left }, after: { [self] in browser.goBack() })
        }
        XCTAssertEqual(launched, [])
    }

    func testABrokenLinkIsLeftToTheSystem() async throws {
        let link = left.appendingPathComponent("broken")
        try fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("missing"))
        await reload()
        select("broken")
        let launched = expectation(description: "launch")
        browser.launch = {
            if case .files(let urls) = $0, urls.map(\.lastPathComponent) == ["broken"] { launched.fulfill() }
        }
        browser.openSelection()
        await fulfillment(of: [launched], timeout: 5)
    }

    func testFavoritesCanBeAddedReorderedAndRemoved() async throws {
        XCTAssertTrue(browser.canPerform(#selector(BrowserWindowController.addFavorite)))
        browser.addFavorite()
        XCTAssertFalse(browser.canPerform(#selector(BrowserWindowController.addFavorite)))
        browser.setFavorites(browser.favorites + [right])
        let item = NSMenuItem(title: "", action: #selector(BrowserWindowController.moveFavoriteUp(_:)), keyEquivalent: "")
        item.representedObject = right
        browser.moveFavoriteUp(item)
        XCTAssertEqual(browser.favorites, [right, left])
        browser.removeFavorite(item)
        XCTAssertEqual(browser.favorites, [left])
        XCTAssertEqual(browser.tree.sections.first?.shown.map(\.url), [left])
    }

    func testAnOpenRequestRevealsAFileInItsFolder() async throws {
        let target = try file("other/pick.txt")
        let missing = root.appendingPathComponent("missing")
        XCTAssertEqual(OpenRequest.all([missing, target]), [.reveal([target])])
        await loaded(browser.left, until: { self.browser.left.selectedURLs == [target] }, after: { [self] in browser.handle(.reveal([target])) })
        guard case .failure? = OpenRequest.all([missing]).first else { return XCTFail("expected a failure") }
        XCTAssertEqual(OpenRequest.all([left]), [.folder(left)])
        XCTAssertEqual(OpenRequest.all([left], entersFolders: false), [.reveal([left])], "showing a folder means where it is")
    }

    func testAnOpenRequestTakesTheItemsOfEachFolderTogether() throws {
        let (a, b, c) = (try file("other/a.txt"), try file("other/b.txt"), try file("left/c.txt"))
        XCTAssertEqual(OpenRequest.all([a, c, right, b]), [.folder(right), .reveal([a, b]), .reveal([c])])
    }

    func testDropMovesWithinAVolumeAndCopiesAcross() {
        typealias Drag = DragReader
        XCTAssertEqual(Drag.operation([.copy, .move, .generic], local: true), .move)
        XCTAssertEqual(Drag.operation([.copy, .move, .generic], local: false), .copy)
        XCTAssertEqual(Drag.operation(.copy, local: true), .copy)
        XCTAssertEqual(Drag.operation(.generic, local: false), .move)
        XCTAssertEqual(Drag.operation([], local: true), [])
    }
}
