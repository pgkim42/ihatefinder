import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// The sidebar.
@MainActor
final class SidebarTests: BrowserTestCase {
    private typealias Browser = BrowserWindowController
    override var initialFiles: [String] { ["left/box/deep/x.txt", "left/a.txt"] }

    override func setUp() async throws {
        try await super.setUp()
        browser.showWindow(nil)
        await drainMainQueue()
    }

    func testAFavoriteCanBeAFolderFromAMenu() {
        let item = Browser.item("즐겨찾기에 추가", #selector(Browser.addFavorite(_:)), right)
        XCTAssertTrue(browser.validateMenuItem(item))
        browser.addFavorite(item)
        XCTAssertEqual(browser.favorites, [right])
        XCTAssertFalse(browser.validateMenuItem(item), "it is there already")
        select("box", "a.txt")
        browser.addFavorite()
        XCTAssertEqual(browser.favorites.map(\.lastPathComponent), ["right", "box"], "of what is selected only the folders")
        browser.removeFavorite(item)
        XCTAssertEqual(browser.favorites.map(\.lastPathComponent), ["box"])
    }
}
