import AppKit
import XCTest
@testable import IHateFinder

@MainActor
final class WorkflowTests: BrowserTestCase {
    private var pane: FilePaneController { browser.left }

    private func showFiles() async throws {
        try file("left/프로젝트/report.txt")
        try file("left/report.txt")
        try file("left/notes.txt")
        await reload()
        browser.showWindow(nil)
        await drainMainQueue()
        browser.window?.makeFirstResponder(pane.table)
    }

    private func press(_ code: UInt16, _ text: String, flags: NSEvent.ModifierFlags = []) throws {
        let window = try XCTUnwrap(browser.window)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
        NSApp.sendEvent(event)
    }

    func testCompletionIdentifiesFolderAndUsesAvailableWidth() async throws {
        try await showFiles()
        browser.focusPath()
        let folder = left.appendingPathComponent("프로젝트", isDirectory: true)
        pane.setCandidates([folder])
        pane.view.layoutSubtreeIfNeeded()
        let label = try XCTUnwrap(pane.completions.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTextField)
        XCTAssertEqual(label.stringValue, "프로젝트/")
        XCTAssertEqual(label.toolTip, folder.path)
        XCTAssertGreaterThan(pane.completions.tableColumns[0].width, 300)
        XCTAssertTrue(pane.acceptCompletion())
        XCTAssertEqual(pane.pathField.stringValue, folder.path + "/")
    }

    func testSidebarReturnsKeyboardToFilesAfterTracking() async throws {
        try await showFiles()
        select("프로젝트")
        XCTAssertTrue(pane.summary().0.contains("폴더 1개 선택"))
        browser.tree.onNavigate?(right)
        browser.window?.makeFirstResponder(browser.tree.outline)
        await loaded(pane, until: { self.pane.session.url == self.right })
        XCTAssertTrue(browser.window?.firstResponder === pane.table)
    }

    func testTransferButtonsFollowFocusAndDisableDuringNavigation() async throws {
        try await showFiles()
        try file("right/정리/메모.txt")
        await reload(browser.right)
        browser.setDual(true)
        select("notes.txt")
        XCTAssertTrue(browser.copyAcross.isEnabled)
        XCTAssertTrue(browser.copyAcross.toolTip?.contains(right.path) == true)
        let destination = right.appendingPathComponent("정리", isDirectory: true)
        browser.right.navigate(to: destination)
        XCTAssertFalse(browser.moveAcross.isEnabled)
        await loaded(browser.right, until: { self.browser.right.session.url == destination })
        XCTAssertTrue(browser.moveAcross.isEnabled)
        XCTAssertTrue(browser.moveAcross.toolTip?.contains(destination.path) == true)
        await settle { self.browser.moveAcross.performClick(nil) }
        XCTAssertEqual(browser.right.selection.map(\.name), ["notes.txt"])
        XCTAssertFalse(names(left).contains("notes.txt"))
        await settle { self.browser.undoFileOperation() }
        XCTAssertEqual(pane.selection.map(\.name), ["notes.txt"])
    }

    func testFilterAndSearchResultsReturnToOriginalFolder() async throws {
        try await showFiles()
        select("report.txt")
        browser.find()
        let editor = try XCTUnwrap(pane.filterField.currentEditor() as? NSTextView)
        editor.insertText("report", replacementRange: editor.selectedRange())
        pane.scope.selectedSegment = 1
        await loaded(pane, until: { self.pane.rows.count == 2 }, after: { self.pane.switchScope() })
        XCTAssertEqual(pane.searchField.stringValue, "report")
        let row = try XCTUnwrap(pane.rows.firstIndex { $0.url.deletingLastPathComponent().lastPathComponent == "프로젝트" })
        let cell = try XCTUnwrap(pane.table.view(atColumn: 1, row: row, makeIfNecessary: true) as? NSTableCellView)
        XCTAssertEqual(cell.textField?.stringValue, "프로젝트")
        pane.table.selectRowIndexes([row], byExtendingSelection: false)
        await loaded(pane, until: { self.pane.session.url.lastPathComponent == "프로젝트" }, after: { self.browser.revealOriginal() })
        XCTAssertEqual(pane.selection.map(\.name), ["report.txt"])
        await loaded(pane, until: { self.pane.rows.count == 2 }, after: { self.browser.goBack() })
        XCTAssertEqual(pane.searchField.stringValue, "report")
        XCTAssertEqual(pane.selection.count, 1)
    }

    func testTabChangesTransferDestinationAndReturns() async throws {
        try await showFiles()
        browser.setDual(true)
        select("notes.txt", "report.txt")
        browser.copy(nil)
        XCTAssertEqual(pane.selection.count, 2, "copy")
        try press(48, "\t")
        XCTAssertEqual(pane.selection.count, 2, "tab")
        XCTAssertTrue(browser.focused === browser.right)
        XCTAssertTrue(browser.shortcutHint.stringValue.contains("←"))
        XCTAssertTrue(browser.window?.firstResponder === browser.right.table)
        guard browser.focused === browser.right else { return }
        await settle { self.browser.paste(nil) }
        XCTAssertEqual(pane.selection.count, 2, "paste")
        XCTAssertEqual(names(right), ["notes.txt", "report.txt"])
        XCTAssertEqual(Set(browser.right.selection.map(\.name)), ["notes.txt", "report.txt"])
        try press(48, "\t", flags: .shift)
        XCTAssertTrue(browser.focused === pane)
        XCTAssertEqual(pane.selection.count, 2)
    }

    func testPasteSelectsActualDestinationsAndRenameKeepsFocus() async throws {
        try await showFiles()
        select("notes.txt", "report.txt")
        browser.copy(nil)
        await settle { self.browser.paste(nil) }
        let copies = Set(browser.lastOutcomes.compactMap(\.destination))
        XCTAssertEqual(copies.count, 2)
        XCTAssertEqual(Set(pane.selectedURLs), copies)
        select("notes.txt")
        await settle { self.browser.rename(self.left.appendingPathComponent("notes.txt"), to: "정리.txt") }
        XCTAssertEqual(pane.selection.map(\.name), ["정리.txt"])
        XCTAssertTrue(browser.window?.firstResponder === pane.table)
    }

    func testEscapeClosesFilterBeforeCancellingCut() async throws {
        try await showFiles()
        select("report.txt")
        browser.cut(nil)
        browser.find()
        let editor = try XCTUnwrap(pane.filterField.currentEditor() as? NSTextView)
        editor.insertText("report", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(pane.rows.map(\.name), ["report.txt"])
        try press(53, "\u{1b}")
        XCTAssertTrue(pane.filterField.isHidden)
        XCTAssertEqual(browser.clipboard.read()?.isCut, true)
        try press(53, "\u{1b}")
        XCTAssertEqual(browser.clipboard.read()?.isCut, false)
    }

    func testSwitchingSearchScopeKeepsTextAndClearStaysClosed() async throws {
        try await showFiles()
        browser.find()
        let editor = try XCTUnwrap(pane.filterField.currentEditor() as? NSTextView)
        editor.insertText("report", replacementRange: editor.selectedRange())
        browser.search()
        XCTAssertEqual(pane.searchField.stringValue, "report")
        pane.runSearch("report", restoring: nil)
        XCTAssertTrue(pane.clearLens())
        await reload()
        XCTAssertEqual(pane.lens, .all)
        XCTAssertEqual(pane.rows.count, 3)
        browser.search()
        let search = try XCTUnwrap(pane.searchField.currentEditor() as? NSTextView)
        search.insertText("notes", replacementRange: search.selectedRange())
        browser.find()
        XCTAssertEqual(pane.filterField.stringValue, "notes")
        XCTAssertEqual(pane.rows.map(\.name), ["notes.txt"])
    }

    func testViewSwitchKeepsSelection() async throws {
        try await showFiles()
        select("report.txt")
        browser.toggleThumbnails()
        XCTAssertEqual(pane.selection.map(\.name), ["report.txt"])
        browser.toggleThumbnails()
        XCTAssertEqual(pane.selection.map(\.name), ["report.txt"])
    }

    func testAddressDraftDoesNotReplaceCurrentPathWhenLeavingField() async throws {
        try await showFiles()
        browser.focusPath()
        let editor = try XCTUnwrap(pane.pathField.currentEditor() as? NSTextView)
        editor.insertText("abandoned", replacementRange: editor.selectedRange())
        browser.window?.makeFirstResponder(pane.table)
        await drainMainQueue()
        browser.focusPath()
        XCTAssertEqual(pane.pathField.currentEditor()?.string, left.path)
    }
}
