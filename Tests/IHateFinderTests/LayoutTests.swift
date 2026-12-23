import AppKit
import XCTest
@testable import IHateFinder

@MainActor
final class LayoutTests: BrowserTestCase {
    private func makePreviewFiles() throws {
        for name in ["Design/Notes.md", "Brand Guide.pdf", "Alpine Lake.jpg", "Icons.zip", "견적서.pdf", "README.md", "일정.xlsx"] {
            try file("left/" + name)
        }
        let image = NSImage(size: NSSize(width: 400, height: 300), flipped: false) { rect in
            NSGradient(starting: .systemPurple, ending: .systemTeal)?.draw(in: rect, angle: 45)
            return true
        }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(image.tiffRepresentation)))
        try XCTUnwrap(bitmap.representation(using: .jpeg, properties: [:])).write(to: left.appendingPathComponent("Alpine Lake.jpg"))
    }

    private func setWideLayout(_ window: NSWindow) async {
        let wide = NSSize(width: 1180, height: 760)
        window.setContentSize(wide)
        await drainMainQueue()
        XCTAssertEqual(window.contentView?.bounds.size, wide)
    }

    func testInspectorFollowsSelectionAndAvailableSpace() async throws {
        try makePreviewFiles()
        await reload()
        let window = try XCTUnwrap(browser.window)
        // Keep this window offscreen so AppKit cannot fit the wide layout to the runner's display.
        window.styleMask = [.borderless, .resizable]
        await setWideLayout(window)
        let inspector = browser.inspector
        XCTAssertFalse(inspector.isHidden)
        XCTAssertEqual(inspector.nameLabel.stringValue, "선택한 항목 없음")
        select("Alpine Lake.jpg")
        XCTAssertEqual(inspector.nameLabel.stringValue, "Alpine Lake.jpg")
        await inspector.work?.value
        let preview = try XCTUnwrap(inspector.previewImage.image)
        let pixels = try XCTUnwrap(preview.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(pixels.width, 400)
        XCTAssertEqual(pixels.height, 300)
        XCTAssertEqual(preview.size.width / preview.size.height, 4.0 / 3.0, accuracy: 0.01)
        try capture(window, "single")
        window.appearance = NSAppearance(named: .darkAqua)
        try capture(window, "dark")
        window.appearance = NSAppearance(named: .aqua)
        select("Icons.zip", "README.md")
        XCTAssertEqual(inspector.nameLabel.stringValue, "2개 항목 선택")
        browser.setDual(true)
        XCTAssertTrue(inspector.isHidden)
        browser.focus(browser.right)
        XCTAssertTrue(browser.left.pathControl.isHidden)
        XCTAssertFalse(browser.right.pathControl.isHidden)
        try capture(window, "dual")
        for pane in [browser.left, browser.right] {
            XCTAssertLessThanOrEqual(pane.table.rect(ofColumn: 3).maxX, pane.scroll.contentSize.width + 1)
        }
        browser.setDual(false)
        XCTAssertFalse(inspector.isHidden)
        XCTAssertEqual(inspector.nameLabel.stringValue, "2개 항목 선택")
        window.setContentSize(NSSize(width: 880, height: 520))
        await drainMainQueue()
        XCTAssertTrue(inspector.isHidden)
        try capture(window, "narrow")
        await setWideLayout(window)
        XCTAssertFalse(inspector.isHidden)
        browser.toggleInspector()
        browser.setDual(true)
        browser.setDual(false)
        XCTAssertTrue(inspector.isHidden)
    }

    func testSearchScopeAndEmptyResultsFitInSplitView() async throws {
        try makePreviewFiles()
        await reload()
        let window = try XCTUnwrap(browser.window)
        browser.showWindow(nil)
        await drainMainQueue()
        browser.setDual(true)
        browser.find()
        let pane = browser.left
        let editor = try XCTUnwrap(pane.filterField.currentEditor() as? NSTextView)
        editor.insertText("없는 이름", replacementRange: editor.selectedRange())
        XCTAssertFalse(pane.emptyMessage.isHidden)
        XCTAssertEqual(pane.emptyMessage.stringValue, "일치하는 항목이 없습니다")
        XCTAssertEqual(browser.right.emptyMessage.stringValue, "이 폴더는 비어 있습니다")
        try capture(window, "filter")
        XCTAssertGreaterThan(pane.filterField.bounds.width, 100)
        pane.endSearch()
        XCTAssertTrue(pane.searchBar.isHidden)
        XCTAssertTrue(pane.emptyMessage.isHidden)
    }

    func testAddressEditingReturnsToList() async throws {
        browser.showWindow(nil)
        await drainMainQueue()
        let pane = browser.left
        XCTAssertTrue(pane.pathField.isHidden)
        browser.focusPath()
        let editor = try XCTUnwrap(pane.pathField.currentEditor() as? NSTextView)
        XCTAssertTrue(pane.control(pane.pathField, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        await drainMainQueue()
        XCTAssertTrue(pane.pathField.isHidden)
        XCTAssertTrue(browser.window?.firstResponder === pane.table)
    }

    private func capture(_ window: NSWindow, _ name: String) throws {
        let view = try XCTUnwrap(window.contentView)
        view.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(browser.left.scroll.bounds.height, 300)
        let panels = browser.dual ? browser.right.view.frame.width : 0
        let preview = browser.inspector.isHidden ? 0 : browser.inspector.frame.width
        let used = browser.tree.view.frame.width + browser.left.view.frame.width + panels + preview
        XCTAssertEqual(used, view.bounds.width, accuracy: 3, name)
        guard let path = ProcessInfo.processInfo.environment["IHF_LAYOUT_CAPTURES"] else { return }
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
    }

    /// Long paths must truncate, not widen the panes past the window.
    func testDualPanesShareTheWindowWidth() async throws {
        let long = try file("left/" + String(repeating: "long-folder-name-", count: 12) + "/x").deletingLastPathComponent()
        browser.showWindow(nil)
        await drainMainQueue()
        browser.setDual(true)
        browser.right.navigate(to: long)
        XCTAssertTrue(browser.right.status.stringValue.contains(long.path), "the path being opened is shown")
        let content = try XCTUnwrap(browser.window?.contentView)
        content.layoutSubtreeIfNeeded()
        let widths = [browser.tree.view, browser.left.view, browser.right.view].map(\.frame.width)
        XCTAssertTrue((160...240).contains(widths[0]), "sidebar \(widths[0])")
        XCTAssertGreaterThanOrEqual(min(widths[1], widths[2]), 260)
        XCTAssertLessThan(abs(widths[1] - widths[2]), 20, "dual panes split the width")
        XCTAssertLessThanOrEqual(widths.reduce(0, +), content.frame.width)
    }
}
