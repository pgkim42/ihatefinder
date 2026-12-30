import AppKit
import XCTest
@testable import IHateFinderCore
@testable import IHateFinder

/// Working on while a long operation runs.
@MainActor
final class OperationsTests: BrowserTestCase {
    override var initialFiles: [String] { ["left/a.txt", "left/b.txt", "left/c.txt", "left/box/inner.txt", "other/x.txt"] }
    private var other: URL { root.appendingPathComponent("other") }

    private func url(_ name: String) -> URL { left.appendingPathComponent(name) }

    func testQuickWorkGoesOnAndTransfersTakeTurns() async throws {
        let gate = hold()
        XCTAssertTrue(browser.operationsButton.isHidden)
        browser.transfer([url("a.txt")], to: right, move: false)
        browser.transfer([url("a.txt")], to: right, move: false)
        XCTAssertFalse(browser.operationsButton.isHidden)
        XCTAssertEqual(browser.operations.map(\.status), ["진행 중", "대기 중", "대기 중"])
        await settle { [self] in browser.newFolder() }
        XCTAssertTrue(names(left).contains("새 폴더"), "a new folder does not wait")
        await settle { [self] in browser.rename(url("b.txt"), to: "renamed.txt") }
        XCTAssertTrue(names(left).contains("renamed.txt"))
        XCTAssertEqual(names(right), [], "transfers wait")
        await finishAll(3) { gate.signal() }
        XCTAssertEqual(names(right), ["a (1).txt", "a.txt"])
        XCTAssertFalse(browser.busy)
        XCTAssertTrue(browser.cancelButton.isHidden)
    }

    func testItemsInUseAreLeftAlone() async throws {
        let copying = hold([url("box")], to: other)
        for refused in [{ [self] in browser.rename(url("box"), to: "new") }, { [self] in browser.rename(url("box/inner.txt"), to: "new") },
                        { [self] in browser.rename(other, to: "new") }] {
            refused()
            XCTAssertTrue(dismissAlert())
            XCTAssertEqual(browser.operations.count, 1)
        }
        browser.transfer([url("box")], to: right, move: true)
        XCTAssertFalse(dismissAlert(), "a move may wait for the copy to finish")
        browser.transfer([url("box/inner.txt")], to: right, move: false)
        XCTAssertTrue(dismissAlert(), "but nothing can count on what it will take away")
        await settle { [self] in browser.rename(url("a.txt"), to: "free.txt") }
        XCTAssertTrue(names(left).contains("free.txt"))
        await finishAll(2) { copying.signal() }
        XCTAssertEqual(names(right), ["box"])
    }

    func testCancellingAWaitingOperationChangesNothingAndTheRestRun() async throws {
        let gate = hold()
        browser.transfer([url("a.txt")], to: right, move: false)
        browser.transfer([url("b.txt")], to: right, move: false)
        _ = browser.operationList.view
        browser.operationList.cancelButtons[1].performClick(nil)
        XCTAssertEqual(browser.operations.map(\.status), ["진행 중", "대기 중"])
        await finishAll(2) { gate.signal() }
        XCTAssertEqual(names(right), ["b.txt"])
    }

    func testAMoveWithinADiskDoesNotWaitForACopy() async throws {
        let gate = hold([url("box")], to: other)
        await settle { [self] in browser.transfer([url("a.txt")], to: right, move: true) }
        XCTAssertEqual(names(right), ["a.txt"])
        XCTAssertEqual(browser.operations.map(\.status), ["진행 중"], "the copy goes on")
        browser.undoFileOperation()
        XCTAssertEqual(browser.operations.count, 2, "what was asked for last can be undone meanwhile")
        await finishAll(2) { gate.signal() }
        XCTAssertTrue(names(left).contains("a.txt"))
        XCTAssertNotNil(browser.redoTitle)
    }

    /// Merges the box on the left into the one on the right until the gate opens, and has the way back wait for that.
    private func mergeAndWait() throws -> DispatchSemaphore {
        try file("right/box/other.txt")
        let gate = DispatchSemaphore(value: 0)
        let merging = FileOperation("합치기", undo: nil) { _, _, _ in
            gate.wait()
            return []
        }
        (merging.items, merging.destination, merging.changesItems, merging.isQuick) = ([url("box")], right, true, true)
        browser.run(merging)
        browser.decideConflict = { _, _ in .merge }
        browser.transfer([right.appendingPathComponent("box")], to: left, move: true)
        XCTAssertEqual(browser.operations.map(\.status), ["진행 중", "대기 중"])
        XCTAssertTrue(browser.current === merging)
        return gate
    }

    /// Merged one way and then back, each of two equal files would be thrown away because of the other.
    func testWhatIsBeingMergedIntoIsNotMovedAwayMeanwhile() async throws {
        let gate = try mergeAndWait()
        await settle { [self] in browser.transfer([url("a.txt")], to: other, move: true) }
        XCTAssertEqual(browser.operations.map(\.status), ["진행 중", "대기 중"], "what has nothing to do with it goes on")
        await finishAll(2) { gate.signal() }
        XCTAssertEqual(names(url("box")), ["inner.txt", "other.txt"])
        XCTAssertEqual(names(right), [])
    }

    func testWhatStoodBehindACancelledOperationBegins() async throws {
        let gate = try mergeAndWait()
        browser.transfer([url("a.txt")], to: right, move: false)
        XCTAssertEqual(browser.operations.map(\.status), ["진행 중", "대기 중", "대기 중"])
        await settle { [self] in browser.cancel(browser.operations[1]) }
        XCTAssertEqual(names(right), ["a.txt", "box"])
        XCTAssertEqual(browser.operations.map(\.status), ["진행 중"])
        await finishAll(1) { gate.signal() }
    }

    /// Zipping counts bytes and not files, and the root of the disk is not what it is at.
    func testProgressWithoutAFileSaysWhatItIsAbout() async throws {
        for (file, end) in [(nil, " · ‘box’ 압축"), (url("box"), " · 완료 0/1 · box")] {
            let gate = DispatchSemaphore(value: 0)
            let zipping = FileOperation("‘box’ 압축", undo: nil) { _, job, _ in
                job.phase(.copying(500, of: 2_000), file: file)
                gate.wait()
                return []
            }
            browser.run(zipping)
            XCTAssertEqual(browser.footer.stringValue, "‘box’ 압축")
            await look { zipping.progress != nil }
            XCTAssertTrue(browser.footer.stringValue.hasSuffix(end), browser.footer.stringValue)
            XCTAssertEqual(zipping.status.contains("완료"), file != nil, zipping.status)
            await finishAll(1) { gate.signal() }
        }
    }

    func testProgressKeepsTheCancelButtonsInPlace() async throws {
        let gate = hold()
        browser.transfer([url("a.txt")], to: right, move: false)
        let before = browser.operationList.cancelButtons
        browser.operationList.show(browser.operations)
        XCTAssertTrue(zip(before, browser.operationList.cancelButtons).allSatisfy { $0 === $1 })
        browser.operations.last.map(browser.cancel)
        await settle { gate.signal() }
    }

    func testAFinishedCopyDoesNotReplaceANewSelection() async throws {
        select("a.txt")
        browser.copy(nil)
        let gate = hold()
        browser.paste(nil)
        select("b.txt")
        await finishAll(2) { gate.signal() }
        await loaded(browser.left, until: { self.browser.left.rows.contains { $0.name == "a (1).txt" } })
        XCTAssertEqual(browser.left.selection.map(\.name), ["b.txt"])
    }

    /// A copy into the shown folder makes it read itself again and again.
    func testCommandsStayOnWhileTheFolderIsReadAgain() async throws {
        select("a.txt")
        browser.left.session.reload()
        XCTAssertTrue(browser.left.session.isLoading)
        XCTAssertTrue(browser.canPerform(#selector(BrowserWindowController.copy(_:))))
        browser.left.navigate(to: other)
        XCTAssertFalse(browser.canPerform(#selector(BrowserWindowController.copy(_:))), "the shown files are about to go")
        await loaded(browser.left, until: { self.browser.left.session.url.path == self.other.path })
    }

    func testEscapeAndClosingLeaveTheOperationRunning() async throws {
        browser.showWindow(nil)
        await drainMainQueue()
        let window = try XCTUnwrap(browser.window)
        let gate = hold()
        window.makeFirstResponder(browser.left.table)
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                                    charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        NSApp.sendEvent(escape)
        XCTAssertEqual(browser.operations.first?.job?.isCancelled, false)
        XCTAssertFalse(browser.windowShouldClose(window))
        XCTAssertTrue(dismissAlert())
        browser.cancelButton.performClick(nil)
        XCTAssertEqual(browser.operations.first?.job?.isCancelled, true)
        await settle { gate.signal() }
        XCTAssertTrue(browser.windowShouldClose(window))
    }

    /// Everything else that comes up waits for the end of a name. By then nobody would know what this was about.
    func testABusyTabSaysAtOnceWhyItStaysEvenWhileANameIsEdited() async throws {
        browser.showWindow(nil)
        await drainMainQueue()
        let gate = hold()
        select("a.txt")
        browser.beginRename()
        let editor = browser.window?.firstResponder as? NSTextView
        editor?.string = "z.txt"
        editor?.didChangeText()
        browser.closeTab(nil)
        XCTAssertTrue(dismissAlert())
        await look { browser.operations.count == 1 }
        XCTAssertEqual(names(left), ["b.txt", "box", "c.txt", "z.txt"])
        await settle { gate.signal() }
    }

    /// Tabs do not wait for each other, so a move that would wait for its turn in the same tab is refused in another.
    func testWhatAnotherTabUsesIsLeftAlone() async throws {
        let tab = BrowserWindowController(clipboard: browser.clipboard, store: nil, ops: browser.left.session.ops, workspace: browser.workspace,
                                          shared: browser.shared)
        defer { tab.window?.close() }
        select("b.txt")
        await settle { [self] in browser.trash() }
        XCTAssertNotNil(tab.shared.entry(.undo))
        let gate = hold([url("a.txt")], to: right)
        XCTAssertFalse(tab.busy, "each tab has its own operations")
        XCTAssertNil(tab.shared.entry(.undo), "but nothing is undone before the last thing asked for in any of them")
        tab.transfer([url("a.txt")], to: other, move: true)
        XCTAssertFalse(tab.busy)
        let refusal = try XCTUnwrap(tab.window?.attachedSheet)
        tab.window?.endSheet(refusal)
        XCTAssertEqual(browser.operations.map(\.status), ["진행 중"])
        await settle { gate.signal() }
        XCTAssertFalse(browser.busy)
        let moved = expectation(description: "operation")
        tab.onSettled = { moved.fulfill() }
        tab.transfer([url("a.txt")], to: other, move: true)
        XCTAssertTrue(tab.busy)
        XCTAssertFalse(browser.busy)
        await fulfillment(of: [moved], timeout: 5)
        XCTAssertEqual(names(other), ["a.txt", "x.txt"])
    }
}
