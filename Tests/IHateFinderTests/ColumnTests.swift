import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// The columns of the list and what they are sorted by.
@MainActor
final class ColumnTests: BrowserTestCase {
    private typealias Browser = BrowserWindowController
    override var initialFiles: [String] { ["left/a/2.txt", "left/b/1.txt", "left/z.txt"] }
    private var pane: FilePaneController { browser.left }

    private func columns(_ pane: FilePaneController? = nil) -> [String] {
        (pane ?? browser.left).table.tableColumns.filter { !$0.isHidden }.map(\.identifier.rawValue)
    }

    private func toggle(_ column: SortColumn) { browser.toggleColumn(Browser.item("", nil, column.rawValue)) }

    func testColumnsComeAndGoInEveryPane() {
        for table in [browser.left.table, browser.right.table] { table.fitColumns(to: 2_000) }
        XCTAssertEqual(columns(), ["name", "modified", "kind", "size"])
        toggle(.kind)
        toggle(.created)
        for pane in [browser.left, browser.right] {
            pane.table.fitColumns(to: 2_000)
            XCTAssertEqual(columns(pane), ["name", "modified", "size", "created"])
        }
        let item = Browser.item("", #selector(Browser.toggleColumn(_:)), SortColumn.created.rawValue)
        XCTAssertTrue(browser.validateMenuItem(item))
        XCTAssertEqual(item.state, .on)
        browser.resetColumns()
        pane.table.fitColumns(to: 2_000)
        XCTAssertEqual(columns(), ["name", "modified", "kind", "size"])
    }

    func testANarrowPaneKeepsTheNameAndTheSize() {
        pane.table.fitColumns(to: 300)
        XCTAssertEqual(columns(), ["name", "size"])
        pane.table.fitColumns(to: 420)
        XCTAssertEqual(columns(), ["name", "modified", "size"], "the date comes back first")
        pane.table.fitColumns(to: 2_000)
        XCTAssertEqual(columns(), ["name", "modified", "kind", "size"])
        XCTAssertEqual(browser.shared.settings.current.columns, Preferences().columns, "want of room is not a choice")
    }

    func testTheTrashShowsWhatWasDeletedLast() async throws {
        try file("bin/old.txt")
        await open(bin, until: { self.pane.rows.count == 1 && self.pane.session.sort.column == .added })
        pane.table.fitColumns(to: 2_000)
        XCTAssertEqual(columns().prefix(2), ["name", "added"])
        XCTAssertEqual(pane.table.tableColumns[1].headerCell.stringValue, "삭제한 날짜")
        XCTAssertFalse(pane.session.sort.ascending)
        pane.table.fitColumns(to: 420)
        XCTAssertEqual(columns(), ["name", "added", "size"], "what the list is sorted by goes last")
        await open(left, until: { self.pane.session.sort.column == .name })
        XCTAssertEqual(pane.session.sort, Sort(), "other folders keep their own order")
        XCTAssertFalse(columns().contains("added"))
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

    func testFoldersAreAddedUpWhenAskedFor() async throws {
        try file("left/a/big", String(repeating: "x", count: 500))
        try file("left/Tool.app/Contents/tool", String(repeating: "x", count: 700))
        await reload()
        let size = try XCTUnwrap(pane.table.tableColumn(withIdentifier: .init("size")))
        let folder = try XCTUnwrap(pane.rows.first { $0.name == "a" })
        let app = try XCTUnwrap(pane.rows.first { $0.name == "Tool.app" })
        XCTAssertEqual(pane.text(folder, in: size), "—")
        pane.sizes.clear()
        let job = expectation(description: "sum")
        job.assertForOverFulfill = false
        pane.sizes = FolderSizes { [pane] in if pane.sizes[folder.url] != nil, pane.sizes[app.url] != nil { job.fulfill() } }
        browser.toggleFolderSizes()
        await fulfillment(of: [job], timeout: 5)
        XCTAssertEqual(pane.sizes[folder.url], 501)
        XCTAssertEqual(pane.text(app, in: size), ByteCountFormatter.string(fromByteCount: 700, countStyle: .file))
        browser.toggleFolderSizes()
        XCTAssertEqual(pane.text(folder, in: size), "—")
    }

    func testFoldersTakeTheirPlaceByWhatTheyAddUpTo() async throws {
        try file("left/b/big", String(repeating: "x", count: 5_000))
        await reload()
        let names = { self.pane.rows.map(\.name) }
        await loaded(pane, after: { self.pane.sort(by: .size) })
        XCTAssertEqual(names(), ["a", "b", "z.txt"])
        select("a")
        await loaded(pane, until: { names() == ["b", "a", "z.txt"] }, after: { self.browser.toggleFolderSizes() })
        XCTAssertEqual(pane.selection.map(\.name), ["a"])
        select("a", "b")
        XCTAssertTrue(pane.summary().0.hasSuffix("폴더 2개 선택, " + ByteCountFormatter.string(fromByteCount: 5_002, countStyle: .file)), pane.summary().0)
        await loaded(pane, until: { names() == ["b", "a", "z.txt"] }, after: { self.pane.refresh() })
        await loaded(pane, until: { names() == ["a", "b", "z.txt"] }, after: { self.browser.toggleFolderSizes() })
        XCTAssertTrue(pane.summary().0.hasSuffix("폴더 2개 선택"), pane.summary().0)
    }

    func testFoundFoldersTakeTheirPlaceToo() async throws {
        for name in ["left/a/x1/small", "left/b/x2/big"] { try file(name, String(repeating: "x", count: name.hasSuffix("big") ? 5_000 : 5)) }
        await reload()
        pane.sort(by: .size)
        let found = { (names: [String]) in { self.pane.rows.map(\.name) == names } }
        await loaded(pane, until: found(["x1", "x2"]), after: { self.pane.runSearch(.subfolders("x*"), restoring: nil) })
        await loaded(pane, until: found(["x2", "x1"]), after: { self.browser.toggleFolderSizes() })
        browser.toggleFolderSizes()
    }

    // MARK: Orders that overtake each other

    /// Waits for what a serial queue has been given, and for its results to arrive.
    private func finish(_ queue: DispatchQueue) async {
        queue.sync {}
        await drainMainQueue()
    }

    /// Asks for the opposite order, and for the first one again before that has been worked out.
    private func turnBack(after change: () -> Void = {}) async {
        await loaded(pane, until: { self.pane.rows.count == 3 }, after: { self.pane.runSearch(.subfolders("txt"), restoring: nil) })
        let (slow, quick) = (DispatchQueue(label: "ihf.slow"), DispatchQueue(label: "ihf.quick"))
        slow.suspend()
        pane.resultsQueue = slow
        pane.sortChanged(Sort(ascending: false))
        change()
        pane.resultsQueue = quick
        pane.sortChanged(Sort())
        await finish(quick)
        slow.resume()
        await finish(slow)
        // What came too late may have to be worked out again.
        await finish(quick)
    }

    func testAnOrderThatComesTooLateIsNotShown() async {
        await turnBack()
        XCTAssertEqual(pane.rows.map(\.name), ["1.txt", "2.txt", "z.txt"])
    }

    func testResultsThatFollowAnOperationKeepTheLastOrder() async {
        await turnBack(after: { pane.updateResults(after: pane.session.ops.trash([left.appendingPathComponent("b/1.txt")])) })
        XCTAssertEqual(pane.rows.map(\.name), ["2.txt", "z.txt"])
    }
}
