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

    /// Seed files before either pane starts watching its folder for changes.
    var initialFiles: [String] { [] }

    override func setUp() async throws {
        _ = NSApplication.shared
        root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("ihf-app-\(UUID())", isDirectory: true)
        (left, right, bin) = (root.appendingPathComponent("left"), root.appendingPathComponent("right"), root.appendingPathComponent("bin"))
        for folder in [left, right, bin].compactMap({ $0 }) { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        (left, right) = (left.standardizedFileURL, right.standardizedFileURL)
        for path in initialFiles { try file(path) }
        let clipboard = FileClipboard(NSPasteboard(name: .init("ihf-test-\(UUID())")))
        var ops = FileOps(trash: binTrash(bin), sameVolume: FileOps.volumesMatch)
        ops.trashFolder = URL(fileURLWithPath: bin.path, isDirectory: true)
        ops.otherTrashes = { [] }
        ops.cloudDrive = nil
        ops.spotlight = { _, _ in [] }
        let workspace = Workspace(left: PaneState(path: left.path), right: PaneState(path: right.path), dual: false)
        browser = BrowserWindowController(clipboard: clipboard, store: nil, ops: ops, workspace: workspace)
        browser.decideConflict = { _, _ in .keepBoth }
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

func binTrash(_ bin: URL) -> @Sendable (URL) throws -> URL {
    { url in
        let holder = bin.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: holder, withIntermediateDirectories: true)
        let trashed = holder.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: trashed)
        return trashed
    }
}
