import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// Results and filters while things are done to what they show.
@MainActor
final class FindingTests: BrowserTestCase {
    override var initialFiles: [String] { ["left/a.txt", "left/b.txt", "left/c.txt", "left/x/one.log"] }
    private var pane: FilePaneController { browser.left }
    private var editor: NSTextView? { browser.window?.firstResponder as? NSTextView }
    private var picked: [String] { pane.selection.map(\.name) }
    private var isDone: Bool { if case .search(_, .found) = pane.lens { true } else { false } }

    override func setUp() async throws {
        try await super.setUp()
        browser.showWindow(nil)
        await drainMainQueue()
    }

    private func search(_ words: String, finds count: Int) async {
        await loaded(pane, until: { self.isDone && self.pane.rows.count == count }, after: { self.pane.runSearch(.subfolders(words), restoring: nil) })
    }

    private func filter(_ words: String) {
        if pane.lens.filterQuery == nil { browser.find() }
        pane.filterField.stringValue = words
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: pane.filterField)
    }

    // MARK: Filters

    func testAFilterRemembersWhatIsSelectedWhenItBegins() {
        select("a.txt")
        filter("b")
        XCTAssertEqual(picked, [])
        XCTAssertTrue(pane.clearLens())
        XCTAssertEqual(picked, ["a.txt"], "it can be seen again")
        browser.deselect()
        filter("txt")
        XCTAssertEqual(picked, [], "but only while it is selected")
    }

    func testEverythingAFilterHidComesBackSelected() {
        select("a.txt", "b.txt")
        for words in ["a", "a.", "txt"] { filter(words) }
        XCTAssertEqual(picked, ["a.txt", "b.txt"])
    }

    func testTheKeyboardGoesToTheListWhenTheFieldGoesAway() async throws {
        filter("a")
        XCTAssertNotNil(pane.filterField.currentEditor())
        await open(left.appendingPathComponent("x"))
        XCTAssertTrue(pane.filterField.isHidden)
        XCTAssertTrue(browser.window?.firstResponder === pane.table)
    }

    /// Closing the filter while a name is edited takes the name, and the rows must not wait for that for ever.
    func testClosingAFilterTakesTheNameBeingEdited() async throws {
        filter("b")
        select("b.txt")
        browser.beginRename()
        await settle {
            self.editor?.string = "z.txt"
            self.editor?.didChangeText()
            self.browser.left.endSearch()
        }
        await look { self.pane.rows.map(\.name) == ["x", "a.txt", "c.txt", "z.txt"] }
        XCTAssertEqual(picked, ["z.txt"])
        select("a.txt")
        filter("b")
        filter("a")
        browser.beginRename()
        pane.endSearch()
        await look { self.pane.rows.count == 4 }
        XCTAssertEqual(picked, ["a.txt"])
    }

    /// Going from name to name with Tab, or clicking another item, would otherwise empty the list little by little.
    func testANewNameStaysUnderTheFilterUntilItsWordsChange() async throws {
        for name in ["IMG 1.txt", "IMG 2.txt", "IMG 3.txt"] { try file("left/\(name)") }
        await reload()
        filter("IMG")
        select("IMG 1.txt")
        browser.beginRename()
        for (name, next) in [("sea.txt", "IMG 2.txt"), ("sky.txt", "IMG 3.txt")] {
            editor?.string = name
            editor?.didChangeText()
            editor?.doCommand(by: #selector(NSResponder.insertTab(_:)))
            await look { self.editor?.string == next }
        }
        editor?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        await look { self.pane.rows.map(\.name) == ["IMG 3.txt", "sea.txt", "sky.txt"] }
        filter("IMG ")
        XCTAssertEqual(pane.rows.map(\.name), ["IMG 3.txt"])
    }

    func testGoingBackToAFilterGivesTheListTheKeyboard() async throws {
        filter("b")
        await open(left.appendingPathComponent("x"))
        pane.showSearch()
        XCTAssertNotNil(pane.searchField.currentEditor())
        await loaded(pane, until: { self.pane.session.url == self.left }, after: { self.browser.goBack() })
        XCTAssertEqual(pane.lens.filterQuery, "b")
        XCTAssertTrue(browser.window?.firstResponder === pane.table)
    }

    // MARK: Typing ahead

    func testAFilterTypedOnTheWayIsForTheNextFolder() async throws {
        try file("left/x/two.log")
        let folder = left.appendingPathComponent("x")
        await open(folder, until: { self.pane.rows.map(\.name) == ["one.log"] }, whileLoading: { self.filter("one") })
        XCTAssertEqual(pane.lens.filterQuery, "one")
        XCTAssertNotNil(pane.filterField.currentEditor(), "and typing goes on")
        XCTAssertTrue(pane.clearLens())
        XCTAssertEqual(pane.rows.count, 2)
        await open(left)
        XCTAssertEqual(pane.lens, .all, "it was only meant for that one")
    }

    func testASearchTypedOnTheWayIsForTheNextFolder() async throws {
        try file("left/x/y/a.txt")
        let folder = left.appendingPathComponent("x")
        await open(folder, until: { self.isDone && self.pane.rows.map(\.url.path) == [folder.path + "/y/a.txt"] }, whileLoading: {
            self.pane.showSearch()
            self.pane.searchField.stringValue = "a.txt"
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: self.pane.searchField)
        })
        XCTAssertNotNil(pane.searchField.currentEditor())
        await loaded(pane, until: { self.pane.session.url == self.left }, after: { self.browser.goBack() })
        XCTAssertEqual(pane.lens, .all, "nothing was searched there")
    }

    /// The words in the field are those of the folder that is left, and nobody typed them for the next one.
    func testWordsFromBeforeAreNotForTheNextFolder() async throws {
        filter("b")
        let folder = left.appendingPathComponent("x")
        await open(folder, until: { self.pane.rows.count == 1 }, whileLoading: { self.browser.find() })
        XCTAssertEqual(pane.lens.filterQuery, "")
        XCTAssertNotNil(pane.filterField.currentEditor(), "one can go on and type")
        await loaded(pane, until: { self.pane.session.url == self.left }, after: { self.browser.goBack() })
        XCTAssertEqual(pane.lens.filterQuery, "b")
    }

    /// It makes no difference whether the other place has to be found itself, like the Trash.
    func testWordsForAPlaceThatWasGivenUpAreForgotten() async throws {
        select("a.txt")
        for goElsewhere in [{ self.pane.navigate(to: self.right) }, { self.pane.setOut()({ self.pane.navigate(to: self.right) }) }] {
            await open(right, until: { true }, whileLoading: {
                self.pane.navigate(to: self.left.appendingPathComponent("x"))
                self.filter("one")
                goElsewhere()
            })
            XCTAssertEqual(pane.lens, .all)
            await loaded(pane, until: { self.pane.session.url == self.left }, after: { self.browser.goBack() })
            XCTAssertEqual(pane.lens, .all, "nor were they meant for the folder that was left")
            XCTAssertEqual(picked, ["a.txt"])
        }
    }

    /// The disk of the first folder may wake up before that of the second.
    func testWordsAreForThePlaceAskedForLastWhicheverComesFirst() async throws {
        filter("a")
        let one = left.appendingPathComponent("x")
        var arrive: ((() -> Void) -> Void)?
        await open(one, until: { true }, whileLoading: {
            arrive = self.pane.setOut()
            self.filter("d")
        })
        XCTAssertEqual(pane.lens.filterQuery, "d", "typing goes on")
        await loaded(pane, until: { self.pane.session.url == self.right }, after: { arrive? { self.pane.navigate(to: self.right) } })
        XCTAssertEqual(pane.lens.filterQuery, "d")
        await loaded(pane, until: { self.pane.session.url.path == one.path }, after: { self.browser.goBack() })
        XCTAssertEqual(pane.lens, .all)
        await loaded(pane, until: { self.pane.session.url == self.left }, after: { self.browser.goBack() })
        XCTAssertEqual(pane.lens.filterQuery, "a")
    }

    /// The server gets none of them: it can take a minute.
    func testWordsReachTheirFolderWhenAServerIsAskedForMeanwhile() async throws {
        await open(left.appendingPathComponent("x"), until: { true }, whileLoading: {
            self.filter("one")
            _ = self.pane.setOut(isLong: true)
        })
        XCTAssertEqual(pane.lens.filterQuery, "one")
    }

    func testAnotherScopeKeepsTheWordsOnTheWay() async throws {
        filter("one")
        await open(left.appendingPathComponent("x"), until: { self.isDone && self.pane.rows.map(\.name) == ["one.log"] }, whileLoading: {
            self.pane.scope.selectedSegment = 1
            self.pane.switchScope()
        })
        XCTAssertEqual(pane.lens.words, "one")
    }

    func testAFilterThatLedToAFolderComesBackWhateverSomeoneWasWaitingFor() async throws {
        let one = left.appendingPathComponent("x")
        let arrive = pane.setOut()
        filter("x")
        select("x")
        await loaded(pane, until: { self.pane.session.url.path == one.path }, after: { self.browser.openSelection() })
        arrive { XCTFail("someone has gone elsewhere") }
        await loaded(pane, until: { self.pane.session.url == self.left }, after: { self.browser.goBack() })
        XCTAssertEqual(pane.lens.filterQuery, "x")
        XCTAssertEqual(picked, ["x"])
    }

    func testTheReasonStaysWhenAPaneReturnsToItsSearch() async throws {
        await search("txt", finds: 3)
        pane.navigate(to: left.appendingPathComponent("gone"))
        browser.find()
        await look { !self.pane.session.isNavigating }
        XCTAssertTrue(pane.isSearching)
        XCTAssertTrue(pane.summary().0.contains("/gone: "), pane.summary().0)
        await look { self.pane.rows.count == 3 }
        select("a.txt")
        XCTAssertFalse(pane.summary().0.contains("/gone: "), "someone who goes on has read it")
    }

    func testTheFolderThatIsLeftKeepsItsOwnWordsWhateverIsTypedOnTheWay() async throws {
        filter("b")
        select("b.txt")
        let (one, gone) = (left.appendingPathComponent("x"), left.appendingPathComponent("gone"))
        pane.navigate(to: one)
        filter("one")
        pane.navigate(to: gone)
        await look { !self.pane.isOnTheWay }
        XCTAssertEqual(pane.lens.filterQuery, "b", "nobody typed the other word for a folder that is not there")
        XCTAssertEqual(picked, ["b.txt"])
        await open(right, until: { true }, whileLoading: {
            self.filter("d")
            self.pane.navigate(to: one)
            self.filter("one")
            self.pane.navigate(to: self.right)
            self.filter("e")
        })
        XCTAssertEqual(pane.lens.filterQuery, "e")
        await loaded(pane, until: { self.pane.session.url == self.left }, after: { self.browser.goBack() })
        XCTAssertEqual(pane.lens.filterQuery, "b")
        XCTAssertEqual(picked, ["b.txt"])
    }

    func testAFilterTypedOnTheWayFromASearchToItsFolderStays() async throws {
        await search("log", finds: 1)
        await open(left, until: { self.pane.rows.map(\.name) == ["b.txt"] }, whileLoading: { self.filter("b") })
        XCTAssertEqual(pane.lens.filterQuery, "b")
        XCTAssertNotNil(pane.filterField.currentEditor())
    }

    func testWhenThereIsNoNextFolderTheWordsAreForThisOne() async throws {
        let gone = left.appendingPathComponent("gone")
        for (typed, words) in [("", "b"), ("c", "c")] {
            filter("b")
            pane.navigate(to: gone)
            browser.find()
            XCTAssertEqual(pane.lens.filterQuery, "")
            if !typed.isEmpty { filter(typed) }
            await look { !self.pane.session.isNavigating }
            XCTAssertEqual(pane.lens.filterQuery, words)
            XCTAssertEqual(pane.rows.map(\.name), ["\(words).txt"])
            await open(left.appendingPathComponent("x"))
            XCTAssertEqual(pane.lens, .all)
            await loaded(pane, until: { self.pane.session.url == self.left }, after: { self.browser.goBack() })
            XCTAssertEqual(pane.lens.filterQuery, words)
        }
    }

    private func open(_ folder: URL, until done: @escaping () -> Bool, whileLoading act: @escaping () -> Void) async {
        await loaded(pane, until: { self.pane.session.url.path == folder.path && done() }, after: {
            self.pane.navigate(to: folder)
            XCTAssertTrue(self.pane.session.isNavigating)
            act()
        })
    }

    // MARK: Results

    func testAnItemNoSearchFoundIsNotSelectedMuchLater() async throws {
        pane.selectAfterReload([left.appendingPathComponent("late.txt")])
        await search("txt", finds: 3)
        XCTAssertNil(pane.pendingReveal)
    }

    func testSearchingAgainFromThePreviewKeepsEverythingSelected() async throws {
        await search("txt", finds: 3)
        select("a.txt", "b.txt")
        pane.offer(to: nil)
        await loaded(pane, until: { self.isDone && self.pane.searchJob == nil }, after: {
            _ = self.pane.aboutItemOnScreen(of: nil) { self.browser.refresh(); return true }
        })
        XCTAssertEqual(picked, ["a.txt", "b.txt"])
    }

    func testAMovedResultStaysSelectedWhileTheMouseIsDown() async throws {
        await search("txt", finds: 3)
        select("b.txt")
        let renamed = pane.session.ops.rename(pane.rows[1].url, to: "b2.txt", job: FileJob(), resolve: { _, _ in .skip })
        pane.isPressed = true
        pane.updateResults(after: renamed)
        await look { if case .search(_, .found(let entries, _)) = self.pane.lens { entries.contains { $0.name == "b2.txt" } } else { false } }
        XCTAssertEqual(pane.rows.map(\.name), ["a.txt", "b.txt", "c.txt"])
        pane.isPressed = false
        pane.catchUp()
        await look { self.pane.rows.contains { $0.name == "b2.txt" } }
        XCTAssertEqual(picked, ["b2.txt"])
    }

    func testWhatWasCopiedStaysAmongResultsThatStillCome() throws {
        let (entries, job, ops) = (pane.rows.filter { !$0.isDirectory }, FileJob(), pane.session.ops)
        pane.setLens(.search(.subfolders("txt"), .running(entries)))
        pane.searchJob = job
        let copied = ops.transfer([entries[0].url], to: right, move: false, job: FileJob(), resolve: { _, _ in .skip })
        XCTAssertNotNil(copied.first?.destination)
        pane.updateResults(after: copied)
        XCTAssertEqual(pane.rows.map(\.name), ["a.txt", "b.txt", "c.txt"])
        pane.updateResults(after: ops.transfer([entries[1].url], to: right, move: true, job: FileJob(), resolve: { _, _ in .skip }))
        XCTAssertEqual(pane.rows.map(\.name), ["a.txt", "c.txt"])
        select("a.txt")
        pane.updateResults(after: ops.rename(entries[0].url, to: "a2.txt", job: FileJob(), resolve: { _, _ in .skip }))
        XCTAssertEqual(pane.rows.map(\.name), ["c.txt"])
        XCTAssertEqual(picked, [], "it is not gone, so the next one does not take over")
        pane.setLens(.all)
    }

    func testResultsCatchUpAfterTheLastEdit() async throws {
        try file("left/y/two.log")
        await reload()
        await search("log", finds: 2)
        select("one.log")
        browser.beginRename()
        await settle {
            self.editor?.string = "one2.log"
            self.editor?.didChangeText()
            self.editor?.doCommand(by: #selector(NSResponder.insertTab(_:)))
        }
        await look { if case .search(_, .found(let entries, _)) = self.pane.lens { entries.contains { $0.name == "one2.log" } } else { false } }
        editor?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        await look { self.pane.rows.map(\.name) == ["one2.log", "two.log"] }
        XCTAssertFalse(pane.isRenaming)
    }

    func testTwoOperationsInARowBothReachTheResults() async throws {
        await search("txt", finds: 3)
        let (ops, urls) = (pane.session.ops, pane.rows.map(\.url))
        let (first, second) = (ops.trash([urls[0]]), ops.trash([urls[1]]))
        await loaded(pane, until: { self.pane.rows.map(\.name) == ["c.txt"] }, after: {
            self.pane.updateResults(after: first)
            self.pane.updateResults(after: second)
        })
        XCTAssertEqual(pane.rows.count, 1)
    }

    func testAChoiceMadeWhileResultsCatchUpCounts() async throws {
        await search("txt", finds: 3)
        select("a.txt")
        let renamed = pane.session.ops.rename(pane.rows[0].url, to: "a2.txt", job: FileJob(), resolve: { _, _ in .skip })
        await loaded(pane, until: { self.pane.rows.contains { $0.name == "a2.txt" } }, after: {
            self.pane.updateResults(after: renamed)
            self.pane.pick(2)
        })
        XCTAssertEqual(picked, ["c.txt"])
    }

    func testTheNextResultIsReadyAfterOneWasThrownAway() async throws {
        await search("txt", finds: 3)
        select("b.txt")
        await settle { self.browser.trash() }
        await loaded(pane, until: { self.pane.rows.count == 2 })
        XCTAssertEqual(picked, ["c.txt"])
    }

    func testAnOrderChosenWhileASearchRunsCounts() async throws {
        for (name, size) in [("a", 1), ("b", 2), ("c", 3)] { try file("left/\(name).txt", String(repeating: "x", count: size)) }
        await reload()
        await loaded(pane, until: { self.isDone && self.pane.rows.first?.name == "c.txt" }, after: {
            self.pane.runSearch(.subfolders("txt"), restoring: nil)
            self.browser.sortBySize()
        })
        XCTAssertEqual(pane.rows.map(\.name), ["c.txt", "b.txt", "a.txt"])
    }

    func testTheMenuKnowsTheOrderOfPlacesToo() async throws {
        await search("txt", finds: 3)
        pane.table.sortDescriptors = [NSSortDescriptor(key: FileTableView.location, ascending: true)]
        browser.sortDescending()
        XCTAssertTrue(pane.sortsByFolder)
        XCTAssertFalse(pane.isAscending)
        browser.sortByName()
        XCTAssertFalse(pane.sortsByFolder)
        XCTAssertTrue(pane.session.sort.ascending, "a new order starts at its beginning")
    }

    func testWhatAResultIsAboutIsSelectedInItsFolder() async throws {
        await search("log", finds: 1)
        select("one.log")
        await loaded(pane, until: { self.pane.session.url.lastPathComponent == "x" }, after: {
            self.browser.revealOriginal()
            // More results come in on the way there.
            self.pane.showRows(selecting: Set(self.pane.selectedURLs), scroll: .keep)
        })
        XCTAssertEqual(picked, ["one.log"])
    }
}
