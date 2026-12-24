import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// A browser whose panes, pasteboard and Trash all live in a temporary folder.
@MainActor
class BrowserTestCase: XCTestCase {
    let fm = FileManager.default
    var root: URL!
    var left: URL!
    var right: URL!
    var bin: URL!
    var browser: BrowserWindowController!
    /// The end of a press that lasts.
    private var up: NSEvent?

    /// Seed files before either pane starts watching its folder for changes.
    var initialFiles: [String] { [] }
    /// How something gets into the Trash. Each item has a folder of its own there, so that names never meet.
    var trash: @Sendable (URL) throws -> URL { binTrash(bin) }

    override func setUp() async throws {
        _ = NSApplication.shared
        root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("ihf-app-\(UUID())", isDirectory: true)
        (left, right, bin) = (root.appendingPathComponent("left"), root.appendingPathComponent("right"), root.appendingPathComponent("bin"))
        for folder in [left, right, bin].compactMap({ $0 }) { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        (left, right) = (left.standardizedFileURL, right.standardizedFileURL)
        for path in initialFiles { try file(path) }
        let clipboard = FileClipboard(NSPasteboard(name: .init("ihf-test-\(UUID())")))
        var ops = FileOps(trash: trash, sameVolume: FileOps.volumesMatch)
        ops.trashFolder = URL(fileURLWithPath: bin.path, isDirectory: true)
        ops.otherTrashes = { [] }
        ops.cloudDrive = nil
        ops.spotlight = { _, _, _ in [] }
        let workspace = Workspace(left: PaneState(path: left.path), right: PaneState(path: right.path), dual: false)
        browser = BrowserWindowController(clipboard: clipboard, store: nil, ops: ops, workspace: workspace)
        browser.decideConflict = { _, _ in .keepBoth }
        // A dialog would wait for someone to click.
        browser.confirm = {
            XCTFail("nobody expects \($0)")
            return false
        }
        _ = (browser.left.view, browser.right.view)
        await loaded(browser.left)
        await loaded(browser.right)
    }

    override func tearDown() async throws {
        browser.window?.close()
        try fm.removeItem(at: root)
    }

    @discardableResult
    func file(_ path: String, _ text: String = "x") throws -> URL {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url.standardizedFileURL
    }

    func names(_ url: URL) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
    }

    /// Waits until the pane has redrawn a listing of its folder that satisfies `done`, triggering `action` after subscribing.
    /// A list is not redrawn while a name is edited, so then it is enough that the folder has been read.
    func loaded(_ pane: FilePaneController, until done: @escaping () -> Bool = { true }, after action: @escaping () -> Void = {}) async {
        let shown = expectation(description: "listing")
        shown.assertForOverFulfill = false
        let ready = { !pane.session.isLoading && pane.session.state != nil && done() }
        let changed = pane.session.onChange
        pane.onShow = { if ready() { shown.fulfill() } }
        pane.session.onChange = {
            changed?()
            if pane.isRenaming, ready() { shown.fulfill() }
        }
        defer { (pane.onShow, pane.session.onChange) = (nil, changed) }
        action()
        if ready() { shown.fulfill() }
        await fulfillment(of: [shown], timeout: 5)
    }

    /// Waits for work already queued on the main queue, such as a rename started after a reveal.
    func drainMainQueue() async {
        let drained = expectation(description: "main queue")
        DispatchQueue.main.async { drained.fulfill() }
        await fulfillment(of: [drained], timeout: 5)
    }

    /// Waits for something that says nothing when it happens. Each turn of the main queue looks again.
    func look(file: StaticString = #filePath, line: UInt = #line, _ done: () -> Bool) async {
        let end = ProcessInfo.processInfo.systemUptime + 5
        while ProcessInfo.processInfo.systemUptime < end {
            if done() { return }
            await Task.yield()
            await drainMainQueue()
        }
        XCTFail("it did not happen", file: file, line: line)
    }

    /// Runs a command that starts a file operation and waits for it to finish and both lists to settle.
    func settle(_ action: @escaping () -> Void) async {
        let finished = expectation(description: "operation")
        browser.onSettled = { finished.fulfill() }
        action()
        await fulfillment(of: [finished], timeout: 5)
        browser.onSettled = nil
        await loaded(browser.left)
        await loaded(browser.right)
    }

    /// Sends a real press and release through the application.
    func click(_ view: NSView, at point: NSPoint, count: Int = 1, flags: NSEvent.ModifierFlags = []) throws {
        let window = try XCTUnwrap(view.window)
        let location = view.convert(point, to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: count, clickCount: count, pressure: 1))
        }
        let down = try event(.leftMouseDown)
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
        NSApp.sendEvent(down)
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true) { window.sendEvent(up) }
    }

    /// The system setting for double-clicking a title bar, for this process only.
    func doubleClickSetting(_ value: String) {
        let defaults = UserDefaults.standard
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["AppleActionOnDoubleClick"] = value
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    /// Presses at one point and lets go at the other, with some way in between as a mouse has.
    func drag(_ view: NSView, from start: NSPoint, to end: NSPoint) throws {
        let window = try XCTUnwrap(view.window)
        let event = { (type: NSEvent.EventType, point: NSPoint) throws in
            let time = ProcessInfo.processInfo.systemUptime
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: time,
                                                   windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        for part in stride(from: 0.2, through: 1, by: 0.2) {
            let point = NSPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part)
            NSApp.postEvent(try event(.leftMouseDragged, point), atStart: false)
        }
        NSApp.postEvent(try event(.leftMouseUp, end), atStart: false)
        NSApp.sendEvent(try event(.leftMouseDown, start))
    }

    /// Presses a file and lets go only when its folder has been read again. Only for tests that are not `async`: those are part of the main queue,
    /// and while AppKit follows the mouse nothing else in that queue would run.
    func press(_ view: NSView, at point: NSPoint, during change: () throws -> Void = {}) throws {
        let (window, session, location) = (try XCTUnwrap(view.window), browser.focused.session, view.convert(point, to: nil))
        let event = { (type: NSEvent.EventType) throws in
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        let (changed, revision) = (session.onChange, session.revision)
        up = try event(.leftMouseUp)
        session.onChange = { [weak self] in
            changed?()
            if !session.isLoading, session.revision > revision { self?.letGo() }
        }
        // The mouse is followed until it is up, so a folder that is never read again would end in no failure at all.
        let limit = Timer(timeInterval: 5, target: self, selector: #selector(letGo), userInfo: nil, repeats: false)
        RunLoop.main.add(limit, forMode: .common)
        try change()
        NSApp.sendEvent(try event(.leftMouseDown))
        XCTAssertTrue(limit.isValid, "the folder was not read again")
        limit.invalidate()
        session.onChange = changed
    }

    /// Waits for the focused list to show an item, in tests that are not `async`.
    func waitForRow(_ name: String) {
        let (pane, shown) = (browser.focused, expectation(description: "listing"))
        shown.assertForOverFulfill = false
        let look = { if pane.rows.contains(where: { $0.name == name }) { shown.fulfill() } }
        pane.onShow = look
        look()
        wait(for: [shown], timeout: 5)
        pane.onShow = nil
    }

    @objc private func letGo() {
        up.map { NSApp.postEvent($0, atStart: false) }
        up = nil
    }

    /// Occupies the turn with an operation that ends only when the returned gate opens.
    func hold(_ items: [URL] = [], to destination: URL? = nil, moving: Bool = false) -> DispatchSemaphore {
        let gate = DispatchSemaphore(value: 0)
        let operation = FileOperation("오래 걸리는 작업", undo: nil) { _, _, _ in
            gate.wait()
            return []
        }
        (operation.items, operation.destination, operation.changesItems) = (items, destination, moving)
        browser.run(operation)
        return gate
    }

    /// Waits for `count` operations to finish.
    func finishAll(_ count: Int, after action: @escaping () -> Void) async {
        let done = expectation(description: "operations")
        done.expectedFulfillmentCount = count
        browser.onSettled = { done.fulfill() }
        action()
        await fulfillment(of: [done], timeout: 5)
        browser.onSettled = nil
    }

    /// Waits for the next sheet and presses one of its buttons, after `prepare` has filled it in.
    func answer(_ button: String, prepare: (NSWindow) throws -> Void = { _ in }, after action: () -> Void = {}) async throws {
        let shown = expectation(forNotification: NSWindow.willBeginSheetNotification, object: browser.window)
        action()
        await fulfillment(of: [shown], timeout: 5)
        await drainMainQueue()
        let sheet = try XCTUnwrap(browser.window?.attachedSheet)
        try prepare(sheet)
        try XCTUnwrap(sheet.contentView?.all(NSButton.self).first { $0.title == button }, "no button \(button)").performClick(nil)
    }

    /// Sends a key press through the application.
    func press(_ code: UInt16, _ text: String = "", flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false) throws {
        let window = try XCTUnwrap(browser.window)
        NSApp.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: isRepeat, keyCode: code)))
    }

    /// Goes to a folder in the focused pane and waits until it is shown.
    func open(_ folder: URL, until done: @escaping () -> Bool = { true }) async {
        let pane = browser.focused
        await loaded(pane, until: { pane.session.url.path == folder.path && done() }, after: { pane.navigate(to: folder) })
    }

    /// Whether an alert is on screen; closes it.
    func dismissAlert() -> Bool {
        guard let window = browser.window, let sheet = window.attachedSheet else { return false }
        window.endSheet(sheet)
        return true
    }

    /// Selects rows by name in the focused pane.
    func select(_ names: String..., in pane: FilePaneController? = nil) {
        let pane = pane ?? browser.focused
        pane.table.selectRowIndexes(IndexSet(pane.rows.indices.filter { names.contains(pane.rows[$0].name) }), byExtendingSelection: false)
    }

    func reload(_ pane: FilePaneController? = nil) async {
        let pane = pane ?? browser.focused
        let revision = pane.session.revision
        await loaded(pane, until: { pane.session.revision > revision }, after: { pane.session.reload() })
    }
}

extension NSView {
    /// Every view of a kind in here.
    func all<View: NSView>(_ kind: View.Type) -> [View] {
        subviews.flatMap { [$0 as? View].compactMap { $0 } + $0.all(kind) }
    }
}

/// Preferences that nobody else sees.
final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]

    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
}

func binTrash(_ bin: URL) -> @Sendable (URL) throws -> URL {
    { url in
        let holder = bin.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: holder, withIntermediateDirectories: true)
        let trashed = holder.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: trashed)
        return trashed
    }
}
