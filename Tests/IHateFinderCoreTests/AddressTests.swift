import XCTest
@testable import IHateFinderCore

/// What the address bar understands and suggests.
final class AddressTests: TempTestCase {
    private func address(_ text: String) throws -> Address { try Address(text, base: root) }

    func testPathsWorkTheWayPeopleHaveThemAtHand() throws {
        let place = try folder("My Folder")
        let expected = Address.folder(place.standardizedFileURL)
        let path = place.path
        for text in [path, "  \(path)\n", "\"\(path)\"", "'\(path)'", "“\(path)”", path.replacingOccurrences(of: " ", with: "\\ "),
                     "file://" + path.replacingOccurrences(of: " ", with: "%20"), "file://" + path, "My Folder", "My Folder/"] {
            XCTAssertEqual(try address(text), expected, text)
        }
    }

    func testAnythingButAFolderIsShownWhereItIs() throws {
        let item = try file("a/b.txt").standardizedFileURL
        XCTAssertEqual(try address(item.path), .item(item))
        XCTAssertEqual(try address("a/b.txt"), .item(item))
        XCTAssertEqual(try address("a\\b.txt"), .item(item), "as Windows writes it")
        let broken = root.appendingPathComponent("broken")
        try fm.createSymbolicLink(at: broken, withDestinationURL: root.appendingPathComponent("gone"))
        guard case .item = try address("broken") else { return XCTFail("a link that leads nowhere is still there") }
    }

    /// The list has it under the name on the disk, in the folder itself and not in a link to it.
    func testAnItemIsTheOneInTheListHoweverItsPathIsWritten() throws {
        let item = try file("Project/README.md").standardizedFileURL
        let (link, shortcut) = (root.appendingPathComponent("link"), root.appendingPathComponent("바로가기"))
        try fm.createSymbolicLink(at: link, withDestinationURL: item.deletingLastPathComponent())
        try fm.createSymbolicLink(at: shortcut, withDestinationURL: item)
        XCTAssertEqual(try address("link/README.md"), .item(item))
        XCTAssertEqual(try address("link"), .folder(item.deletingLastPathComponent()))
        guard case .item(let place) = try address("바로가기") else { return XCTFail("a link to a file is a file") }
        XCTAssertEqual(place.path, shortcut.path)
        let isSensitive = try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames
        try XCTSkipIf(isSensitive == true, "these are other names on this disk")
        for text in ["project/readme.MD", "LINK/readme.md"] { XCTAssertEqual(try address(text), .item(item), text) }
    }

    /// Foundation shortens `/private/tmp` to `/tmp`, which is a link.
    func testTheFoldersThatTheSystemKeepsBehindLinksAreFolders() throws {
        for path in ["/tmp", "/private/tmp", "/etc", "/var"] {
            let short = URL(fileURLWithPath: path.replacingOccurrences(of: "/private", with: ""))
            guard case .folder(let place) = try address(path) else { return XCTFail("\(path) is a folder") }
            XCTAssertEqual(place.path, short.path)
            let entry = try XCTUnwrap(try FileEntry(short, includeHidden: true))
            XCTAssertEqual([entry.followed.isDirectory, leadsToFolder(short)], [true, true], path)
            XCTAssertEqual(entry.followed.url.path, short.path)
        }
        XCTAssertTrue(FileOps.volumesMatch(root, URL(fileURLWithPath: "/tmp")))
        XCTAssertFalse(leadsToFolder(root.appendingPathComponent("nowhere")))
    }

    func testAPackageIsAFileUnlessASlashLeadsIntoIt() throws {
        let app = try folder("Tool.app/Contents").deletingLastPathComponent().standardizedFileURL
        XCTAssertEqual(try address(app.path), .item(app))
        XCTAssertEqual(try address("Tool.app/"), .folder(app))
        XCTAssertEqual(try address("Tool.app/Contents"), .folder(app.appendingPathComponent("Contents", isDirectory: true)))
        XCTAssertEqual(try Address(app.path, base: app), .folder(app), "Return without a change stays")
        XCTAssertEqual(try folderCompletions("To", base: root, includeHidden: false), [])
        XCTAssertEqual(try folderCompletions("Tool.app/", base: root, includeHidden: false).map(\.lastPathComponent), ["Contents"])
    }

    func testABackslashThatIsPartOfANameComesFirst() throws {
        let odd = try folder("a\\b")
        try folder("a/b")
        XCTAssertEqual(try address("a\\b"), .folder(odd.standardizedFileURL))
    }

    func testHomeHasSeveralNames() throws {
        let home = Address.folder(fm.homeDirectoryForCurrentUser.standardizedFileURL)
        for text in ["~", "$HOME", "${HOME}", "%USERPROFILE%"] { XCTAssertEqual(try address(text), home, text) }
    }

    func testServersAndTheTerminal() throws {
        XCTAssertEqual(try address("smb://nas/share"), .server(try XCTUnwrap(URL(string: "smb://nas/share"))))
        XCTAssertEqual(try address("\\\\nas\\share"), .server(try XCTUnwrap(URL(string: "smb://nas/share"))))
        guard case .server(let url) = try address("smb://nas/공유 폴더") else { return XCTFail("a name with a space") }
        XCTAssertEqual(url.path, "/공유 폴더")
        for text in ["cmd", "Terminal", "터미널"] { XCTAssertEqual(try address(text), .terminal, text) }
    }

    func testWhatLeadsNowhereIsExplained() {
        for (text, part) in [("", "입력"), ("  \n", "입력"), ("/no/such/place", "찾을 수 없습니다"), ("https://example.com", "주소가 아닙니다"), ("smb://", "주소가 아닙니다")] {
            XCTAssertThrowsError(try address(text), text) { XCTAssertTrue(Problem($0).message.contains(part), "\(text): \(Problem($0).message)") }
        }
    }

    func testSuggestionsFollowASyllableThatIsStillGrowing() throws {
        for name in ["한글 문서", "하늘", "사진", "Hanoi"] { try folder(name) }
        let suggested = { (text: String) in try folderCompletions(text, base: self.root, includeHidden: false).map(\.lastPathComponent) }
        XCTAssertEqual(try suggested("ㅎ"), ["하늘", "한글 문서"])
        XCTAssertEqual(try suggested("하"), ["하늘", "한글 문서"])
        XCTAssertEqual(try suggested("한"), ["하늘", "한글 문서"], "한 can become 하늘 with the next key")
        XCTAssertEqual(try suggested("한글"), ["한글 문서"])
        XCTAssertEqual(try suggested("han"), ["Hanoi"])
    }
}
