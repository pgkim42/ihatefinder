import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// What other apps and the Dock ask for.
@MainActor
final class RequestTests: BrowserTestCase {
    private var app: AppDelegate!
    override var initialFiles: [String] { ["left/a.txt", "left/b.txt", "right/c.txt"] }

    override func setUp() async throws {
        try await super.setUp()
        let store = Store(MemoryDefaults())
        store.windows = [WindowState(tabs: [Workspace(left: PaneState(path: left.path), right: PaneState(path: right.path), dual: false)])]
        app = AppDelegate(clipboard: browser.clipboard, store: store, ops: browser.left.session.ops)
    }

    override func tearDown() async throws {
        app.browsers.forEach { $0.window?.close() }
        await drainMainQueue()
        NSApp.servicesProvider = nil
        try await super.tearDown()
    }

    /// The app is up, with one window at `left`.
    private func start() async throws -> BrowserWindowController {
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let first = try XCTUnwrap(app.browsers.first)
        await loaded(first.left)
        return first
    }

    func testARequestFromBeforeTheWindowsWereThereIsNotLost() async throws {
        app.receive(OpenRequest.all([right.appendingPathComponent("c.txt")]))
        XCTAssertTrue(app.browsers.isEmpty)
        _ = try await start()
        XCTAssertEqual(app.browsers.count, 2)
        let tab = try XCTUnwrap(app.browsers.last)
        await loaded(tab.left, until: { tab.left.selection.map(\.name) == ["c.txt"] })
        XCTAssertEqual(tab.left.session.url, right)
    }

    func testAFolderOpensInATabUnlessItIsOpenAlready() async throws {
        let first = try await start()
        app.receive([.folder(right)])
        XCTAssertEqual(app.browsers.count, 2, "where someone is working stays as it is")
        let tab = try XCTUnwrap(app.browsers.last)
        await loaded(tab.left, until: { tab.left.session.url == self.right })
        XCTAssertEqual(first.left.session.url, left)
        XCTAssertFalse(tab.left.session.canGoBack, "the tab begins there")
        app.receive(OpenRequest.all([left.appendingPathComponent("a.txt"), left.appendingPathComponent("b.txt")]))
        XCTAssertEqual(app.browsers.count, 2)
        await loaded(first.left, until: { first.left.selection.count == 2 })
        XCTAssertFalse(first.left.session.canGoBack)
    }

    func testANewTabOpensRightBesideTheOneInUse() async throws {
        let first = try await start()
        for name in ["one", "two"] { try fm.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true) }
        app.receive([.folder(root.appendingPathComponent("one"))])
        first.window?.makeKeyAndOrderFront(nil)
        app.receive([.folder(root.appendingPathComponent("two"))])
        let tabs = first.window?.tabGroup?.windows.compactMap { window in app.browsers.first { $0.window === window } }
        XCTAssertEqual(tabs?.map { URL(fileURLWithPath: $0.workspace.left.path).lastPathComponent }, ["left", "two", "one"])
    }

    func testAFolderInTheOtherListIsShownThere() async throws {
        let first = try await start()
        first.setDual(true)
        await loaded(first.right)
        app.receive([.reveal([right.appendingPathComponent("c.txt")])])
        XCTAssertEqual(app.browsers.count, 1)
        XCTAssertTrue(first.focused === first.right)
        await loaded(first.right, until: { first.right.selection.map(\.name) == ["c.txt"] })
        XCTAssertEqual(first.left.session.url, left)
    }

    /// A tab from the last launch is only built when it is shown, and turns the keyboard to its list a moment later.
    func testTheOtherListOfATabNobodyHasSeenYetKeepsTheKeyboard() async throws {
        let state = { (folder: URL, dual: Bool) in Workspace(left: PaneState(path: folder.path), right: PaneState(path: self.right.path), dual: dual) }
        app.store.windows = [WindowState(tabs: [state(left, false), state(bin, true)])]
        _ = try await start()
        let tab = try XCTUnwrap(app.browsers.last)
        XCTAssertFalse(tab.isBuilt)
        app.receive([.reveal([right.appendingPathComponent("c.txt")])])
        await loaded(tab.right, until: { tab.right.selection.map(\.name) == ["c.txt"] })
        await drainMainQueue()
        XCTAssertTrue(tab.focused === tab.right)
        XCTAssertTrue(tab.window?.firstResponder === tab.right.table)
    }

    func testPointingAtAFolderShowsWhereItIs() {
        XCTAssertEqual(OpenRequest.all([right], entersFolders: false).map(\.place?.path), [root.path])
        XCTAssertEqual(OpenRequest.all([right]).map(\.place?.path), [right.path])
        XCTAssertNil(OpenRequest.all([root.appendingPathComponent("gone")]).first?.place)
    }

    func testTheServicesMenuGetsAndGivesFiles() async throws {
        let first = try await start()
        XCTAssertNil(first.validRequestor(forSendType: .fileURL, returnType: nil), "there is nothing to give")
        select("a.txt", in: first.left)
        XCTAssertTrue(first.validRequestor(forSendType: .fileURL, returnType: nil) as? BrowserWindowController === first)
        XCTAssertNil(first.validRequestor(forSendType: .string, returnType: nil))
        XCTAssertNil(first.validRequestor(forSendType: .fileURL, returnType: .fileURL), "nothing comes back from a service")
        let board = NSPasteboard(name: .init("ihf-service-\(UUID())"))
        XCTAssertTrue(first.writeSelection(to: board, types: [.fileURL]))
        XCTAssertEqual((board.readObjects(forClasses: [NSURL.self]) as? [URL])?.map(\.lastPathComponent), ["a.txt"])
        board.clearContents()
        board.writeObjects([right as NSURL])
        var problem: NSString = ""
        app.openInIHateFinder(board, userData: "", error: &problem)
        XCTAssertEqual(app.browsers.last?.workspace.left.path, right.path)
    }

    func testAClosedTabComesBack() async throws {
        let first = try await start()
        app.receive([.folder(right)])
        app.browsers.last?.closeTab(nil)
        await drainMainQueue()
        XCTAssertEqual(app.browsers.count, 1)
        app.reopenTab(nil)
        XCTAssertEqual(app.browsers.count, 2)
        XCTAssertEqual(app.browsers.last?.workspace.left.path, right.path)
        XCTAssertEqual(first.window?.tabGroup?.windows.count, 2)
    }

    func testTheDockMenuLeadsToFavorites() async throws {
        app.store.favorites = [right]
        _ = try await start()
        let menu = try XCTUnwrap(app.applicationDockMenu(NSApp))
        XCTAssertEqual(menu.items.first?.title, "새 창")
        let item = try XCTUnwrap(menu.items.first { ($0.representedObject as? URL)?.path == right.path })
        app.openDockPlace(item)
        XCTAssertEqual(app.browsers.last?.workspace.left.path, right.path)
    }
}
