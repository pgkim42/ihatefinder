import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// The sidebar: its width, its keys, and what stays open in it.
@MainActor
final class SidebarTests: BrowserTestCase {
    private typealias Browser = BrowserWindowController
    override var initialFiles: [String] { ["left/box/deep/x.txt", "left/a.txt"] }
    private var outline: SidebarView { browser.tree.outline }

    override func setUp() async throws {
        try await super.setUp()
        browser.showWindow(nil)
        await drainMainQueue()
    }

    private var width: CGFloat {
        browser.window?.contentView?.layoutSubtreeIfNeeded()
        return browser.tree.view.frame.width
    }

    private var titles: [String] { (0..<outline.numberOfRows).compactMap { (outline.item(atRow: $0) as? TreeNode)?.title } }

    func testItHidesAndComesBackAsWideAsItWas() {
        browser.shared.settings.change { $0.sidebarWidth = 300 }
        XCTAssertEqual(width, 300, accuracy: 1)
        browser.window?.makeFirstResponder(outline)
        browser.toggleSidebar()
        XCTAssertEqual(browser.outer.splitViewItems.first?.isCollapsed, true)
        XCTAssertTrue(browser.window?.firstResponder === browser.left.table, "the keyboard does not stay in something hidden")
        browser.toggleSidebar()
        XCTAssertEqual(browser.outer.splitViewItems.first?.isCollapsed, false)
        XCTAssertEqual(width, 300, accuracy: 1)
    }

    func testItsEdgeCanBeDraggedAndIsRemembered() throws {
        let window = try XCTUnwrap(browser.window)
        XCTAssertEqual(width, 202, accuracy: 1)
        let edge = browser.outer.splitView.convert(NSPoint(x: width + 0.5, y: 300), to: nil)
        let send = { (type: NSEvent.EventType, distance: CGFloat) throws in
            let (place, now) = (NSPoint(x: edge.x + distance, y: edge.y), ProcessInfo.processInfo.systemUptime)
            let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: now, windowNumber: window.windowNumber,
                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            window.sendEvent(try XCTUnwrap(event))
        }
        try send(.leftMouseDown, 0)
        for distance in [20.0, 60, 100] { try send(.leftMouseDragged, distance) }
        try send(.leftMouseUp, 100)
        XCTAssertEqual(width, 302, accuracy: 3)
        XCTAssertEqual(browser.shared.settings.current.sidebarWidth, width, accuracy: 1)
    }

    func testAnotherPaneTakesNothingFromIt() {
        browser.shared.settings.change { $0.sidebarWidth = 300 }
        browser.window?.setContentSize(NSSize(width: 1_000, height: 700))
        browser.setDual(true)
        XCTAssertEqual(width, 300, accuracy: 1)
        XCTAssertEqual(browser.left.view.frame.width, browser.right.view.frame.width, accuracy: 2)
        browser.left.emptyMessage.stringValue = String(repeating: "이 폴더를 읽을 수 없는 아주 긴 까닭. ", count: 20)
        browser.left.showMacSearch()
        XCTAssertEqual(width, 300, accuracy: 1)
        XCTAssertEqual(browser.left.view.frame.width, browser.right.view.frame.width, accuracy: 2, "nor does what stands in one pane")
        browser.setDual(false)
        XCTAssertEqual(width, 300, accuracy: 1)
    }

    func testFoldersStayOpenWhenTheyAreReadAgain() async throws {
        browser.setFavorites([left])
        let node = try XCTUnwrap(browser.tree.sections.first?.shown.first)
        outline.expandItem(node)
        await look { titles.contains("box") }
        let box = try XCTUnwrap(node.shown.first { $0.title == "box" })
        outline.expandItem(box)
        await look { titles.contains("deep") }
        try fm.createDirectory(at: left.appendingPathComponent("new"), withIntermediateDirectories: true)
        browser.tree.refresh()
        await look { titles.contains("new") }
        XCTAssertTrue(titles.contains("deep"))
        XCTAssertTrue(node.shown.contains { $0 === box }, "its row is still the same one")
        browser.setFavorites([left, right])
        XCTAssertTrue(titles.contains("deep"), "another favorite leaves the first as it is")
    }

    func testReturnOpensAndEscapeGoesBackToTheFiles() async throws {
        browser.setFavorites([right])
        browser.window?.makeFirstResponder(outline)
        try press(15, "r")
        XCTAssertEqual((outline.item(atRow: outline.selectedRow) as? TreeNode)?.url, right, "letters find a place")
        await loaded(browser.left, until: { self.browser.left.session.url == self.right }, after: { try? self.press(36, "\r") })
        await drainMainQueue()
        XCTAssertTrue(browser.window?.firstResponder === browser.left.table)
        browser.window?.makeFirstResponder(outline)
        try press(53, "\u{1b}")
        XCTAssertTrue(browser.window?.firstResponder === browser.left.table)
    }

    func testTabLeadsToTheSidebarAndBack() async throws {
        browser.setFavorites([right])
        browser.window?.makeFirstResponder(browser.left.list)
        try press(48, "\t")
        XCTAssertTrue(browser.window?.firstResponder === outline)
        XCTAssertEqual((outline.item(atRow: outline.selectedRow) as? TreeNode)?.url, right, "there is something to start from")
        try press(125, "\u{F701}", flags: .function)
        let row = outline.selectedRow
        browser.tree.highlight(right)
        XCTAssertEqual(outline.selectedRow, row, "news from the folder on screen leaves the way through the sidebar alone")
        try press(48, "\t")
        XCTAssertTrue(browser.window?.firstResponder === browser.left.list)
        browser.shared.settings.change { $0.showsSidebar = false }
        try press(48, "\t")
        XCTAssertTrue(browser.window?.firstResponder === browser.left.list, "it is hidden")
    }

    func testTheFolderOnScreenCanBeShownInTheTree() async throws {
        browser.setFavorites([left])
        await open(left.appendingPathComponent("box/deep"))
        browser.showSidebarFolder()
        await look { (outline.item(atRow: outline.selectedRow) as? TreeNode)?.title == "deep" }
        XCTAssertTrue(titles.contains("box"))
        XCTAssertTrue(browser.window?.firstResponder === outline)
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
