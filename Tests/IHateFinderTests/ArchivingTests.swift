import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// Packing and unpacking from the window.
@MainActor
final class ArchivingTests: BrowserTestCase {
    override var initialFiles: [String] { ["left/a.txt", "left/b.txt", "right/비밀/c.txt", "right/비밀/d.txt", "right/비밀/e.txt"] }

    func testSeveralItemsArePackedAndOpeningTheArchiveUnpacksIt() async throws {
        browser.unpacks = { $0.pathExtension == "zip" }
        browser.launch = { XCTFail("nothing else opens: \($0)") }
        select("a.txt", "b.txt")
        await settle { self.browser.compress() }
        XCTAssertEqual(browser.left.selection.map(\.name), ["left.zip"], "named after the folder they are in")
        await settle { self.browser.openSelection() }
        XCTAssertEqual(names(left.appendingPathComponent("left")), ["a.txt", "b.txt"])
        XCTAssertEqual(browser.undoTitle, "압축 풀기")
        await settle { self.browser.undoFileOperation() }
        XCTAssertEqual(names(left), ["a.txt", "b.txt", "left.zip"])
    }

    func testAnArchiveSomeoneOpensWithAnotherAppGoesThere() async throws {
        browser.unpacks = { _ in false }
        select("a.txt")
        await settle { self.browser.compress() }
        let zip = try XCTUnwrap(browser.left.selection.first?.url)
        var launched: [BrowserWindowController.Launch] = []
        browser.launch = { launched.append($0) }
        browser.openSelection()
        XCTAssertEqual(launched, [.files([zip])])
        XCTAssertTrue(browser.canPerform(#selector(BrowserWindowController.extractSelection)), "the menu still unpacks it here")
    }

    private func locked() throws -> URL {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-q", "-r", "-P", "열려라", "locked.zip", "비밀"]
        process.currentDirectoryURL = right
        try process.run()
        process.waitUntilExit()
        try fm.removeItem(at: right.appendingPathComponent("비밀"))
        return right.appendingPathComponent("locked.zip")
    }

    func testThePasswordIsAskedForUntilItFits() async throws {
        let zip = try locked()
        let settled = expectation(description: "operation")
        browser.onSettled = { settled.fulfill() }
        var notes: [String] = []
        let type = { (password: String) in { (sheet: NSWindow) in
            notes += sheet.contentView?.all(NSTextField.self).map(\.stringValue).filter { $0.contains("맞지 않습니다") } ?? []
            try XCTUnwrap(sheet.contentView?.all(NSSecureTextField.self).first).stringValue = password
        } }
        try await answer("압축 풀기", prepare: type("닫혀라"), after: { browser.extract([zip]) })
        XCTAssertEqual(notes, [])
        try await answer("압축 풀기", prepare: type("열려라"))
        await fulfillment(of: [settled], timeout: 5)
        XCTAssertEqual(notes.count, 1, "the second time says why")
        XCTAssertEqual(names(right.appendingPathComponent("비밀")), ["c.txt", "d.txt", "e.txt"])
    }

    func testGivingUpThePasswordLeavesNothingBehind() async throws {
        let zip = try locked()
        let settled = expectation(description: "operation")
        browser.onSettled = { settled.fulfill() }
        try await answer("취소", after: { browser.extract([zip]) })
        await fulfillment(of: [settled], timeout: 5)
        XCTAssertEqual(names(right), ["locked.zip"])
        XCTAssertNil(browser.undoTitle)
        _ = dismissAlert()
    }
}
