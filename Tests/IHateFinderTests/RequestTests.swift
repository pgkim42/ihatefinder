import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// The app with a window of its own.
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
        try await super.tearDown()
    }

    /// The app is up, with one window at `left`.
    private func start() async throws -> BrowserWindowController {
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let first = try XCTUnwrap(app.browsers.first)
        await loaded(first.left)
        return first
    }

    func testAClosedTabComesBack() async throws {
        let first = try await start()
        first.openTab(at: right, inFront: true)
        app.browsers.last?.closeTab(nil)
        await drainMainQueue()
        XCTAssertEqual(app.browsers.count, 1)
        app.reopenTab(nil)
        XCTAssertEqual(app.browsers.count, 2)
        XCTAssertEqual(app.browsers.last?.workspace.left.path, right.path)
        XCTAssertEqual(first.window?.tabGroup?.windows.count, 2)
    }
}
