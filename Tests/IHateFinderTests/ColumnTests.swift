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

    func testResultsCanBeInTheOrderOfTheirFolders() async throws {
        let found = { (names: [String]) in { self.pane.rows.map(\.name) == names } }
        await loaded(pane, until: found(["1.txt", "2.txt", "z.txt"]), after: { self.pane.runSearch(.subfolders("txt"), restoring: nil) })
        XCTAssertEqual(columns().prefix(2), ["name", FileTableView.location])
        select("2.txt")
        let order = { (ascending: Bool) in [NSSortDescriptor(key: FileTableView.location, ascending: ascending)] }
        await loaded(pane, until: found(["z.txt", "2.txt", "1.txt"]), after: { self.pane.table.sortDescriptors = order(true) })
        XCTAssertEqual(pane.selection.map(\.name), ["2.txt"])
        await loaded(pane, until: found(["1.txt", "2.txt", "z.txt"]), after: { self.pane.table.sortDescriptors = order(false) })
        XCTAssertTrue(pane.clearLens())
        XCTAssertEqual(pane.table.sortDescriptors.first?.key, SortColumn.name.rawValue, "a folder alone has no such order")
        XCTAssertFalse(columns().contains(FileTableView.location))
    }

    func testResultsFollowWhatHappensToThem() async throws {
        await loaded(pane, until: { self.pane.rows.count == 3 }, after: { self.pane.runSearch(.subfolders("txt"), restoring: nil) })
        select("1.txt")
        browser.rename(left.appendingPathComponent("b/1.txt"), to: "9.txt")
        await loaded(pane, until: { self.pane.rows.map(\.name) == ["2.txt", "9.txt", "z.txt"] })
        XCTAssertEqual(pane.selection.map(\.name), ["9.txt"])
        await loaded(pane, until: { self.pane.rows.map(\.name) == ["2.txt", "z.txt"] }, after: { self.browser.trash() })
        XCTAssertTrue(pane.isSearching)
    }
}
