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

    func testTheReasonOfAFailedVisitGoesAwayOnceSeen() async throws {
        let a = try folder("a")
        let pane = session(at: a)
        await settle(pane) { pane.reload() }
        await settle(pane) { pane.navigate(to: self.root.appendingPathComponent("missing")) }
        pane.dismissFailure()
        XCTAssertEqual(pane.load, .idle)
        try fm.removeItem(at: a)
        await settle(pane, until: { pane.load != .idle }, after: { pane.reload() })
        pane.dismissFailure()
        XCTAssertNotEqual(pane.load, .idle, "a folder that cannot be read itself keeps saying why")
    }

    func testAListingSaysWhetherAnythingChanged() async throws {
        let a = try folder("a")
        try file("a/one.txt")
        let pane = session(at: a)
        await settle(pane) { pane.reload() }
        XCTAssertFalse(pane.isSameAsBefore, "there was nothing before")
        await settle(pane) { pane.reload() }
        XCTAssertTrue(pane.isSameAsBefore)
        pane.isWatching = false
        try file("a/two.txt")
        await settle(pane) { pane.reload() }
        XCTAssertFalse(pane.isSameAsBefore)
        XCTAssertEqual(pane.entries.count, 2)
        await settle(pane) { pane.navigate(to: self.root) }
        XCTAssertFalse(pane.isSameAsBefore)
    }

    func testAFolderNobodySeesIsNotWatched() async throws {
        let pane = session(at: try folder("a"))
        await settle(pane) { pane.reload() }
        XCTAssertNotNil(pane.observer)
        pane.isWatching = false
        XCTAssertNil(pane.observer, "the system watches only so many folders for one app")
        await settle(pane) { pane.reload() }
        XCTAssertNil(pane.observer)
        pane.isWatching = true
        await settle(pane) { pane.reload() }
        await settle(pane, until: { pane.entries.count == 1 }, after: { _ = try? self.file("a/one.txt") })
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

    func testALinkToWhereOneIsAlreadyIsNoOtherPlace() async throws {
        let (a, link) = (try folder("a"), root.appendingPathComponent("a/link"))
        try fm.createSymbolicLink(at: link, withDestinationURL: a)
        let pane = session(at: a)
        await settle(pane) { pane.reload() }
        await settle(pane) { pane.navigate(to: link) }
        XCTAssertEqual(pane.url, a)
        XCTAssertFalse(pane.canGoBack)
        XCTAssertNil(pane.arrived, "what is selected stays")
        let results = BrowserSession.View(lens: .search(.subfolders("link")))
        pane.captureView = { results }
        await settle(pane) { pane.navigate(to: link) }
        XCTAssertEqual(pane.arrived, BrowserSession.View(), "from its results it leads to the folder")
        await settle(pane) { pane.goBack() }
        XCTAssertEqual(pane.arrived, results)
    }

    func testSeveralVisitsAtOnce() async throws {
        let places = [try folder("a"), try folder("b"), try folder("c"), try folder("d")]
        let pane = session(at: places[0])
        await settle(pane) { pane.reload() }
        for place in places.dropFirst() { await settle(pane) { pane.navigate(to: place) } }
        XCTAssertEqual(pane.placesBehind, [places[2], places[1], places[0]], "nearest first")
        await settle(pane) { pane.goBack(2) }
        XCTAssertEqual(pane.url, places[1])
        XCTAssertEqual([pane.placesBehind, pane.placesAhead], [[places[0]], [places[2], places[3]]])
        await settle(pane) { pane.goForward(2) }
        XCTAssertEqual([pane.placesBehind, pane.placesAhead], [[places[2], places[1], places[0]], []])
        pane.goBack(9)
        XCTAssertFalse(pane.isLoading, "there are not as many")
    }

    func testPressingTwiceBeforeTheFolderIsThereGoesTwice() async throws {
        let (a, b, c) = (try folder("a"), try folder("a/b"), try folder("a/b/c"))
        let pane = session(at: a)
        await settle(pane) { pane.reload() }
        for place in [b, c] { await settle(pane) { pane.navigate(to: place) } }
        await settle(pane, until: { pane.url == a }, after: { pane.goBack(); pane.goBack() })
        XCTAssertEqual(pane.placesAhead, [b, c])
        await settle(pane, until: { pane.url == c }, after: { pane.goForward(); pane.goForward() })
        await settle(pane, until: { pane.url == a }, after: { pane.goUp(); pane.goUp() })
        XCTAssertEqual(pane.placesBehind, [c, b, a])
        await settle(pane) { pane.navigate(to: c); pane.goBack() }
        XCTAssertEqual(pane.url, a, "going back from a folder that is not open yet stays")
        XCTAssertEqual(pane.placesBehind.count, 3)
        await settle(pane) { pane.navigate(to: b); pane.goUp() }
        XCTAssertEqual(pane.url, a)
    }

    func testARenamedFolderIsFollowedAndADeletedOneIsEmpty() async throws {
        let (a, renamed) = (try folder("x/a"), root.appendingPathComponent("x/b", isDirectory: true))
        try file("x/a/one.txt")
        let pane = session(at: a)
        await settle(pane) { pane.reload() }
        await settle(pane, until: { pane.url.path == renamed.path }, after: { try? self.fm.moveItem(at: a, to: renamed) })
        XCTAssertEqual(pane.entries.map(\.name), ["one.txt"])
        XCTAssertTrue(pane.notice?.contains(renamed.path) == true)
        XCTAssertFalse(pane.canGoBack)
        await settle(pane, until: { pane.entries.isEmpty }, after: { try? self.fm.removeItem(at: renamed) })
        guard case .failed = pane.load else { return XCTFail("expected a failure, got \(pane.load)") }
        await settle(pane, until: { pane.load == .idle }, after: { _ = try? self.file("x/b/again.txt") })
        XCTAssertEqual(pane.entries.map(\.name), ["again.txt"], "a folder made again comes back")
        try fm.removeItem(at: root.appendingPathComponent("x"))
        await settle(pane, until: { pane.url.path == self.root.path }, after: { pane.goUp() })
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
        await settle(pane) { pane.reload() }
        XCTAssertNotNil(pane.notice, "nobody has seen it yet")
        pane.dismissFailure()
        XCTAssertNil(pane.notice)
    }

    func testGoingBackLeadsPastAFolderThatIsGone() async throws {
        let (a, b, c) = (try folder("a"), try folder("b"), try folder("c"))
        let pane = session(at: a)
        await settle(pane) { pane.reload() }
        for place in [b, c] { await settle(pane) { pane.navigate(to: place) } }
        try fm.removeItem(at: b)
        await settle(pane) { pane.goBack() }
        XCTAssertEqual(pane.url, c, "it says why and stays")
        XCTAssertNotEqual(pane.load, .idle)
        await settle(pane, until: { pane.url == a }, after: { pane.goBack() })
        XCTAssertEqual(pane.placesAhead, [c])
    }

    func testAFolderThatCannotBeReadWhereItWasMovedSaysSoAndRests() async throws {
        let (a, moved) = (try folder("x/a"), root.appendingPathComponent("x/b", isDirectory: true))
        try file("x/a/one.txt")
        let pane = session(at: a)
        await settle(pane) { pane.reload() }
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: moved.path) }
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: a.path)
        await settle(pane, until: { pane.load != .idle && pane.entries.isEmpty }, after: { try? self.fm.moveItem(at: a, to: moved) })
        guard case .failed(let url, _) = pane.load else { return XCTFail("expected a failure, got \(pane.load)") }
        XCTAssertEqual(url.path, a.path)
        XCTAssertNil(pane.notice, "nobody was taken there")
        XCTAssertFalse(pane.isLoading, "it is not tried again and again")
    }

    func testAnotherFolderInTheSamePlaceIsTheOneThatCounts() async throws {
        let (a, old) = (try folder("x/a"), root.appendingPathComponent("x/old", isDirectory: true))
        let pane = session(at: a)
        await settle(pane) { pane.reload() }
        try fm.moveItem(at: a, to: old)
        await settle(pane, until: { pane.entries.map(\.name) == ["new.txt"] }, after: { _ = try? self.file("x/a/new.txt"); pane.reload() })
        await settle(pane, until: { pane.entries.isEmpty }, after: { try? self.fm.removeItem(at: a) })
        XCTAssertEqual(pane.url.path, a.path, "the folder that was here first is not followed any more")
        XCTAssertNil(pane.notice)
    }

    func testTheReasonOfAFailedVisitOutlastsChangesInTheFolder() async throws {
        let a = try folder("a")
        let pane = session(at: a)
        await settle(pane) { pane.reload() }
        await settle(pane) { pane.navigate(to: self.root.appendingPathComponent("missing")) }
        await settle(pane, until: { pane.entries.count == 1 }, after: { _ = try? self.file("a/download.part") })
        guard case .failed = pane.load else { return XCTFail("nobody has seen it yet") }
        pane.dismissFailure()
        XCTAssertEqual(pane.load, .idle)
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
    private let defaults: UserDefaults = MemoryDefaults()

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
        store.windows = [WindowState(tabs: [tab("/a")], fullScreen: true)]
        XCTAssertEqual(store.windows.map(\.fullScreen), [true])
        defaults.set(Data(#"[{"tabs":[{"dual":true}],"selected":0}]"#.utf8), forKey: "windows.v1")
        XCTAssertEqual(store.windows, [])
    }

    /// Before windows could come back filling the screen.
    func testReadsWindowsOfTheReleaseBefore() {
        let old = #"[{"tabs":[{"dual":false,"left":{"ascending":true,"includeHidden":false,"path":"\/a","sortColumn":"name","grid":false},"#
            + #""right":{"ascending":true,"includeHidden":false,"path":"\/b","sortColumn":"name","grid":true}}],"selected":0,"frame":[[1,2],[900,600]]}]"#
        defaults.set(Data(old.utf8), forKey: "windows.v1")
        let tab = Workspace(left: PaneState(path: "/a"), right: PaneState(path: "/b", grid: true), dual: false)
        XCTAssertEqual(Store(defaults).windows, [WindowState(frame: CGRect(x: 1, y: 2, width: 900, height: 600), tabs: [tab])])
    }

    func testPreferencesKeepWhatTheyCanRead() {
        let store = Store(defaults)
        XCTAssertEqual(store.preferences, Preferences())
        var chosen = Preferences()
        chosen.columns = [.size, .added]
        chosen.pictureSize = 176
        for index in 0..<40 { chosen.visit(URL(fileURLWithPath: "/\(index % 35)")) }
        store.preferences = chosen
        XCTAssertEqual(store.preferences, chosen)
        XCTAssertEqual(chosen.recentFolders.count, 30)
        XCTAssertEqual(chosen.recentFolders.prefix(2), ["/4", "/3"])
        defaults.set(Data(#"{"foldersFirst":false,"columns":["size","weight"],"pictureSize":"big","unknown":1}"#.utf8), forKey: "preferences.v1")
        var expected = Preferences()
        expected.foldersFirst = false
        XCTAssertEqual(store.preferences, expected)
    }

    func testFavoritesAreLocalAbsoluteAndUnique() {
        let store = Store(defaults)
        store.favorites = [URL(fileURLWithPath: "/a/../b"), URL(fileURLWithPath: "/b/")] + [URL(string: "https://example.com/c")].compactMap { $0 }
        XCTAssertEqual(store.favorites.map(\.path), ["/b"])
    }
}
