import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// Typing or pasting a place to go.
@MainActor
final class AddressBarTests: BrowserTestCase {
    override var initialFiles: [String] { ["left/box/a.txt", "left/b.txt"] }
    private var pane: FilePaneController { browser.left }
    private var box: URL { left.appendingPathComponent("box", isDirectory: true) }

    override func setUp() async throws {
        try await super.setUp()
        browser.showWindow(nil)
        await drainMainQueue()
    }

    private func go(_ text: String) {
        pane.focusPath()
        pane.pathField.stringValue = text
        _ = pane.addressCommand(#selector(NSResponder.insertNewline(_:)))
    }

    /// Nothing has happened yet on the screen, but to someone who goes on typing they are in the other folder already.
    func testAFilterTypedWhileAPlaceIsLookedUpIsForThatPlace() async throws {
        go(box.path)
        browser.find()
        pane.filterField.stringValue = "a"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: pane.filterField)
        await loaded(pane, until: { self.pane.session.url.path == self.box.path })
        XCTAssertEqual(pane.lens.filterQuery, "a")
        XCTAssertEqual(pane.rows.map(\.name), ["a.txt"])
        XCTAssertNotNil(pane.filterField.currentEditor(), "typing goes on")
        await loaded(pane, until: { self.pane.session.url == self.left }, after: { self.browser.goBack() })
        XCTAssertEqual(pane.lens, .all)
    }

    func testALateAnswerLeavesTheKeyboardWhereItIs() async throws {
        go(box.path)
        select("b.txt")
        browser.beginRename()
        await look { self.pane.session.url.path == self.box.path }
        XCTAssertTrue(pane.isRenaming)
        await drainMainQueue()
        XCTAssertTrue(pane.isRenaming)
        (browser.window?.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        await loaded(pane, until: { self.pane.rows.map(\.name) == ["a.txt"] })
    }

    func testEscapeFirstClosesTheSuggestionsAndThenTheField() {
        let escape = #selector(NSResponder.cancelOperation(_:))
        pane.focusPath()
        pane.pathField.stringValue = "something"
        pane.setCandidates([box])
        XCTAssertTrue(pane.addressCommand(escape))
        XCTAssertTrue(pane.candidates.isEmpty)
        XCTAssertEqual(pane.pathField.stringValue, "something")
        XCTAssertTrue(pane.addressCommand(escape))
        XCTAssertEqual(pane.pathField.stringValue, left.path)
        XCTAssertTrue(browser.window?.firstResponder === pane.table)
    }

    func testFoldersOfTheBarLeadToTheirParents() async throws {
        await open(box)
        await loaded(pane, until: { self.pane.selection.map(\.name) == ["box"] }, after: { self.pane.navigatePathComponent(to: self.left) })
        XCTAssertEqual(pane.session.url, left)
    }
}
