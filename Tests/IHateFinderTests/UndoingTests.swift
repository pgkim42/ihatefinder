import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// Undoing, doing again, and the one history that all windows have.
@MainActor
final class UndoingTests: BrowserTestCase {
    private typealias Browser = BrowserWindowController
    override var initialFiles: [String] { ["left/a.txt", "left/b.txt"] }

    func testUndoneWorkCanBeDoneAgainUntilSomethingNewIsDone() async throws {
        let (undo, redo) = (#selector(Browser.undoFileOperation), #selector(Browser.redoFileOperation))
        select("a.txt")
        await settle { self.browser.trash() }
        XCTAssertFalse(browser.canPerform(redo), "nothing has been undone")
        await settle { self.browser.undoFileOperation() }
        XCTAssertEqual(names(left), ["a.txt", "b.txt"])
        XCTAssertFalse(browser.canPerform(undo))
        XCTAssertEqual(browser.redoTitle, "휴지통으로 보내기")
        await settle { self.browser.redoFileOperation() }
        XCTAssertEqual(names(left), ["b.txt"])
        await settle { self.browser.undoFileOperation() }
        XCTAssertEqual(names(left), ["a.txt", "b.txt"], "and back again")
        await settle { self.browser.newFolder() }
        XCTAssertNil(browser.redoTitle, "after something new there is no way back to what was undone")
        XCTAssertEqual(browser.undoTitle, "새로 만들기")
    }

    func testEveryTabUndoesTheLastThingThatWasDone() async throws {
        let tab = Browser(clipboard: browser.clipboard, store: nil, ops: browser.left.session.ops, workspace: browser.workspace, shared: browser.shared)
        defer { tab.window?.close() }
        await loaded(tab.left)
        select("a.txt")
        await settle { self.browser.trash() }
        XCTAssertEqual(tab.undoTitle, "휴지통으로 보내기")
        let undone = expectation(description: "undone")
        tab.onSettled = { undone.fulfill() }
        tab.undoFileOperation()
        await fulfillment(of: [undone], timeout: 5)
        XCTAssertEqual(names(left), ["a.txt", "b.txt"])
        XCTAssertEqual(browser.redoTitle, "휴지통으로 보내기")
    }

    private weak var closed: Browser?

    /// Does something in a tab of its own and closes that.
    private func workAndClose() async {
        let tab = Browser(clipboard: browser.clipboard, store: nil, ops: browser.left.session.ops, workspace: browser.workspace, shared: browser.shared)
        closed = tab
        _ = tab.left.view
        await loaded(tab.left)
        select("a.txt", in: tab.left)
        let done = expectation(description: "operation")
        tab.onSettled = { done.fulfill() }
        tab.trash()
        await fulfillment(of: [done], timeout: 5)
        tab.window?.close()
    }

    func testAClosedTabLeavesOnlyItsHistory() async throws {
        await workAndClose()
        await look { closed == nil }
        XCTAssertEqual(browser.undoTitle, "휴지통으로 보내기")
        await settle { self.browser.undoFileOperation() }
        XCTAssertEqual(names(left), ["a.txt", "b.txt"])
    }

    func testUndoingWaitsForWhatWasAskedForLast() async throws {
        select("a.txt")
        await settle { self.browser.trash() }
        let gate = hold()
        XCTAssertFalse(browser.canPerform(#selector(Browser.undoFileOperation)), "the last thing is still under way")
        await settle { gate.signal() }
        XCTAssertTrue(browser.canPerform(#selector(Browser.undoFileOperation)))
    }

    func testTheHistoryKeepsTheOrderThingsWereAskedForIn() {
        let history = History()
        let entry = { (id: Int, title: String) in History.Entry(id: id, title: title, steps: []) }
        history.record(entry(2, "이름 바꾸기"))
        history.record(entry(1, "긴 복사"))
        XCTAssertEqual(history.last(.undo)?.title, "이름 바꾸기", "a long copy ends after things that were asked for later")
        history.push(entry(4, "되돌린 일"), direction: .redo)
        history.record(entry(3, "먼저 시작한 일"))
        XCTAssertEqual(history.last(.redo)?.title, "되돌린 일", "what was asked for before the undo does not count as new")
        history.record(entry(5, "새 일"))
        XCTAssertNil(history.last(.redo))
        for id in 6...80 { history.record(entry(id, "\(id)")) }
        for id in (31...80).reversed() {
            XCTAssertEqual(history.last(.undo)?.id, id)
            history.drop(id, .undo)
        }
        XCTAssertNil(history.last(.undo), "only the last fifty are kept")
    }

    func testAnUndoThatStaysBlockedCanBeGivenUp() async throws {
        select("a.txt")
        await settle { self.browser.trash() }
        select("b.txt")
        await settle { self.browser.transfer(self.browser.left.selectedURLs, to: self.left, move: false) }
        await settle { self.browser.undoFileOperation() }
        try file("left/a.txt", "newer")
        await settle { self.browser.undoFileOperation() }
        XCTAssertEqual(browser.undoTitle, "휴지통으로 보내기", "it can be tried again")
        let offer = "이 실행 취소 기록 버리기"
        let sheet = try XCTUnwrap(browser.window?.attachedSheet)
        try XCTUnwrap(sheet.contentView?.all(NSButton.self).first { $0.title == offer }).performClick(nil)
        XCTAssertNil(browser.undoTitle)
    }
}
