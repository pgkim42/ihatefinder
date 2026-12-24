import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// Keys on their way from the keyboard to a command.
@MainActor
final class KeyTests: BrowserTestCase {
    private typealias Browser = BrowserWindowController
    override var initialFiles: [String] { ["left/a.txt", "left/b.txt", "left/box/inner.txt"] }
    private var box: URL { left.appendingPathComponent("box") }

    override func setUp() async throws {
        try await super.setUp()
        browser.showWindow(nil)
        await drainMainQueue()
    }

    private func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags, isRepeat: Bool = true, in window: NSWindow? = nil) throws -> NSEvent {
        let number = (window ?? browser.window)?.windowNumber ?? 0
        return try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: number, context: nil,
                                              characters: text, charactersIgnoringModifiers: text, isARepeat: isRepeat, keyCode: code))
    }

    func testCommandReturnOpensFoldersForLater() async throws {
        try fm.createSymbolicLink(at: left.appendingPathComponent("link"), withDestinationURL: box)
        await reload()
        var (behind, launched): ([String], [Browser.Launch]) = ([], [])
        browser.onBackgroundTab = { behind.append($0.left.path) }
        browser.onNewTab = { XCTFail("\($0.left.path) came to the front") }
        browser.launch = { launched.append($0) }
        for (index, name) in ["box", "link"].enumerated() {
            select(name)
            try press(36, "\r", flags: index == 0 ? .command : .control)
            await look { behind.count == index + 1 }
        }
        select("a.txt", "box")
        try press(36, "\r", flags: .command)
        XCTAssertEqual(behind, [box.path, box.path, box.path])
        XCTAssertEqual(launched, [.files([left.appendingPathComponent("a.txt")])])
        XCTAssertEqual(browser.left.session.url, left, "the list stays where it is")
    }

    /// Following a link can take a while. The list only goes there when nobody has gone elsewhere, but files and tabs open all the same.
    func testALinkIsFollowedWhereverSomeoneIsByThen() async throws {
        for (name, target) in [("to a file", left.appendingPathComponent("a.txt")), ("to a folder", box)] {
            try fm.createSymbolicLink(at: left.appendingPathComponent(name), withDestinationURL: target)
        }
        await reload()
        var (behind, launched): ([String], [Browser.Launch]) = ([], [])
        browser.onBackgroundTab = { behind.append($0.left.path) }
        browser.launch = { launched.append($0) }
        select("to a folder")
        browser.openBehind()
        browser.openSelection()
        select("to a file")
        browser.openSelection()
        await open(right)
        await look { behind.count == 1 && launched.count == 1 }
        XCTAssertEqual(behind, [box.path])
        XCTAssertEqual(launched, [.files([left.appendingPathComponent("to a file")])])
        XCTAssertEqual(browser.left.session.url, right)
    }

    func testOptionAndADigitWorkWhereFunctionKeysAreHardToReach() async throws {
        select("a.txt")
        try press(23, "∞", flags: .option)
        XCTAssertFalse(browser.busy, "there is only one list")
        browser.setDual(true)
        await settle { try? self.press(23, "∞", flags: .option) }
        XCTAssertEqual(names(right), ["a.txt"])
        select("b.txt")
        await settle { try? self.press(22, "§", flags: .option) }
        XCTAssertEqual(names(right), ["a.txt", "b.txt"])
        XCTAssertEqual(names(left), ["a.txt", "box"])
    }

    /// The menus would take such a key again and again, and each time it makes one copy more.
    func testAHeldCommandHappensOnce() throws {
        for (code, text) in [(2, "d"), (45, "n"), (17, "t"), (13, "w"), (45, "ㅜ"), (9, "v")] as [(UInt16, String)] {
            XCTAssertTrue(browser.handleKey(try key(code, text, .command)), text)
        }
        for code in [125, 126] as [UInt16] { XCTAssertFalse(KeyBinding.happensOnce(try key(code, "", .command), inText: false), "moving goes on") }
        XCTAssertFalse(KeyBinding.happensOnce(try key(9, "v", .command), inText: true), "and so does writing")
        XCTAssertTrue(KeyBinding.happensOnce(try key(45, "n", .command), inText: true))
    }

    func testAQuestionIsAnsweredBeforeAnythingElse() throws {
        select("a.txt")
        XCTAssertTrue(browser.canPerform(#selector(Browser.trash)))
        browser.alert("질문")
        for action in [#selector(Browser.trash), #selector(Browser.newFolder(_:)), #selector(Browser.goUp)] {
            XCTAssertFalse(browser.canPerform(action))
            XCTAssertFalse(browser.validateMenuItem(Browser.item("", action)))
        }
        try press(117, flags: .function)
        XCTAssertFalse(browser.busy)
        XCTAssertTrue(dismissAlert())
        XCTAssertTrue(browser.canPerform(#selector(Browser.trash)))
    }

    /// Sheets have text as well, and the keys for it come from Windows there too.
    func testKeysForTextWorkInSheets() async throws {
        let (dialog, field) = (NSAlert(), NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24)))
        (dialog.accessoryView, field.delegate) = (field, LineKeys.shared)
        dialog.addButton(withTitle: "취소")
        let window = try XCTUnwrap(browser.window)
        browser.shared.lastKey = 7
        try await answer("취소", prepare: { sheet in
            field.stringValue = "여름 사진"
            sheet.makeFirstResponder(field)
            let text = try XCTUnwrap(sheet.firstResponder as? NSTextView)
            text.selectedRange = NSRange(location: 2, length: 0)
            NSApp.sendEvent(try key(0, "a", .control, isRepeat: false, in: sheet))
            XCTAssertEqual(text.selectedRange, NSRange(location: 0, length: 5))
            XCTAssertEqual(browser.shared.lastKey, 7, "who answers a question is not busy with something else")
            for (command, place) in [(#selector(NSResponder.scrollToEndOfDocument(_:)), 5), (#selector(NSResponder.scrollToBeginningOfDocument(_:)), 0)] {
                text.doCommand(by: command)
                XCTAssertEqual(text.selectedRange, NSRange(location: place, length: 0), "Home and End")
            }
        }, after: { dialog.beginSheetModal(for: window) { _ in } })
    }
}
