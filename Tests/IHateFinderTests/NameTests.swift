import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// Renaming, one after the other, and making things next to others.
@MainActor
final class NameTests: BrowserTestCase {
    override var initialFiles: [String] { ["left/a.txt", "left/b.txt", "left/c.txt"] }
    private var pane: FilePaneController { browser.left }
    private var editor: NSTextView? { browser.window?.firstResponder as? NSTextView }
    private let enter = #selector(NSResponder.insertNewline(_:))

    override func setUp() async throws {
        try await super.setUp()
        browser.showWindow(nil)
        await drainMainQueue()
    }

    private func type(_ name: String, then command: Selector) {
        editor?.string = name
        editor?.didChangeText()
        editor?.doCommand(by: command)
    }

    func testTabGoesOnToTheNextName() async throws {
        select("a.txt")
        browser.beginRename()
        await settle { self.type("z.txt", then: #selector(NSResponder.insertTab(_:))) }
        await drainMainQueue()
        XCTAssertEqual(names(left), ["b.txt", "c.txt", "z.txt"])
        XCTAssertEqual(editor?.string, "b.txt", "in the order from before, although z.txt comes last now")
        type("b.txt", then: #selector(NSResponder.insertBacktab(_:)))
        await drainMainQueue()
        await drainMainQueue()
        XCTAssertEqual(editor?.string, "z.txt", "and back")
        editor?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(pane.isRenaming)
        XCTAssertEqual(names(left), ["b.txt", "c.txt", "z.txt"])
    }

    func testANameThatCannotBeUsedStaysToBePutRight() async throws {
        select("a.txt")
        browser.beginRename()
        for (name, reason) in [("a/b.txt", "‘/’"), ("", "비어"), ("..", "쓸 수 없습니다")] {
            type(name, then: enter)
            XCTAssertEqual(editor?.string, name)
            XCTAssertEqual(pane.hint.text?.contains(reason), true, pane.hint.text ?? "no hint")
            XCTAssertFalse(browser.busy)
        }
        await settle { self.type("d.txt", then: self.enter) }
        XCTAssertNil(pane.hint.text)
        XCTAssertEqual(names(left), ["b.txt", "c.txt", "d.txt"])
    }

    func testAnotherExtensionIsConfirmedFirst() async throws {
        var asked: [Confirmation] = []
        browser.confirm = { asked.append($0); return false }
        select("a.txt")
        browser.beginRename()
        type("a.TXT2", then: enter)
        XCTAssertEqual(asked, [.changeType(from: "txt", to: "TXT2")])
        XCTAssertEqual(editor?.string, "a.TXT2", "it can still be put right")
        browser.confirm = { _ in true }
        await settle { self.type("a.md", then: self.enter) }
        XCTAssertEqual(names(left), ["a.md", "b.txt", "c.txt"])
        browser.confirm = { asked.append($0); return false }
        select("b.txt")
        browser.beginRename()
        await settle { self.type("B.TXT", then: self.enter) }
        XCTAssertEqual(asked.count, 1, "capital letters are the same extension")
    }

    func testCopiesAndLinksAreMadeNextToTheItem() async throws {
        select("a.txt")
        await settle { self.browser.duplicate() }
        XCTAssertEqual(names(left), ["a (1).txt", "a.txt", "b.txt", "c.txt"])
        XCTAssertEqual(pane.selection.map(\.name), ["a (1).txt"])
        select("b.txt")
        await settle { self.browser.makeLinks() }
        let link = try XCTUnwrap(pane.selection.first)
        XCTAssertEqual(link.name, "b 바로가기.txt")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.url.path), left.appendingPathComponent("b.txt").path)
        XCTAssertTrue(browser.canPerform(#selector(BrowserWindowController.revealOriginal)))
    }

    func testAGroupGetsAFolderAndTheFolderAName() async throws {
        select("a.txt", "b.txt")
        await settle { self.browser.groupSelection() }
        await drainMainQueue()
        XCTAssertEqual(names(left), ["c.txt", "새 폴더"])
        XCTAssertEqual(names(left.appendingPathComponent("새 폴더")), ["a.txt", "b.txt"])
        XCTAssertEqual(editor?.string, "새 폴더")
        editor?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        await settle { self.browser.undoFileOperation() }
        XCTAssertEqual(names(left), ["a.txt", "b.txt", "c.txt"])
    }
}
