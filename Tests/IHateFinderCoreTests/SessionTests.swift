import XCTest
@testable import IHateFinderCore

@MainActor
final class SessionTests: TempTestCase {
    /// Subscribes before acting, then waits for the session to commit a listing that satisfies `done`.
    private func settle(_ session: BrowserSession, until done: @escaping () -> Bool = { true }, after action: () -> Void) async {
        let committed = expectation(description: "committed")
        let revision = session.revision
        var fulfilled = false
        session.onChange = {
            guard !fulfilled, !session.isLoading, session.revision > revision || session.load != .idle, done() else { return }
            fulfilled = true
            committed.fulfill()
        }
        action()
        await fulfillment(of: [committed], timeout: 5)
    }

    private func session(at url: URL, fallbacks: [URL] = []) -> BrowserSession {
        BrowserSession(PaneState(path: url.path), ops: ops(), fallbacks: fallbacks)
    }

    func testVisitsKeepTheirViewForBackAndForward() async throws {
        let (a, b) = (try folder("a"), try folder("b"))
        try file("a/one.txt")
        let pane = session(at: a)
        XCTAssertNil(pane.state, "nothing is saved before the first listing")
        await settle(pane) { pane.reload() }
        XCTAssertEqual(pane.entries.map(\.name), ["one.txt"])
        let view = BrowserSession.View(selection: [a.appendingPathComponent("one.txt")], scroll: 12, lens: .filter("one"))
        pane.captureView = { view }
        await settle(pane) { pane.navigate(to: b) }
        XCTAssertTrue(pane.canGoBack)
        XCTAssertNil(pane.arrived)
        await settle(pane) { pane.goBack() }
        XCTAssertEqual(pane.url, a)
        XCTAssertEqual(pane.arrived, view)
        XCTAssertTrue(pane.canGoForward)
        await settle(pane) { pane.goForward() }
        XCTAssertEqual(pane.url, b)
        XCTAssertEqual(pane.state?.path, b.path)
    }

    func testAFailedNavigationKeepsTheListAndHistory() async throws {
        let a = try folder("a")
        let pane = session(at: a)
        await settle(pane) { pane.reload() }
        let missing = root.appendingPathComponent("missing")
        await settle(pane) { pane.navigate(to: missing) }
        XCTAssertEqual(pane.url, a)
        XCTAssertFalse(pane.canGoBack)
        guard case .failed(let url, _) = pane.load, url.path == missing.path else { return XCTFail("expected a failure, got \(pane.load)") }
    }

    func testOnlyTheLastRequestIsCommitted() async throws {
        let (a, b, c) = (try folder("a"), try folder("b"), try folder("c"))
        let pane = session(at: a)
        await settle(pane) { pane.reload() }
        await settle(pane, until: { pane.url == c }, after: {
            pane.navigate(to: b)
            pane.navigate(to: c)
        })
        XCTAssertEqual(pane.url, c)
        await settle(pane) { pane.goBack() }
        XCTAssertEqual(pane.url, a, "the superseded folder never entered the history")
    }

    func testGoingUpStopsAtTheRoot() async throws {
        let pane = session(at: URL(fileURLWithPath: "/"))
        XCTAssertFalse(pane.goUp())
    }

    func testRestoringFallsBackToTheNextFolderAndSaysWhy() async throws {
        let home = try folder("home")
        let pane = session(at: root.appendingPathComponent("gone"), fallbacks: [home, home])
        await settle(pane) { pane.reload() }
        XCTAssertEqual(pane.url, home)
        XCTAssertTrue(pane.notice?.contains("gone") == true)
        XCTAssertTrue(pane.notice?.contains("대신 \(home.path)") == true)
        await settle(pane) { pane.navigate(to: root) }
        XCTAssertNil(pane.notice)
    }

    func testSortingReordersWithoutAnotherVisit() async throws {
        let a = try folder("a")
        try file("a/b.txt", "bb")
        try file("a/a.txt", "a")
        let pane = session(at: a)
        await settle(pane) { pane.reload() }
        let sorted = expectation(description: "sorted")
        sorted.assertForOverFulfill = false
        pane.onChange = { if pane.entries.first?.name == "b.txt" { sorted.fulfill() } }
        pane.setSort(Sort(.size, ascending: false))
        XCTAssertFalse(pane.isLoading, "sorting does not read the folder again")
        await fulfillment(of: [sorted], timeout: 5)
        XCTAssertFalse(pane.canGoBack)
        XCTAssertEqual(pane.state?.sortColumn, .size)
    }

    func testAChangeMadeByAnotherAppIsPickedUp() async throws {
        let a = try folder("a")
        let pane = session(at: a)
        await settle(pane) { pane.reload() }
        await settle(pane, until: { pane.entries.map(\.name) == ["new.txt"] }, after: { _ = try? self.file("a/new.txt") })
        XCTAssertEqual(pane.entries.map(\.name), ["new.txt"])
    }
}

final class StoreTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        defaults = UserDefaults(suiteName: "ihf-store-\(UUID())")
    }

    /// Exactly what the previous release wrote.
    func testReadsTheStoredFormatOfThePreviousRelease() {
        let old = #"{"dual":true,"left":{"ascending":false,"includeHidden":true,"path":"\/Users\/x\/한글 폴더","sortColumn":"size"},"#
            + #""right":{"ascending":true,"includeHidden":false,"path":"\/tmp","sortColumn":"name"}}"#
        defaults.set(Data(old.utf8), forKey: "workspace.v1")
        defaults.set(Data(#"["\/Users\/x\/Fav","\/Volumes\/Disk"]"#.utf8), forKey: "favorite-places.v1")
        let store = Store(defaults)
        let folder = PaneState(path: "/Users/x/한글 폴더", sortColumn: .size, ascending: false, includeHidden: true)
        XCTAssertEqual(store.windows, [WindowState(tabs: [Workspace(left: folder, right: PaneState(path: "/tmp"), dual: true)])])
        store.windows = [WindowState(tabs: [Workspace(left: PaneState(path: "/new"), right: PaneState(path: "/new"), dual: false)])]
        XCTAssertEqual(store.windows.map { $0.tabs.map(\.left.path) }, [["/new"]], "the old value only counts until windows are saved")
        XCTAssertEqual(store.favorites.map(\.path), ["/Users/x/Fav", "/Volumes/Disk"])
    }

    func testRoundTripsAndRejectsBadData() throws {
        let store = Store(defaults)
        let tab = { (path: String) in Workspace(left: PaneState(path: path), right: PaneState(path: "/b", sortColumn: .kind), dual: false) }
        let windows = [WindowState(frame: CGRect(x: 10, y: 20, width: 900, height: 600), tabs: [tab("/a"), tab("/c")], selected: 1),
                       WindowState(tabs: [tab("/d")])]
        store.windows = windows
        XCTAssertEqual(store.windows, windows)
        store.windows = [WindowState(tabs: [Workspace(left: PaneState(path: "/a", grid: true), right: PaneState(path: "/b"), dual: true)])]
        XCTAssertEqual(store.windows.first?.tabs.first.map { [$0.left.grid, $0.right.grid] }, [true, false])
        store.windows = [WindowState(tabs: [tab("relative"), tab("/a")], selected: 7), WindowState(tabs: [tab("relative")])]
        XCTAssertEqual(store.windows, [WindowState(tabs: [tab("/a")], selected: 0)])
        defaults.set(Data(#"[{"tabs":[{"dual":true}],"selected":0}]"#.utf8), forKey: "windows.v1")
        XCTAssertEqual(store.windows, [])
    }

    func testFavoritesAreLocalAbsoluteAndUnique() {
        let store = Store(defaults)
        store.favorites = [URL(fileURLWithPath: "/a/../b"), URL(fileURLWithPath: "/b/")] + [URL(string: "https://example.com/c")].compactMap { $0 }
        XCTAssertEqual(store.favorites.map(\.path), ["/b"])
    }
}
