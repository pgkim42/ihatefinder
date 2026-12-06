import AppKit
import XCTest
@testable import IHateFinder

@MainActor
final class LayoutTests: BrowserTestCase {
    /// Long paths must truncate, not widen the panes past the window.
    func testDualPanesShareTheWindowWidth() async throws {
        try file("left/" + String(repeating: "long-folder-name-", count: 12) + "/x")
        browser.showWindow(nil)
        await drainMainQueue()
        browser.setDual(true)
        let content = try XCTUnwrap(browser.window?.contentView)
        content.layoutSubtreeIfNeeded()
        let widths = [browser.tree.view, browser.left.view, browser.right.view].map(\.frame.width)
        XCTAssertTrue((160...240).contains(widths[0]), "sidebar \(widths[0])")
        XCTAssertGreaterThanOrEqual(min(widths[1], widths[2]), 260)
        XCTAssertLessThan(abs(widths[1] - widths[2]), 20, "dual panes split the width")
        XCTAssertLessThanOrEqual(widths.reduce(0, +), content.frame.width)
    }
}
