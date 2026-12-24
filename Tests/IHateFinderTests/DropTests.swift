import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// What dropped files do, by the keys held down and by where they come from.
@MainActor
final class DropTests: BrowserTestCase {
    private let everything: NSDragOperation = [.copy, .move, .generic]
    override var initialFiles: [String] { ["left/a.txt", "left/box/inner.txt", "right/b.txt"] }

    func testKeysDecideWhetherADragCopiesOrMoves() {
        for key in [NSEvent.ModifierFlags.control, .option] { XCTAssertEqual(DragReader.mask(everything, keys: key), .copy) }
        for key in [NSEvent.ModifierFlags.shift, .command] { XCTAssertEqual(DragReader.mask(everything, keys: key), [.move, .generic]) }
        XCTAssertEqual(DragReader.mask(everything, keys: []), everything)
        XCTAssertEqual(DragReader.mask(.copy, keys: .shift), [], "another app that only gives copies cannot be made to move")
    }

    /// AppKit has already told a drag from another app what the keys mean, and there Control means a link.
    func testDragsFromOtherAppsFollowTheSameKeys() {
        let (ops, item) = (browser.left.session.ops, right.appendingPathComponent("b.txt"))
        for (source, mask, keys, expected) in [
            (nil, .link, .control, .copy), (nil, [.copy, .move], .shift, .move), (nil, .copy, .shift, .copy), (nil, everything, [], .move),
            (browser.right.table, everything, .control, .copy), (browser.right.table, everything, .shift, .move),
        ] as [(NSView?, NSDragOperation, NSEvent.ModifierFlags, NSDragOperation)] {
            let drag = FakeDrag([item], mask)
            drag.draggingSource = source
            XCTAssertEqual(DragReader().operation(drag, onto: left, ops: ops, keys: keys), expected, "\(source == nil ? "other app" : "here") \(keys.rawValue)")
        }
    }

    func testAKeyIsNoticedWhileThePointerRests() {
        let drag = DragReader()
        XCTAssertFalse(drag.hasNews([]))
        XCTAssertTrue(drag.hasNews(.control))
        XCTAssertFalse(drag.hasNews([.control, .capsLock]), "nothing new")
        XCTAssertTrue(drag.hasNews([]))
    }

    func testLettingGoWhereTheFilesAreChangesNothing() {
        let item = left.appendingPathComponent("a.txt")
        XCTAssertNil(browser.left.drop(FakeDrag([item], everything), row: -1))
        XCTAssertEqual(browser.left.drop(FakeDrag([item], .copy), row: -1)?.operation, .copy, "a copy next to it is something else")
        XCTAssertEqual(browser.right.drop(FakeDrag([item], everything), row: -1)?.operation, .move)
    }

    private func row(_ name: String) throws -> Int { try XCTUnwrap(browser.left.rows.firstIndex { $0.name == name }) }

    func testLettingGoOnADraggedItemTakesTheDragBack() throws {
        try fm.createSymbolicLink(at: right.appendingPathComponent("link"), withDestinationURL: left.appendingPathComponent("box"))
        let (pane, box) = (browser.left, left.appendingPathComponent("box"))
        let both = FakeDrag([left.appendingPathComponent("a.txt"), box], everything)
        for name in ["a.txt", "box"] { XCTAssertNil(pane.drop(both, row: try row(name)), name) }
        XCTAssertEqual(pane.drop(FakeDrag([left.appendingPathComponent("a.txt")], everything), row: try row("box"))?.folder, pane.rows[try row("box")].url)
    }

    /// Near the edge of a row AppKit means the place between two.
    func testTheEdgeOfAFolderIsStillTheFolder() throws {
        browser.showWindow(nil)
        browser.window?.contentView?.layoutSubtreeIfNeeded()
        let (table, box, drag) = (browser.left.table, try row("box"), FakeDrag([left.appendingPathComponent("a.txt")], everything))
        let at = { (y: CGFloat) in
            drag.draggingLocation = table.convert(NSPoint(x: 40, y: y), to: nil)
            return self.browser.left.tableView(table, validateDrop: drag, proposedRow: box + 1, proposedDropOperation: .above)
        }
        XCTAssertEqual(at(table.rect(ofRow: box).maxY - 2), .move)
        XCTAssertEqual(at(table.bounds.maxY - 2), [], "below the files it is the folder where the file is already")
    }

    func testResultsTakeFilesOnlyIntoTheFoldersAmongThem() async throws {
        let pane = browser.left
        await loaded(pane, until: { pane.rows.count == 3 }, after: { pane.runSearch(.subfolders("x"), restoring: nil) })
        let drag = FakeDrag([right.appendingPathComponent("b.txt")], everything)
        XCTAssertNil(pane.drop(drag, row: try row("inner.txt")), "results are not all in one folder")
        XCTAssertNil(pane.drop(drag, row: -1))
        XCTAssertEqual(pane.drop(drag, row: try row("box"))?.isInside, true)
    }

    func testALinkToAFolderTakesFilesLikeTheFolder() async throws {
        try fm.createSymbolicLink(at: right.appendingPathComponent("link"), withDestinationURL: left.appendingPathComponent("box"))
        await reload(browser.right)
        let row = try XCTUnwrap(browser.right.rows.firstIndex { $0.name == "link" })
        let drag = FakeDrag([right.appendingPathComponent("b.txt")], everything)
        XCTAssertNil(browser.right.drop(drag, row: row), "where it leads is looked up first")
        _ = browser.right.drag.hasNews([])
        await look { self.browser.right.drag.hasNews([]) }
        XCTAssertEqual(browser.right.drop(drag, row: row)?.folder.path, left.appendingPathComponent("box").path)
        await settle { XCTAssertTrue(self.browser.right.accept(drag, row: row)) }
        XCTAssertEqual(names(left.appendingPathComponent("box")), ["b.txt", "inner.txt"])
    }

    /// The Dock only says that something was dropped on its Trash.
    func testTheTrashInTheDockThrowsFilesAway() async throws {
        let session = FakeSession([left.appendingPathComponent("a.txt")])
        browser.left.dragEnded(session, .copy)
        XCTAssertFalse(browser.busy)
        await settle { self.browser.left.dragEnded(session, .delete) }
        XCTAssertEqual(names(left), ["box"])
        XCTAssertEqual(browser.undoTitle, "휴지통으로 보내기")
    }

    func testFilesThatAnotherAppHasYetToWriteAreTakenIn() async throws {
        await settle { self.browser.collect([Promise("보고서.txt"), Promise("b.txt")], into: self.right) }
        XCTAssertEqual(names(right), ["b (1).txt", "b.txt", "보고서.txt"], "a name in use is asked about like in any copy")
        XCTAssertEqual(browser.undoTitle, "받기")
        XCTAssertFalse(dismissAlert())
    }

    /// Some apps say each type once, however many files of it they write.
    func testAllFilesOfOnePromiseAreWaitedFor() async throws {
        await settle { self.browser.collect([Promise("1.txt", "2.txt", "3.txt")], into: self.right) }
        XCTAssertEqual(names(right), ["1.txt", "2.txt", "3.txt", "b.txt"])
    }

    func testAFileThatNeverComesIsReported() async throws {
        await settle { self.browser.collect([Promise("보고서.txt"), Promise()], into: self.right) }
        XCTAssertEqual(names(right), ["b.txt", "보고서.txt"])
        XCTAssertTrue(dismissAlert())
    }
}

/// A drag that started here.
private final class FakeSession: NSDraggingSession {
    private let board = NSPasteboard(name: .init("ihf-session-\(UUID())"))

    init(_ urls: [URL]) {
        super.init()
        board.clearContents()
        board.writeObjects(urls.map { $0 as NSURL })
    }

    override var draggingPasteboard: NSPasteboard { board }
}

/// What a mail program puts into a drag for an attachment. AppKit only takes real ones while something is dropped.
private final class Promise: NSFilePromiseReceiver {
    private let names: [String]

    init(_ names: String...) {
        self.names = names
        super.init()
    }

    required init?(pasteboardPropertyList propertyList: Any, ofType type: NSPasteboard.PasteboardType) { nil }

    override var fileTypes: [String] { ["public.plain-text"] }
    override var fileNames: [String] { names }

    override func receivePromisedFiles(atDestination folder: URL, options: [AnyHashable: Any], operationQueue: OperationQueue,
                                       reader: @escaping (URL, (any Error)?) -> Void) {
        if names.isEmpty { return reader(folder, CocoaError(.fileWriteUnknown)) }
        for url in names.map(folder.appendingPathComponent) { reader(url, Result { try Data("attached".utf8).write(to: url) }.failure) }
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { error } else { nil }
    }
}
