import AppKit
import XCTest
@testable import IHateFinder

@MainActor
final class ClickTests: BrowserTestCase {
    func testRangeToggleAndBlankClicks() async throws {
        for name in ["a.txt", "b.txt", "c.txt"] { try file("left/" + name) }
        await reload()
        browser.showWindow(nil)
        await drainMainQueue()
        let table = browser.left.table
        func point(_ row: Int) -> NSPoint { NSPoint(x: 36, y: table.rect(ofRow: row).midY) }
        try click(table, at: point(0))
        try click(table, at: point(2), flags: .shift)
        XCTAssertEqual(table.selectedRowIndexes, [0, 1, 2])
        try click(table, at: point(1), flags: .command)
        XCTAssertEqual(table.selectedRowIndexes, [0, 2])
        try click(table, at: point(1), flags: .control)
        XCTAssertEqual(table.selectedRowIndexes, [0, 1, 2])
        try click(table, at: point(2))
        XCTAssertEqual(table.selectedRowIndexes, [2])
        try click(table, at: NSPoint(x: 36, y: table.rect(ofRow: 2).maxY + 40))
        XCTAssertTrue(table.selectedRowIndexes.isEmpty)
    }

    func testFolderDoubleClickAndBackKeepsSelection() async throws {
        try file("left/자료/내용.txt")
        await reload()
        browser.showWindow(nil)
        await drainMainQueue()
        let pane = browser.left
        let point = NSPoint(x: 40, y: pane.table.rect(ofRow: 0).midY)
        try click(pane.table, at: point)
        try click(pane.table, at: point, count: 2)
        await loaded(pane, until: { pane.session.url.lastPathComponent == "자료" })
        XCTAssertEqual(pane.rows.map(\.name), ["내용.txt"])
        await loaded(pane, until: { pane.session.url == self.left }, after: { self.browser.goBack() })
        XCTAssertEqual(pane.selection.map(\.name), ["자료"])
    }

    func testDoubleClickFolderTitleFillsAndRestoresWindow() async throws {
        browser.showWindow(nil)
        await drainMainQueue()
        let window = try XCTUnwrap(browser.window)
        let screen = try XCTUnwrap(window.screen)
        window.setContentSize(NSSize(width: 880, height: 520))
        window.center()
        let original = window.frame
        let content = try XCTUnwrap(window.contentView)
        let heading = browser.left.heading
        let titleBar = try XCTUnwrap(content.superview)
        for target in [heading, content, titleBar] as [NSView] {
            for (setting, expected) in [("None", original), ("Maximize", screen.visibleFrame), ("Maximize", original)] {
                doubleClickSetting(setting)
                content.layoutSubtreeIfNeeded()
                let point = target === heading ? NSPoint(x: 5, y: heading.bounds.midY) : NSPoint(x: target.bounds.midX, y: target.bounds.maxY - 5)
                try click(target, at: point, count: 2)
                XCTAssertEqual(window.frame, expected, "\(type(of: target)) \(setting)")
            }
        }
        let area = try XCTUnwrap(sequence(first: heading as NSView, next: \.superview).first { $0 is WindowTitleArea })
        XCTAssertTrue(area.acceptsFirstMouse(for: nil), "a click that also brings the window forward counts")
    }

    /// The system setting for double-clicking a title bar, for this process only.
    private func doubleClickSetting(_ value: String) {
        let defaults = UserDefaults.standard
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["AppleActionOnDoubleClick"] = value
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    func testNameClickSelectsAndDoubleClickOpensWithoutEditing() async throws {
        let url = try file("left/report.txt")
        await reload()
        browser.showWindow(nil)
        await drainMainQueue()
        let pane = browser.left
        let cell = try XCTUnwrap(pane.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTableCellView)
        let name = try XCTUnwrap(cell.textField)
        var launches: [BrowserWindowController.Launch] = []
        browser.launch = { launches.append($0) }
        let point = NSPoint(x: 5, y: name.bounds.midY)
        XCTAssertEqual(pane.table.row(at: pane.table.convert(point, from: name)), 0)
        try click(name, at: point)
        XCTAssertEqual(pane.selectedURLs, [url])
        try click(name, at: point)
        XCTAssertFalse(name.isEditable)
        XCTAssertFalse(pane.isRenaming)
        XCTAssertTrue(launches.isEmpty)
        try click(name, at: point, count: 2)
        XCTAssertEqual(launches, [.files([url])])
        XCTAssertFalse(pane.isRenaming)
        browser.beginRename()
        XCTAssertTrue(pane.isRenaming)
        XCTAssertEqual(name.currentEditor()?.selectedRange, NSRange(location: 0, length: 6))
        browser.window?.makeFirstResponder(pane.table)
        XCTAssertFalse(name.isEditable)
    }
}
