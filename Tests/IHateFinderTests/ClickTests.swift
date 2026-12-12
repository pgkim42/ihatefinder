import AppKit
import XCTest
@testable import IHateFinder

@MainActor
final class ClickTests: BrowserTestCase {
    private func click(_ view: NSView, at point: NSPoint, count: Int = 1, flags: NSEvent.ModifierFlags = []) throws {
        let window = try XCTUnwrap(view.window)
        let location = view.convert(point, to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: count, clickCount: count, pressure: 1))
        }
        let down = try event(.leftMouseDown)
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
        NSApp.sendEvent(down)
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true) { window.sendEvent(up) }
    }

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
        for target in [heading, content] as [NSView] {
            for expected in [screen.visibleFrame, original] {
                content.layoutSubtreeIfNeeded()
                let point = target === heading ? NSPoint(x: 5, y: heading.bounds.midY) : NSPoint(x: content.bounds.midX, y: content.bounds.maxY - 5)
                try click(target, at: point, count: 2)
                XCTAssertEqual(window.frame, expected)
            }
        }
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
