import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// The columns of the list and what they are sorted by.
@MainActor
final class ColumnTests: BrowserTestCase {
    override var initialFiles: [String] { ["left/a/2.txt", "left/b/1.txt", "left/z.txt"] }
    private var pane: FilePaneController { browser.left }

    private func columns(_ pane: FilePaneController? = nil) -> [String] {
        (pane ?? browser.left).table.tableColumns.filter { !$0.isHidden }.map(\.identifier.rawValue)
    }

    func testANarrowPaneKeepsTheNameAndTheSize() {
        pane.table.fitColumns(to: 300)
        XCTAssertEqual(columns(), ["name", "size"])
        pane.table.fitColumns(to: 420)
        XCTAssertEqual(columns(), ["name", "modified", "size"], "the date comes back first")
        pane.table.fitColumns(to: 2_000)
        XCTAssertEqual(columns(), ["name", "modified", "kind", "size"])
    }
}
