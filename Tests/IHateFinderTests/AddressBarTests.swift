import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// Typing or pasting a place to go.
@MainActor
final class AddressBarTests: BrowserTestCase {
    override var initialFiles: [String] { ["left/box/a.txt", "left/b.txt"] }
    private var pane: FilePaneController { browser.left }
    private var box: URL { left.appendingPathComponent("box", isDirectory: true) }

    override func setUp() async throws {
        try await super.setUp()
        browser.showWindow(nil)
        await drainMainQueue()
    }

    private func go(_ text: String) {
        pane.focusPath(text)
        _ = pane.addressCommand(#selector(NSResponder.insertNewline(_:)))
    }

    func testAFileIsSelectedInItsFolder() async throws {
        await loaded(pane, until: { self.pane.selection.map(\.name) == ["a.txt"] }, after: { self.go("\"\(self.box.path)/a.txt\"\n") })
        XCTAssertEqual(pane.session.url.path, box.path)
        XCTAssertTrue(browser.window?.firstResponder === pane.table)
    }

    func testAFileIsFoundInWhateverLettersItIsTyped() async throws {
        let isSensitive = try left.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames
        try XCTSkipIf(isSensitive == true, "these are other names on this disk")
        await loaded(pane, until: { self.pane.selection.map(\.name) == ["a.txt"] }, after: { self.go("\(self.left.path)/BOX/A.TXT") })
        XCTAssertEqual(pane.session.url.path, box.path)
        XCTAssertFalse(pane.session.includeHidden, "nothing hidden was asked for")
    }

    /// The disk may answer the first question last.
    func testOnlyTheLastPlaceEnteredCounts() async throws {
        await loaded(pane, until: { self.pane.selection.map(\.name) == ["b.txt"] }, after: {
            self.go("\(self.box.path)/a.txt")
            self.go("\(self.left.path)/b.txt")
        })
        XCTAssertEqual(pane.session.url, left)
        XCTAssertFalse(pane.session.canGoBack)
    }

    /// By the end of this the disk has answered whatever was asked before.
    private func waitForAnswers() async {
        for _ in 0..<20 {
            await withCheckedContinuation { answered in background({ [box] in FileOps().isFolder(box) }, then: { _ in answered.resume() }) }
        }
    }

    func testEscapeCallsOffAPlaceThatHasNotAnsweredYet() async throws {
        go(box.path)
        XCTAssertTrue(pane.addressCommand(#selector(NSResponder.cancelOperation(_:))))
        await waitForAnswers()
        XCTAssertFalse(pane.session.isNavigating)
        XCTAssertEqual(pane.session.url, left)
    }

    func testTypingAnotherAddressCallsOffTheFirst() async throws {
        let ways: [() -> Void] = [{ NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: self.pane.pathField) },
                                  { self.pane.setCandidates([self.right]); _ = self.pane.acceptCompletion() }, { self.browser.connectToServer() }]
        for type in ways {
            go(box.path)
            pane.pathField.stringValue = "/half"
            type()
            let text = pane.pathField.stringValue
            await waitForAnswers()
            XCTAssertEqual(pane.session.url, left)
            XCTAssertFalse(pane.session.isNavigating)
            XCTAssertNotNil(pane.pathField.currentEditor())
            XCTAssertEqual(pane.pathField.stringValue, text)
        }
    }

    /// Nothing has happened yet on the screen, but to someone who goes on typing they are in the other folder already.
    func testAFilterTypedWhileAPlaceIsLookedUpIsForThatPlace() async throws {
        go(box.path)
        browser.find()
        pane.filterField.stringValue = "a"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: pane.filterField)
        await loaded(pane, until: { self.pane.session.url.path == self.box.path })
        XCTAssertEqual(pane.lens.filterQuery, "a")
        XCTAssertEqual(pane.rows.map(\.name), ["a.txt"])
        XCTAssertNotNil(pane.filterField.currentEditor(), "typing goes on")
        await loaded(pane, until: { self.pane.session.url == self.left }, after: { self.browser.goBack() })
        XCTAssertEqual(pane.lens, .all)
    }

    func testWordsTypedOnTheWayToWhereSomeoneIsStay() async throws {
        for (typed, words) in [("", "b"), ("a", "a")] {
            browser.find()
            pane.filterField.stringValue = "b"
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: pane.filterField)
            go(left.path)
            browser.find()
            XCTAssertEqual(pane.filterField.stringValue, "")
            pane.filterField.stringValue = typed
            if !typed.isEmpty { NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: pane.filterField) }
            await look { !self.pane.isOnTheWay }
            XCTAssertEqual(pane.lens.filterQuery, words)
            XCTAssertTrue(pane.clearLens())
        }
    }

    func testAnAddressThatLeadsNowhereDoesNotInterruptTyping() async throws {
        go("/no/such/place")
        browser.find()
        browser.shared.lastKey = .greatestFiniteMagnitude
        await look { !self.pane.isOnTheWay }
        XCTAssertFalse(dismissAlert())
        browser.shared.lastKey = 0
        await look { self.browser.window?.attachedSheet != nil }
        XCTAssertTrue(dismissAlert())
        XCTAssertNotNil(pane.filterField.currentEditor())
    }

    func testALateAnswerLeavesTheKeyboardWhereItIs() async throws {
        go(box.path)
        select("b.txt")
        browser.beginRename()
        await look { self.pane.session.url.path == self.box.path }
        XCTAssertTrue(pane.isRenaming)
        await drainMainQueue()
        XCTAssertTrue(pane.isRenaming)
        (browser.window?.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        await loaded(pane, until: { self.pane.rows.map(\.name) == ["a.txt"] })
    }

    func testAPlaceThatIsNotThereIsExplainedWhereItWasTyped() async throws {
        let shown = expectation(forNotification: NSPopover.didShowNotification, object: nil)
        go("/no/such/place")
        await fulfillment(of: [shown], timeout: 5)
        XCTAssertEqual(pane.hint.text?.contains("찾을 수 없습니다"), true)
        XCTAssertEqual(pane.pathField.stringValue, "/no/such/place")
        XCTAssertNotNil(pane.pathField.currentEditor(), "it can be put right")
        XCTAssertEqual(pane.session.url, left)
        pane.hint.close()
    }

    func testTheWordForATerminalOpensOne() async throws {
        let launched = expectation(description: "terminal")
        browser.launch = { [left] in
            XCTAssertEqual($0, left.map { .terminal($0) })
            launched.fulfill()
        }
        go("cmd")
        await fulfillment(of: [launched], timeout: 5)
    }

    func testAServerIsConnectedAndRemembered() async throws {
        var asked: [String] = []
        browser.mount = { [right] url, done in
            asked.append(url.absoluteString)
            right.map { done(.success($0)) }
        }
        await loaded(pane, until: { self.pane.session.url == self.right }, after: { self.go("smb://me:secret@nas/share") })
        XCTAssertEqual(asked, ["smb://me:secret@nas/share"])
        XCTAssertEqual(browser.shared.settings.current.recentServers, ["smb://me@nas/share"], "a password belongs in the keychain")
        browser.connectToServer()
        XCTAssertEqual(pane.pathField.stringValue, "smb://me@nas/share")
    }

    /// Enters the address of a server that takes its time. What this returns is its answer.
    private func connect() async throws -> @MainActor @Sendable (Result<URL, Problem>) -> Void {
        var answer: (@MainActor @Sendable (Result<URL, Problem>) -> Void)?
        browser.mount = { _, done in answer = done }
        go("smb://nas/share")
        await look { answer != nil }
        XCTAssertTrue(browser.footer.stringValue.contains("연결하는 중"))
        return try XCTUnwrap(answer)
    }

    /// Someone may take long to find their password, or change their mind.
    func testAServerThatConnectsLateLeavesPeopleWhereTheyAre() async throws {
        let answer = try await connect()
        await open(box)
        answer(.success(right))
        XCTAssertFalse(pane.session.isNavigating)
        XCTAssertEqual(pane.session.url.path, box.path)
        XCTAssertEqual(browser.shared.settings.current.recentServers, ["smb://nas/share"])
    }

    /// The cut may be for the server that was meant instead.
    func testEscapeInTheListCallsOffAServerBeforeACut() async throws {
        select("b.txt")
        browser.cut(nil)
        let answer = try await connect()
        try press(53)
        XCTAssertFalse(browser.footer.stringValue.contains("연결하는 중"))
        answer(.success(right))
        XCTAssertFalse(pane.session.isNavigating)
        XCTAssertTrue(browser.clipboard.isCut(left.appendingPathComponent("b.txt")))
        try press(53)
        XCTAssertFalse(browser.clipboard.isCut(left.appendingPathComponent("b.txt")))
    }

    /// Until then what is typed is about the folder on screen.
    func testWhoWaitsForAServerGoesOnWithTheFolderOnScreen() async throws {
        let answer = try await connect()
        browser.find()
        pane.filterField.stringValue = "b"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: pane.filterField)
        for scope in [1, 0] {
            pane.scope.selectedSegment = scope
            pane.switchScope()
            XCTAssertEqual(pane.lens.words, "b", "another scope keeps the words")
        }
        await loaded(pane, until: { self.pane.session.url == self.right }, after: { answer(.success(self.right)) })
        XCTAssertEqual(pane.lens, .all)
        await loaded(pane, until: { self.pane.session.url == self.left }, after: { self.browser.goBack() })
        XCTAssertEqual(pane.lens.filterQuery, "b")
    }

    func testOpeningALinkToAFileIsNoReasonNotToGoToAServer() async throws {
        try fm.createSymbolicLink(at: left.appendingPathComponent("link.txt"), withDestinationURL: left.appendingPathComponent("b.txt"))
        await reload()
        var launched = 0
        browser.launch = { _ in launched += 1 }
        let answer = try await connect()
        select("link.txt")
        browser.openSelection()
        await look { launched == 1 }
        await loaded(pane, until: { self.pane.session.url == self.right }, after: { answer(.success(self.right)) })
        XCTAssertEqual(pane.session.url, right)
    }

    func testServersFromBeforeAreOffered() {
        browser.shared.settings.change { $0.recentServers = ["smb://nas/film", "smb://nas/photo", "afp://old/share"] }
        browser.connectToServer()
        XCTAssertEqual(pane.pathField.stringValue, "smb://nas/film")
        XCTAssertEqual(pane.candidates.map(\.absoluteString), ["smb://nas/photo", "afp://old/share"], "all the others, before anything is typed")
        pane.pathField.stringValue = "SMB://nas/P"
        pane.updateCompletions()
        XCTAssertEqual(pane.candidates.map(\.absoluteString), ["smb://nas/photo"])
        XCTAssertTrue(pane.acceptCompletion())
        XCTAssertEqual(pane.pathField.stringValue, "smb://nas/photo")
    }

    func testAClickBesideTheFoldersOfTheBarBeginsAPath() async throws {
        let (window, button, bar) = (try XCTUnwrap(browser.window), browser.dualButton, pane.pathControl)
        window.contentView?.layoutSubtreeIfNeeded()
        let place = button.convert(button.bounds, to: nil)
        // The path of the test folder leaves nothing free.
        await open(URL(fileURLWithPath: "/", isDirectory: true))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(button.convert(button.bounds, to: nil), place, "the buttons do not move with the path")
        XCTAssertTrue(pane.pathField.isHidden)
        let free = NSPoint(x: bar.bounds.maxX - 3, y: bar.bounds.midY)
        try click(bar, at: free)
        XCTAssertFalse(pane.pathField.isHidden)
        XCTAssertNotNil(pane.pathField.currentEditor())
        XCTAssertEqual(pane.pathField.stringValue, "/")
        doubleClickSetting("None")
        try click(bar, at: free, count: 2)
        XCTAssertTrue(window.firstResponder === pane.table, "the second click makes it one for the title bar")
    }

    func testAServerThatRefusesSaysWhyAndCancellingSaysNothing() {
        browser.mount = { _, done in done(.failure(Problem("암호가 맞지 않습니다."))) }
        guard let server = URL(string: "smb://nas/share") else { return XCTFail("not an address") }
        browser.connect(to: server, in: pane)
        XCTAssertTrue(dismissAlert())
        browser.mount = { _, done in done(.failure(Problem(""))) }
        browser.connect(to: server, in: pane)
        XCTAssertFalse(dismissAlert())
        XCTAssertEqual(browser.shared.settings.current.recentServers, [])
        XCTAssertEqual(pane.session.url, left)
    }

    func testEscapeFirstClosesTheSuggestionsAndThenTheField() {
        let escape = #selector(NSResponder.cancelOperation(_:))
        pane.focusPath("something")
        pane.setCandidates([box])
        XCTAssertTrue(pane.addressCommand(escape))
        XCTAssertTrue(pane.candidates.isEmpty)
        XCTAssertEqual(pane.pathField.stringValue, "something")
        XCTAssertTrue(pane.addressCommand(escape))
        XCTAssertEqual(pane.pathField.stringValue, left.path)
        XCTAssertTrue(browser.window?.firstResponder === pane.table)
    }

    func testFoldersOfTheBarLeadToTheirParents() async throws {
        await open(box)
        await loaded(pane, until: { self.pane.selection.map(\.name) == ["box"] }, after: { self.pane.navigatePathComponent(to: self.left) })
        XCTAssertEqual(pane.session.url, left)
    }
}
