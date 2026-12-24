import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// Tabs, and bringing every window back at the next launch.
@MainActor
final class WindowsTests: BrowserTestCase {
    private let defaults = MemoryDefaults()
    private var app: AppDelegate!

    private func makeApp() -> AppDelegate {
        AppDelegate(clipboard: browser.clipboard, store: Store(defaults), ops: browser.left.session.ops)
    }

    private func tab(_ folder: URL, dual: Bool = false) -> Workspace {
        Workspace(left: PaneState(path: folder.path, sortColumn: .size), right: PaneState(path: right.path), dual: dual)
    }

    private func paths(_ states: [WindowState]) -> [[String]] {
        states.map { $0.tabs.map { URL(fileURLWithPath: $0.left.path).lastPathComponent } }
    }

    private func group(_ browser: BrowserWindowController?) -> [NSWindow] {
        browser?.window?.tabGroup?.windows ?? []
    }

    override func setUp() async throws {
        try await super.setUp()
        app = makeApp()
    }

    override func tearDown() async throws {
        app.browsers.forEach { $0.window?.close() }
        await drainMainQueue()
        try await super.tearDown()
    }

    func testANewTabStartsWhereYouAreInTheSameWindow() async throws {
        app.store.windows = [WindowState(tabs: [tab(left, dual: true)])]
        app.restoreWindows()
        let first = try XCTUnwrap(app.browsers.first)
        await loaded(first.right)
        first.focus(first.right)
        first.newWindowForTab(nil)
        XCTAssertEqual(app.browsers.count, 2)
        let second = try XCTUnwrap(app.browsers.last)
        XCTAssertEqual(group(first), [first, second].compactMap(\.window))
        XCTAssertEqual(second.left.session.url.path, right.path, "the focused pane leads")
        XCTAssertTrue(first.window?.tabGroup?.selectedWindow === second.window)
        XCTAssertNil(second.undoTitle)
    }

    func testFoldersOpenInTabsAndManyAskFirst() async throws {
        for index in 0..<11 { try fm.createDirectory(at: left.appendingPathComponent("f\(index)"), withIntermediateDirectories: true) }
        try file("left/a.txt")
        await reload()
        var opened: [String] = []
        browser.onNewTab = { opened.append(URL(fileURLWithPath: $0.left.path).lastPathComponent) }
        let action = #selector(BrowserWindowController.openInNewTab(_:))
        select("f1", "a.txt")
        XCTAssertFalse(browser.canPerform(action), "files have no tab")
        select("f1", "f2")
        XCTAssertTrue(browser.canPerform(action))
        browser.openInNewTab(NSMenuItem())
        XCTAssertEqual(opened, ["f1", "f2"])
        var asked: [Confirmation] = []
        browser.confirm = { asked.append($0); return false }
        browser.left.table.selectRowIndexes(IndexSet(browser.left.rows.indices.filter { browser.left.rows[$0].isDirectory }), byExtendingSelection: false)
        browser.openInNewTab(NSMenuItem())
        XCTAssertEqual(asked, [.openTabs(11)])
        XCTAssertEqual(opened.count, 2)
    }

    func testEveryWindowAndTabComesBack() async throws {
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let frame = CGRect(x: screen.minX + 20, y: screen.minY + 20, width: 900, height: 600)
        app.store.windows = [WindowState(tabs: [tab(left), tab(bin, dual: true), tab(right)], selected: 1), WindowState(frame: frame, tabs: [tab(root)])]
        app.restoreWindows()
        XCTAssertEqual(app.browsers.count, 4)
        app.save()
        let saved = app.store.windows
        XCTAssertEqual(paths(saved), [["left", "bin", "right"], [root.lastPathComponent]], "front window first")
        XCTAssertEqual(saved[0].selected, 1)
        XCTAssertEqual(saved[0].tabs[1], tab(bin, dual: true))
        XCTAssertEqual(saved[1].frame, frame)

        let next = makeApp()
        next.restoreWindows()
        XCTAssertEqual(paths(next.windowStates), paths(saved))
        XCTAssertEqual(next.windowStates.map(\.selected), saved.map(\.selected))
        XCTAssertEqual(next.windowStates.map(\.frame), saved.map(\.frame))
        next.browsers.forEach { $0.window?.close() }
        await drainMainQueue()
    }

    func testClosedTabsAreForgottenButTheLastWindowIsKeptWhole() async throws {
        app.store.windows = [WindowState(tabs: [tab(left), tab(bin), tab(right)]), WindowState(tabs: [tab(root)])]
        app.restoreWindows()
        app.save()
        app.browsers.first { $0.left.session.url.path == root.path }?.window?.close()
        await drainMainQueue()
        XCTAssertEqual(paths(app.store.windows), [["left", "bin", "right"]])
        app.browsers.first { $0.left.session.url.path == bin.path }?.window?.close()
        await drainMainQueue()
        XCTAssertEqual(paths(app.store.windows), [["left", "right"]])
        app.browsers.compactMap(\.window).forEach { $0.close() }
        await drainMainQueue()
        XCTAssertTrue(app.browsers.isEmpty)
        XCTAssertEqual(paths(app.store.windows), [["left", "right"]], "closing the last window ends the app; it comes back whole")
    }

    func testCommandWClosesOnlyTheTabInFront() async throws {
        app.store.windows = [WindowState(tabs: [tab(left), tab(bin), tab(right)], selected: 1)]
        app.restoreWindows()
        await drainMainQueue()
        let item = try XCTUnwrap(AppDelegate.mainMenu(target: app).items.last?.submenu?.items.first { $0.keyEquivalent == "w" })
        XCTAssertEqual(item.keyEquivalentModifierMask, .command)
        let action = try XCTUnwrap(item.action)
        XCTAssertTrue(NSApp.sendAction(action, to: app.browsers[1], from: item))
        await drainMainQueue()
        XCTAssertEqual(paths(app.store.windows), [["left", "right"]])
    }

    func testTheRedButtonClosesEveryTabOrNone() async throws {
        app.store.windows = [WindowState(tabs: [tab(left), tab(bin)])]
        app.restoreWindows()
        await drainMainQueue()
        let (front, back) = (try XCTUnwrap(app.browsers.first), try XCTUnwrap(app.browsers.last))
        let gate = DispatchSemaphore(value: 0)
        back.run(FileOperation("오래 걸리는 작업", undo: nil) { _, _, _ in
            gate.wait()
            return []
        })
        let button = try XCTUnwrap(front.window?.standardWindowButton(.closeButton))
        button.performClick(nil)
        XCTAssertEqual(app.browsers.count, 2)
        XCTAssertTrue(front.window?.tabGroup?.selectedWindow === back.window, "shows the tab that is still at work")
        let sheet = try XCTUnwrap(back.window?.attachedSheet)
        back.window?.endSheet(sheet)
        let finished = expectation(description: "operation")
        back.onSettled = { finished.fulfill() }
        gate.signal()
        await fulfillment(of: [finished], timeout: 5)
        try XCTUnwrap(back.window?.standardWindowButton(.closeButton)).performClick(nil)
        XCTAssertTrue(app.browsers.isEmpty)
        await drainMainQueue()
        XCTAssertEqual(paths(app.store.windows), [["left", "bin"]], "the last window comes back with its tabs")
    }

    // MARK: Ending the app

    private func restoreOne() async throws -> BrowserWindowController {
        app.store.windows = [WindowState(tabs: [tab(left)])]
        app.restoreWindows()
        let browser = try XCTUnwrap(app.browsers.first)
        await loaded(browser.left)
        return browser
    }

    func testWhatWentWrongIsSaidBeforeTheAppEnds() async throws {
        let browser = try await restoreOne()
        var told: [String] = []
        app.ask = { told.append($0.messageText); return .alertFirstButtonReturn }
        app.shared.lastKey = .greatestFiniteMagnitude
        browser.transfer([left.appendingPathComponent("gone.txt")], to: right, move: false)
        browser.alert("나중에 말해도 되는 것", since: 0)
        await look { !browser.busy }
        XCTAssertNil(browser.window?.attachedSheet, "someone is typing")
        XCTAssertEqual(app.applicationShouldTerminate(.shared), .terminateNow)
        XCTAssertEqual(told.count, 1, "\(told)")
        XCTAssertTrue(told.first?.hasPrefix("파일 작업 결과") == true)
        app.shared.lastKey = 0
        await look { browser.window?.attachedSheet != nil }
        browser.window?.attachedSheet.map { browser.window?.endSheet($0) }
        let again = expectation(forNotification: NSWindow.willBeginSheetNotification, object: browser.window)
        again.isInverted = true
        await fulfillment(of: [again], timeout: 0.5)
        XCTAssertTrue(app.shared.reports.isEmpty)
    }

    func testAnAppAtWorkDoesNotEndAndSaysWhy() async throws {
        let (browser, gate) = (try await restoreOne(), DispatchSemaphore(value: 0))
        browser.run(FileOperation("오래 걸리는 작업", undo: nil) { _, _, _ in
            gate.wait()
            return []
        })
        try file("left/a.txt")
        await loaded(browser.left, until: { browser.left.rows.count == 1 })
        browser.left.pick(0)
        browser.beginRename()
        XCTAssertTrue(browser.left.isRenaming)
        for _ in 0..<2 { XCTAssertEqual(app.applicationShouldTerminate(.shared), .terminateCancel) }
        let sheet = try XCTUnwrap(browser.window?.attachedSheet)
        XCTAssertFalse(browser.left.isRenaming)
        browser.window?.endSheet(sheet)
        gate.signal()
        await look { !browser.busy }
        XCTAssertNil(browser.window?.attachedSheet, "once is enough")
        XCTAssertEqual(app.applicationShouldTerminate(.shared), .terminateNow)
    }

    func testTabsReadTheirFoldersWhenSomeoneTurnsToThem() async throws {
        app.store.windows = [WindowState(tabs: [tab(left), tab(bin), tab(right)], selected: 1)]
        app.restoreWindows()
        await drainMainQueue()
        XCTAssertEqual(app.browsers.map(\.isBuilt), [false, true, false])
        XCTAssertEqual(group(app.browsers[1]).map(\.title), ["left", "휴지통", "right"], "their names are known")
        XCTAssertEqual(paths(app.windowStates), [["left", "bin", "right"]])
        let last = app.browsers[2]
        last.showWindow(nil)
        XCTAssertTrue(last.isBuilt)
        await loaded(last.left, until: { last.left.session.url == self.right })
        XCTAssertEqual(app.browsers.map(\.isBuilt), [false, true, true])
    }

    func testAWindowThatFilledTheScreenIsRemembered() throws {
        app.store.windows = [WindowState(tabs: [tab(left)])]
        app.restoreWindows()
        let browser = try XCTUnwrap(app.browsers.first)
        let frame = try XCTUnwrap(browser.window?.frame)
        browser.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification))
        browser.window?.setFrame(frame.insetBy(dx: 10, dy: 10), display: false)
        XCTAssertEqual(app.windowStates.map(\.fullScreen), [true])
        XCTAssertEqual(app.windowStates.first?.frame, frame, "the frame is the one it goes back to")
        browser.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification))
        XCTAssertEqual(app.windowStates.map(\.fullScreen), [false])
        XCTAssertEqual(app.windowStates.first?.frame, browser.window?.frame)
    }

    func testAWindowOffEveryScreenIsBroughtBack() throws {
        app.store.windows = [WindowState(frame: CGRect(x: 90_000, y: 90_000, width: 900, height: 600), tabs: [tab(left)])]
        app.restoreWindows()
        let frame = try XCTUnwrap(app.browsers.first?.window?.frame)
        XCTAssertTrue(NSScreen.screens.contains { $0.frame.intersects(frame) })
    }
}
