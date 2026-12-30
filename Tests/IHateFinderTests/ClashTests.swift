import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// What is asked when a name is taken, and what the answers do.
@MainActor
final class ClashTests: BrowserTestCase {
    override var initialFiles: [String] {
        ["left/a.txt", "left/b.txt", "left/자료/one.txt", "right/a.txt", "right/b.txt", "right/자료/two.txt"]
    }

    override func setUp() async throws {
        try await super.setUp()
        browser.decideConflict = nil
        browser.setDual(true)
    }

    private func titles(_ source: String, _ existing: String) -> [String] {
        Clash(root.appendingPathComponent(source), root.appendingPathComponent(existing), browser.left.session.ops).dialog().buttons.map(\.title)
    }

    private func applyToAll(_ sheet: NSWindow) throws {
        try XCTUnwrap(sheet.contentView?.all(NSButton.self).first { $0.title.hasSuffix("모두 적용") }).state = .on
    }

    func testReturnNeverThrowsAnythingAway() throws {
        XCTAssertEqual(titles("left/a.txt", "right/a.txt"), ["둘 다 유지", "바꾸기", "건너뛰기", "전체 작업 취소"])
        XCTAssertEqual(titles("left/자료", "right/자료"), ["합치기", "바꾸기", "건너뛰기", "둘 다 유지", "전체 작업 취소"])
        let dialog = Clash(left.appendingPathComponent("a.txt"), right.appendingPathComponent("a.txt"), browser.left.session.ops).dialog()
        XCTAssertEqual(dialog.buttons.first?.keyEquivalent, "\r")
        XCTAssertEqual(dialog.buttons.last?.keyEquivalent, "\u{1b}")
    }

    func testTheDialogTellsTheTwoApart() throws {
        let (new, old) = (try file("left/a.txt", "longer than before"), right.appendingPathComponent("a.txt"))
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: old.path)
        let view = try XCTUnwrap(Clash(new, old, browser.left.session.ops).dialog().accessoryView)
        let texts = view.all(NSTextField.self).map(\.stringValue)
        XCTAssertEqual(texts.filter { $0.contains("더 큼") }.count, 1, texts.joined(separator: "\n"))
        XCTAssertEqual(texts.filter { $0.contains("더 최신") }.count, 1)
        XCTAssertTrue(texts.contains(left.path))
    }

    func testAnAnswerForAllCoversFilesButNotFolders() async throws {
        browser.left.table.selectAll(nil)
        let settled = expectation(description: "operation")
        browser.onSettled = { settled.fulfill() }
        var asked: [String] = []
        let note = { (sheet: NSWindow) in
            let texts = sheet.contentView?.all(NSTextField.self).map(\.stringValue) ?? []
            asked += texts.filter { $0.contains("이미 있습니다") }
        }
        try await answer("합치기", prepare: note, after: { browser.copyToOther() })
        try await answer("건너뛰기", prepare: { note($0); try self.applyToAll($0) })
        await fulfillment(of: [settled], timeout: 5)
        XCTAssertEqual(asked.count, 2, "one for the folders and one for the files: \(asked)")
        XCTAssertEqual(names(right), ["a.txt", "b.txt", "자료"])
        XCTAssertEqual(names(right.appendingPathComponent("자료")), ["one.txt", "two.txt"], "what only one of them had is kept")
        XCTAssertEqual(names(left.appendingPathComponent("자료")), ["one.txt"])
        browser.onSettled = nil
    }

    func testReplacingPutsTheOldOneIntoTheTrashAndUndoingBringsItBack() async throws {
        let old = try file("right/a.txt", "old")
        select("a.txt")
        let settled = expectation(description: "operation")
        browser.onSettled = { settled.fulfill() }
        try await answer("바꾸기", after: { browser.copyToOther() })
        await fulfillment(of: [settled], timeout: 5)
        XCTAssertEqual(try String(contentsOf: old, encoding: .utf8), "x")
        XCTAssertEqual(names(bin).count, 1)
        await settle { self.browser.undoFileOperation() }
        XCTAssertEqual(try String(contentsOf: old, encoding: .utf8), "old")
    }

    // MARK: Questions that wait

    private var front: NSWindow? { NSApp.orderedWindows.first { $0.isVisible && $0.windowController is BrowserWindowController } }
    private var hasSheet: Bool { browser.window?.attachedSheet != nil }

    /// Another window, behind this one.
    private func windowBehind() -> BrowserWindowController {
        let other = BrowserWindowController(clipboard: browser.clipboard, store: nil, ops: browser.left.session.ops,
                                            workspace: browser.workspace, shared: browser.shared)
        other.window?.tabbingMode = .disallowed
        other.showWindow(nil)
        browser.showWindow(nil)
        browser.window?.contentView?.layoutSubtreeIfNeeded()
        return other
    }

    private func giveUp(_ other: BrowserWindowController) throws {
        let button = other.window?.attachedSheet?.contentView?.all(NSButton.self).first { $0.title == "전체 작업 취소" }
        try XCTUnwrap(button).performClick(nil)
        other.window?.close()
    }

    /// Copies b.txt to where one is already.
    private func copyTaken(in browser: BrowserWindowController) {
        browser.transfer([left.appendingPathComponent("b.txt")], to: right, move: false)
    }

    /// The system brings a window with a new sheet forward and gives it the keys.
    func testAQuestionBehindWaitsForTheEndOfTyping() async throws {
        let other = windowBehind()
        await drainMainQueue()
        select("a.txt")
        browser.beginRename()
        copyTaken(in: other)
        await look { other.current?.question != nil }
        XCTAssertNil(other.window?.attachedSheet)
        XCTAssertTrue(front === browser.window && browser.left.isRenaming, "the keys are still meant for the name")
        XCTAssertEqual(other.footer.stringValue, "대답을 기다리는 중")
        browser.window?.makeFirstResponder(browser.left.table)
        await look { other.window?.attachedSheet != nil }
        XCTAssertTrue(front === other.window)
        try giveUp(other)
    }

    func testAQuestionWaitsForANameInItsOwnWindowAndCanBeCancelledMeanwhile() async throws {
        select("a.txt")
        browser.beginRename()
        copyTaken(in: browser)
        await look { browser.current?.question != nil }
        browser.window?.makeFirstResponder(browser.left.table)
        await look { hasSheet }
        browser.window?.attachedSheet.map { browser.window?.endSheet($0, returnCode: .cancel) }
        await look { !browser.busy }
        _ = dismissAlert()
        select("a.txt")
        browser.beginRename()
        copyTaken(in: browser)
        await look { browser.current?.question != nil }
        XCTAssertFalse(hasSheet)
        await settle { self.browser.cancelCurrent() }
        XCTAssertTrue(browser.left.isRenaming, "the operation is over, and the name goes on")
    }

    /// Someone who has gone on with other keys would answer it with the next Return.
    func testAQuestionWaitsForARestFromTheKeys() async throws {
        browser.shared.lastKey = ProcessInfo.processInfo.systemUptime
        copyTaken(in: browser)
        await look { hasSheet }
        browser.window?.attachedSheet.map { browser.window?.endSheet($0, returnCode: .cancel) }
        await look { !browser.busy }
        _ = dismissAlert()
        browser.shared.lastKey = .greatestFiniteMagnitude
        copyTaken(in: browser)
        await look { browser.current?.question != nil }
        XCTAssertFalse(hasSheet)
        browser.shared.lastKey = 0
        await look { hasSheet }
        await settle { self.browser.cancelCurrent() }
    }

    /// The Return that answers one question must not put off the next.
    func testTheNextQuestionFollowsTheAnswer() async throws {
        try file("right/a.txt", "here")
        browser.transfer(["a.txt", "b.txt"].map(left.appendingPathComponent), to: right, move: false)
        await look { hasSheet }
        let first = browser.current?.question?.dialog
        browser.shared.lastKey = ProcessInfo.processInfo.systemUptime
        browser.window?.attachedSheet.map { browser.window?.endSheet($0, returnCode: .alertFirstButtonReturn) }
        await look { browser.current?.question.map { $0.dialog !== first } == true }
        XCTAssertGreaterThan(try XCTUnwrap(browser.current).asked, browser.shared.lastKey)
        await settle { self.browser.cancelCurrent() }
    }

    /// How something went is still worth knowing when its tab was closed before it could be said.
    func testAReportComesUpInAnotherWindowWhenItsOwnIsClosed() async throws {
        var launched: [BrowserWindowController.Launch] = []
        // Nobody else holds on to a closed tab either.
        var other: BrowserWindowController? = windowBehind()
        await drainMainQueue()
        select("a.txt")
        browser.beginRename()
        other?.launch = { launched.append($0) }
        other?.moveToTrash([left.appendingPathComponent("gone.txt")])
        await look { other?.busy == false }
        XCTAssertNil(other?.window?.attachedSheet)
        other?.window?.close()
        other = nil
        browser.window?.makeFirstResponder(browser.left.table)
        await look { hasSheet }
        browser.window?.attachedSheet.map { browser.window?.endSheet($0, returnCode: .alertSecondButtonReturn) }
        await look { !launched.isEmpty }
        XCTAssertEqual(launched, [.finder(left)])
    }

    func testAnOperationThatWasCancelledAsksNothingMore() async throws {
        let (gate, source, existing) = (DispatchSemaphore(value: 0), left.appendingPathComponent("a.txt"), right.appendingPathComponent("a.txt"))
        browser.run(FileOperation("복사", undo: nil) { _, _, questions in
            gate.wait()
            _ = questions.resolve(source, existing)
            return []
        })
        browser.cancelCurrent()
        await settle { gate.signal() }
        XCTAssertFalse(hasSheet)
    }

    private weak var asking: BrowserWindowController?
    private var stayed: [Bool] = []

    /// Ends the press once the question is there.
    private func waitForQuestion() {
        guard let asking, asking.current?.question != nil else { return DispatchQueue.main.async { [self] in waitForQuestion() } }
        stayed.append(asking.window?.attachedSheet == nil && front === browser.window)
        browser.left.session.reload()
    }

    func testAQuestionBehindWaitsForTheEndOfAClick() throws {
        let (other, table) = (windowBehind(), browser.left.table)
        asking = other
        try press(table, at: NSPoint(x: 40, y: table.rect(ofRow: 0).midY)) {
            copyTaken(in: other)
            waitForQuestion()
        }
        XCTAssertEqual(stayed, [true])
        let came = NSPredicate { _, _ in MainActor.assumeIsolated { other.window?.attachedSheet != nil } }
        wait(for: [XCTNSPredicateExpectation(predicate: came, object: nil)], timeout: 5)
        XCTAssertTrue(front === other.window)
        try giveUp(other)
    }

    // MARK: Giving up

    func testCancellingTheWholeOperationLeavesTheRest() async throws {
        try file("left/c.txt")
        await reload()
        browser.left.table.selectAll(nil)
        let settled = expectation(description: "operation")
        browser.onSettled = { settled.fulfill() }
        try await answer("전체 작업 취소", after: { browser.copyToOther() })
        await fulfillment(of: [settled], timeout: 5)
        XCTAssertEqual(names(right), ["a.txt", "b.txt", "자료"])
        XCTAssertEqual(names(right.appendingPathComponent("자료")), ["two.txt"])
        browser.onSettled = nil
        _ = dismissAlert()
    }

    /// A new name can be that of another folder, and putting the two together stops like any other operation.
    func testCancellingWhileARenamedFolderIsMergedLeavesTheRest() async throws {
        for name in ["a.txt", "z.txt"] { try file("left/자료/\(name)") }
        let (folder, old) = (left.appendingPathComponent("자료"), try file("left/기록/one.txt", "old"))
        let taken = old.deletingLastPathComponent()
        await reload()
        browser.decideConflict = { item, _ in item.lastPathComponent == "자료" ? .merge : nil }
        await settle { self.browser.rename(folder, to: "기록") }
        XCTAssertEqual(browser.lastOutcomes.map(\.label), ["완료", "취소", "미처리"])
        XCTAssertEqual(names(folder), ["one.txt", "z.txt"])
        XCTAssertEqual(names(taken), ["a.txt", "one.txt"], "what was done by then stays")
        XCTAssertEqual(try String(contentsOf: old, encoding: .utf8), "old")
        _ = dismissAlert()
        await settle { self.browser.undoFileOperation() }
        XCTAssertEqual(names(folder), ["a.txt", "one.txt", "z.txt"])
        XCTAssertEqual(names(taken), ["one.txt"])
    }
}
