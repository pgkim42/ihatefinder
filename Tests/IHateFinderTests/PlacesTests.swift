import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// Dropping on the sidebar, ejecting disks and opening the Trash.
@MainActor
final class PlacesTests: BrowserTestCase {
    private typealias Browser = BrowserWindowController
    private let everything: NSDragOperation = [.copy, .move, .generic]
    private var outline: NSOutlineView { browser.tree.outline }
    private var favorites: TreeNode? { browser.tree.sections.first }

    private func node(_ url: URL) throws -> TreeNode {
        try XCTUnwrap(browser.tree.sections.flatMap(\.shown).first { $0.url?.path == url.path })
    }

    /// The cursor AppKit would show, and the drop itself when it is allowed.
    private func drop(_ drag: FakeDrag, on item: TreeNode?, at index: Int = NSOutlineViewDropOnItemIndex) -> NSDragOperation {
        let operation = browser.tree.outlineView(outline, validateDrop: drag, proposedItem: item, proposedChildIndex: index)
        let accepted = browser.tree.outlineView(outline, acceptDrop: drag, item: item, childIndex: index)
        XCTAssertEqual(accepted, !operation.isEmpty, "the cursor and the action agree")
        return operation
    }

    func testDroppingFilesOnASidebarFolderMovesOrCopiesThem() async throws {
        let (a, b) = (try file("left/a.txt"), try file("left/b.txt"))
        browser.setFavorites([right])
        let target = try node(right)
        await settle { [self] in XCTAssertEqual(drop(FakeDrag([a], everything), on: target), .move) }
        XCTAssertEqual(names(left), ["b.txt"])
        await settle { [self] in XCTAssertEqual(drop(FakeDrag([b], .copy), on: target), .copy) }
        XCTAssertEqual(names(left), ["b.txt"])
        XCTAssertEqual(names(right), ["a.txt", "b.txt"])
        XCTAssertEqual(browser.undoTitle, "복사")
        XCTAssertEqual(drop(FakeDrag([b], everything), on: target, at: 0), [], "between two of the folders in it is not in it")
    }

    func testDroppingOnTheTrashTrashesAndNeverCopies() async throws {
        let a = try file("left/a.txt")
        let trash = try node(bin)
        XCTAssertEqual(drop(FakeDrag([a], .copy), on: trash), [])
        XCTAssertEqual(drop(FakeDrag([try file("bin/old.txt")], everything), on: trash), [], "it is already there")
        let own = FakeDrag([a], everything)
        own.draggingSource = browser.left.table
        XCTAssertEqual(browser.tree.drag.operation(own, onto: bin, ops: browser.tree.ops, keys: .option), [], "whoever holds that key wants to keep the file")
        await settle { [self] in XCTAssertEqual(drop(FakeDrag([a], everything), on: trash), .move) }
        XCTAssertEqual(names(left), [])
        XCTAssertEqual(browser.undoTitle, "휴지통으로 보내기")
        await settle { [self] in browser.undoFileOperation() }
        XCTAssertEqual(names(left), ["a.txt"])
    }

    func testFoldersDroppedOnFavoritesJoinThemAndFavoritesReorder() throws {
        let text = try file("left/a.txt")
        browser.setFavorites([left])
        XCTAssertEqual(drop(FakeDrag([right], everything), on: favorites, at: 0), .generic)
        XCTAssertEqual(browser.favorites.map(\.path), [right.path, left.path])
        XCTAssertEqual(drop(FakeDrag([bin], everything), on: favorites), .generic)
        XCTAssertEqual(browser.favorites.map(\.path), [right.path, left.path, bin.path])
        XCTAssertEqual(drop(FakeDrag([right, text], everything), on: favorites, at: 0), [], "files are not places")
        XCTAssertEqual(drop(FakeDrag([right], everything), on: browser.tree.sections.last), [], "only favorites take new places")

        let writer = browser.tree.outlineView(outline, pasteboardWriterForItem: try node(right))
        let dragged = try XCTUnwrap(writer as? NSPasteboardItem)
        XCTAssertEqual(dragged.types, [FolderTreeController.favoriteType], "a favorite never travels as its folder")
        XCTAssertEqual(drop(FakeDrag(item: dragged, .every), on: favorites, at: 3), .generic)
        XCTAssertEqual(browser.favorites.map(\.path), [left.path, bin.path, right.path])
        XCTAssertTrue(fm.fileExists(atPath: right.path))
    }

    func testOpeningTheTrashLimitsWhatCanBeDoneThere() async throws {
        try file("bin/old.txt")
        try file("right/new.txt")
        await reload(browser.right)
        await loaded(browser.left, until: { self.browser.left.session.url.path == self.bin.path }, after: { [self] in browser.tree.onNavigate?(bin) })
        XCTAssertEqual(browser.left.heading.stringValue, "휴지통")
        XCTAssertEqual((outline.item(atRow: outline.selectedRow) as? TreeNode)?.title, "휴지통")
        browser.setDual(true)
        select("old.txt")
        browser.clipboard.write([right.appendingPathComponent("new.txt")], cut: false)
        for action in [#selector(Browser.duplicate), #selector(Browser.compress), #selector(Browser.newFolder(_:)), #selector(Browser.paste(_:))] {
            XCTAssertFalse(browser.canPerform(action), action.description)
        }
        for action in [#selector(Browser.trash), #selector(Browser.deleteForever), #selector(Browser.putBack)] {
            XCTAssertTrue(browser.canPerform(action), action.description)
        }
        XCTAssertTrue(browser.canPerform(#selector(Browser.cut(_:))), "cutting takes an item out")
        browser.focus(browser.right)
        select("new.txt")
        XCTAssertFalse(browser.canPerform(#selector(Browser.copyToOther)))
        XCTAssertTrue(browser.canPerform(#selector(Browser.moveToOther)))
        await settle { [self] in browser.moveToOther() }
        XCTAssertEqual(names(right), [])
        XCTAssertEqual(browser.undoTitle, "휴지통으로 보내기")
    }

    func testAnUnreadableTrashOffersTheSettingAndStays() async throws {
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: bin.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path) }
        let launched = expectation(description: "settings")
        browser.confirm = { $0 == .fullDiskAccess("휴지통") }
        browser.launch = {
            XCTAssertEqual($0, .fullDiskAccess)
            launched.fulfill()
        }
        browser.openTrash()
        await fulfillment(of: [launched], timeout: 5)
        XCTAssertEqual(browser.left.session.url, left)
        XCTAssertFalse(browser.left.session.isNavigating)
        if case .failed = browser.left.session.load { XCTFail("the list stays usable") }
    }

    func testEjectingAsksOnceAndExplainsAFailure() async throws {
        var asked: [URL] = []
        var finish: ((String?) -> Void)?
        browser.unmount = { asked.append($0); finish = $1 }
        let gate = hold()
        browser.eject(right)
        XCTAssertEqual(asked, [], "a disk stays while files are moving")
        XCTAssertTrue(dismissAlert())
        await settle { gate.signal() }
        browser.eject(right)
        browser.eject(right)
        XCTAssertEqual(asked, [right])
        XCTAssertFalse(dismissAlert())
        finish?("사용 중")
        XCTAssertTrue(dismissAlert())
        browser.eject(right)
        XCTAssertEqual(asked, [right, right], "it can be tried again")
    }

    func testEmptyingTheTrashNeedsAYesAndKeepsWhatCameLater() async throws {
        try file("bin/old.txt")
        try file("bin/.hidden")
        var asked: [Confirmation] = []
        let declined = expectation(description: "declined")
        browser.confirm = { asked.append($0); declined.fulfill(); return false }
        browser.emptyTrash()
        await fulfillment(of: [declined], timeout: 5)
        XCTAssertEqual(asked, [.emptyTrash(2)], "hidden items are counted")
        XCTAssertFalse(browser.busy)
        XCTAssertEqual(names(bin), [".hidden", "old.txt"])
        browser.confirm = { [self] _ in (try? file("bin/late.txt")) != nil }
        await settle { [self] in browser.emptyTrash() }
        XCTAssertEqual(names(bin), ["late.txt"])
        XCTAssertNil(browser.undoTitle)
        XCTAssertFalse(dismissAlert())
    }

    func testReturnNeverEmptiesTheTrash() {
        let dialog = Confirmation.emptyTrash(3).dialog()
        XCTAssertTrue(dialog.messageText.contains("3개"))
        XCTAssertEqual(dialog.buttons.map(\.keyEquivalent), ["", "\u{1b}"])
        XCTAssertTrue(dialog.buttons[0].hasDestructiveAction)
        XCTAssertEqual(Confirmation.openFiles(30).dialog().buttons[0].keyEquivalent, "\r")
    }

    func testClickingTheEjectButtonEjectsThatDiskWithoutOpeningIt() async throws {
        var asked: [URL] = []
        browser.unmount = { url, _ in asked.append(url) }
        browser.showWindow(nil)
        await drainMainQueue()
        browser.tree.setSections([("디스크", [("Mac", left, "internaldrive", .folder), ("USB", right, "externaldrive", .ejectable)])])
        outline.layoutSubtreeIfNeeded()
        let buttons = try (1...2).map { row in
            let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true))
            cell.layoutSubtreeIfNeeded()
            return cell.subviews.flatMap(\.subviews).compactMap { $0 as? StudioButton }
        }
        XCTAssertEqual(buttons.map(\.count), [0, 1])
        let button = try XCTUnwrap(buttons.last?.first)
        try click(button, at: NSPoint(x: button.bounds.midX, y: button.bounds.midY))
        XCTAssertEqual(asked, [right])
        XCTAssertEqual(browser.left.session.url, left)
    }

    func testPanesLeaveADiskThatWentAway() async throws {
        let disk = root.appendingPathComponent("disk", isDirectory: true)
        try file("disk/folder/a.txt")
        try file("disk2/b.txt")
        browser.home = left
        let (inside, beside) = (disk.appendingPathComponent("folder"), root.appendingPathComponent("disk2"))
        await loaded(browser.left, until: { self.browser.left.session.url.path == inside.path }, after: { [self] in browser.left.navigate(to: inside) })
        await loaded(browser.right, until: { self.browser.right.session.url.path == beside.path }, after: { [self] in
            browser.right.navigate(to: beside)
        })
        let gone = Notification(name: NSWorkspace.didUnmountNotification, object: nil, userInfo: [NSWorkspace.volumeURLUserInfoKey: disk])
        await loaded(browser.left, until: { self.browser.left.session.url == self.left }, after: { [self] in browser.volumesChanged(gone) })
        XCTAssertEqual(browser.right.session.url.path, beside.path, "a disk with a longer name is another disk")
    }
}

/// A drag as the destination sees it, with its own pasteboard.
final class FakeDrag: NSObject, NSDraggingInfo {
    @MainActor private static var count = 0
    let draggingPasteboard = NSPasteboard(name: .init("ihf-drag-\(UUID())"))
    let draggingSourceOperationMask: NSDragOperation
    let draggingSequenceNumber: Int
    let draggingDestinationWindow: NSWindow? = nil
    /// In the window.
    var draggingLocation = NSPoint.zero
    let draggedImageLocation = NSPoint.zero
    let draggedImage: NSImage? = nil
    /// Nothing when it comes from another app.
    var draggingSource: Any?
    let springLoadingHighlight = NSSpringLoadingHighlight.none
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0

    @MainActor
    convenience init(_ urls: [URL], _ mask: NSDragOperation) {
        self.init(objects: urls.map { $0 as NSURL }, mask)
    }

    @MainActor
    convenience init(item: NSPasteboardItem, _ mask: NSDragOperation) {
        self.init(objects: [item], mask)
    }

    @MainActor
    private init(objects: [any NSPasteboardWriting], _ mask: NSDragOperation) {
        Self.count += 1
        draggingSequenceNumber = Self.count
        draggingSourceOperationMask = mask
        super.init()
        draggingPasteboard.clearContents()
        draggingPasteboard.writeObjects(objects)
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
