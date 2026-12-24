import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// The sheet with what is known about items.
@MainActor
final class InfoTests: BrowserTestCase {
    override var initialFiles: [String] { ["left/a.txt", "left/box/b.txt", "left/box/c.txt"] }
    private var ops: FileOps { browser.left.session.ops }

    private func sheet(_ names: String...) -> InfoSheet {
        InfoSheet(InfoSheet.Facts(names.map(left.appendingPathComponent), ops), ops)
    }

    func testTheLockIsShownAndChanged() throws {
        let item = left.appendingPathComponent("a.txt")
        let one = sheet("a.txt")
        XCTAssertEqual(one.lock.state, .off)
        one.lock.performClick(nil)
        XCTAssertEqual(ops.locked([item]), [item])
        XCTAssertEqual(sheet("a.txt").lock.state, .on)
        let both = sheet("a.txt", "box")
        XCTAssertEqual(both.lock.state, .mixed, "only one of them is locked")
        one.lock.performClick(nil)
        XCTAssertEqual(ops.locked([item]), [])
    }

    func testALockedItemIsOnlyChangedAfterAYes() async throws {
        let item = left.appendingPathComponent("a.txt")
        ops.setLocked(item, true)
        defer { ops.setLocked(item, false) }
        await reload()
        select("a.txt")
        // The question belongs to the window of the operation, and the rest of the app goes on.
        let ended = expectation(description: "operation")
        browser.onSettled = { ended.fulfill() }
        try await answer("취소", after: { browser.trash() })
        await fulfillment(of: [ended], timeout: 5)
        XCTAssertEqual(names(left), ["a.txt", "box"])
        browser.decideUnlock = { XCTAssertEqual($0, .unlock("‘a.txt’")); return true }
        await settle { self.browser.trash() }
        XCTAssertEqual(names(left), ["box"])
        await settle { self.browser.undoFileOperation() }
        XCTAssertEqual(names(left), ["a.txt", "box"])
    }

    func testSeveralItemsAreAddedUp() async throws {
        select("a.txt", "box")
        try await answer("닫기", prepare: { sheet in
            let texts = sheet.contentView?.all(NSTextField.self).map(\.stringValue) ?? []
            XCTAssertTrue(texts.contains("2개"), texts.joined(separator: "\n"))
            XCTAssertTrue(texts.contains(self.left.path))
        }, after: { browser.showInfo() })
        let sum = try IHateFinderCore.measure([left.appendingPathComponent("a.txt"), left.appendingPathComponent("box")], job: FileJob())
        XCTAssertTrue(InfoSheet.text(sum).hasSuffix("파일 3개 · 폴더 1개"), InfoSheet.text(sum))
    }

    func testReturnAndEscBothCloseIt() async throws {
        XCTAssertEqual(sheet("a.txt").alert.buttons.map(\.keyEquivalent), ["\r"])
        let shown = expectation(forNotification: NSWindow.willBeginSheetNotification, object: browser.window)
        browser.showInfo()
        await fulfillment(of: [shown], timeout: 5)
        await drainMainQueue()
        let sheet = try XCTUnwrap(browser.window?.attachedSheet)
        NSApp.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: sheet.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
        XCTAssertFalse(dismissAlert())
    }

    func testWithoutASelectionItIsAboutTheOpenFolder() async throws {
        try await answer("닫기", prepare: { sheet in
            let texts = sheet.contentView?.all(NSTextField.self).map(\.stringValue) ?? []
            XCTAssertTrue(texts.contains(self.left.path), texts.joined(separator: "\n"))
        }, after: { browser.showInfo() })
    }
}
