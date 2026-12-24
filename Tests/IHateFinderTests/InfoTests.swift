import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// Items their owner protected from changes.
@MainActor
final class InfoTests: BrowserTestCase {
    override var initialFiles: [String] { ["left/a.txt", "left/box/b.txt", "left/box/c.txt"] }
    private var ops: FileOps { browser.left.session.ops }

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
}
