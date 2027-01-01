import XCTest
import IHateFinderCore
@testable import IHateFinder

@MainActor
final class SearchRenameOrderTests: BrowserTestCase {
    private var old: URL { left.appendingPathComponent("report-old.txt") }
    private var renamed: URL { left.appendingPathComponent("report-renamed.txt") }
    private var keeper: URL { left.appendingPathComponent("report-keeper.txt") }
    private var query: SearchQuery { .mac(SpotlightQuery("report", namesOnly: true, isInside: true)) }

    func testRenameFinishesWhileSpotlightStillHasTheOldPath() async throws {
        let (entered, release) = (expectation(description: "Spotlight is reading the old index"), DispatchSemaphore(value: 0))
        let indexed = [old, keeper]
        try await installOps { ops in
            ops.spotlight = { _, _, _ in
                entered.fulfill()
                guard release.wait(timeout: .now() + 10) == .success else { throw POSIXError(.ETIMEDOUT) }
                return indexed
            }
        }
        let pane = browser.left
        pane.runSearch(query, restoring: nil)
        await fulfillment(of: [entered], timeout: 5)

        await settle { [self] in browser.rename(old, to: renamed.lastPathComponent) }
        assertRenamedOnDisk()
        guard case .search(_, .running) = pane.lens else {
            release.signal()
            return XCTFail("The rename must finish without waiting for Spotlight")
        }
        XCTAssertEqual(pane.rows.map(\.url), [])
        let old = old
        pane.onShow = { XCTAssertFalse(pane.rows.contains { $0.url == old }, "An obsolete indexed path must never be shown") }
        defer { pane.onShow = nil }
        release.signal()
        await look { pane.searchJob == nil && pane.updates == 0 }

        XCTAssertEqual(pane.rows.map(\.url), [keeper], "A matching new path not yet indexed is not added to Spotlight results")
    }

    func testSpotlightFindsTheOriginalWhileAnEarlierRenameIsWaitingToWrite() async throws {
        let (entered, release) = (expectation(description: "rename is about to move the file"), DispatchSemaphore(value: 0))
        let (source, indexed) = (old, [old, keeper])
        try await installOps { ops in
            ops.spotlight = { _, _, _ in indexed }
            ops.sameVolume = { from, folder in
                if from == source {
                    entered.fulfill()
                    XCTAssertEqual(release.wait(timeout: .now() + 10), .success, "The search did not release the rename")
                }
                return FileOps.volumesMatch(from, folder)
            }
        }
        let pane = browser.left
        browser.rename(old, to: renamed.lastPathComponent)
        await fulfillment(of: [entered], timeout: 5)
        await loaded(pane, until: {
            if case .search(_, .found) = pane.lens { true } else { false }
        }, after: { [self] in pane.runSearch(query, restoring: nil) })
        XCTAssertEqual(pane.rows.map(\.url), [keeper, old])
        XCTAssertTrue(fm.fileExists(atPath: old.path))

        await settle { release.signal() }
        await loaded(pane, until: { pane.updates == 0 })

        XCTAssertEqual(pane.rows.map(\.url), [keeper, renamed], "An already shown result follows the real rename instead of keeping its stale URL")
        assertRenamedOnDisk()
    }

    private func installOps(_ configure: (inout FileOps) -> Void) async throws {
        try file("left/report-old.txt", "renamed document")
        try file("left/report-keeper.txt", "unrelated document")
        var ops = browser.left.session.ops
        configure(&ops)
        let clipboard = browser.clipboard
        browser.window?.close()
        let workspace = Workspace(left: PaneState(path: left.path), right: PaneState(path: right.path), dual: false)
        browser = BrowserWindowController(clipboard: clipboard, store: nil, ops: ops, workspace: workspace)
        _ = (browser.left.view, browser.right.view)
        await loaded(browser.left)
        await loaded(browser.right)
    }

    private func assertRenamedOnDisk(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(names(left), [keeper.lastPathComponent, renamed.lastPathComponent], file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: renamed), Data("renamed document".utf8), file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: keeper), Data("unrelated document".utf8), file: file, line: line)
    }
}
