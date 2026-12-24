import Darwin
import XCTest
@testable import IHateFinderCore

final class SearchAndCopyTests: TempTestCase {
    private func found(_ query: String, hidden: Bool = false, in folder: URL? = nil) throws -> [String] {
        try search(folder ?? root, for: query, includeHidden: hidden, sort: Sort(), job: FileJob()).entries.map(\.name)
    }

    func testSearchFindsNamesInSubfoldersButNotInsideLinksOrPackages() throws {
        try file("a/report.txt")
        try file("a/deep/Report-2.md")
        try file("a/.hidden/report-secret")
        try file("App.app/Contents/report.plist")
        try fm.createSymbolicLink(at: root.appendingPathComponent("linked"), withDestinationURL: root.appendingPathComponent("a"))
        XCTAssertEqual(Set(try found("report")), ["report.txt", "Report-2.md"])
        XCTAssertEqual(Set(try found("report", hidden: true)), ["report-secret", "report.txt", "Report-2.md"])
    }

    func testSearchStartsInsideALinkedRootAndFailsOnAMissingRoot() throws {
        try file("a/x.txt")
        try fm.createSymbolicLink(at: root.appendingPathComponent("linked"), withDestinationURL: root.appendingPathComponent("a"))
        XCTAssertEqual(try found("x", in: root.appendingPathComponent("linked")), ["x.txt"])
        XCTAssertThrowsError(try found("x", in: root.appendingPathComponent("missing")))
    }

    func testSearchFindsAppsByTheNameTheyAreShownWith() throws {
        let apps = URL(fileURLWithPath: "/System/Applications", isDirectory: true)
        let app = try XCTUnwrap(try FileOps().list(apps, includeHidden: false).first { $0.title != $0.name && $0.title + ".app" != $0.name },
                                "the system has no other word for any of its apps")
        XCTAssertTrue(try found(app.title, in: apps).contains(app.name), "\(app.title) is \(app.name)")
    }

    func testSearchReportsUnreadableFoldersNextToResults() throws {
        try file("open/match.txt")
        let locked = try folder("locked")
        try file("locked/match-hidden.txt")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let result = try search(root, for: "match", includeHidden: false, sort: Sort(), job: FileJob())
        XCTAssertEqual(result.entries.map(\.name), ["match.txt"])
        XCTAssertEqual(result.issues.count, 1)
        XCTAssertTrue(result.issues[0].contains("/locked: "), result.issues[0])
    }

    func testCompletionListsMatchingSubfolders() throws {
        try folder("Documents")
        try folder("docs")
        try folder(".dotdir")
        try file("doc.txt")
        XCTAssertEqual(try folderCompletions("do", base: root, includeHidden: false).map(\.lastPathComponent), ["docs", "Documents"])
        XCTAssertEqual(try folderCompletions(root.path + "/", base: root, includeHidden: false).map(\.lastPathComponent), ["docs", "Documents"])
        XCTAssertEqual(try folderCompletions(".d", base: root, includeHidden: false).map(\.lastPathComponent), [".dotdir"])
        XCTAssertFalse(try folderCompletions("~/", base: root, includeHidden: false).isEmpty)
    }

    func testNativeCopyKeepsLinksAttributesAndUserDotUnderscoreFiles() throws {
        let source = try folder("source")
        let owner = try file("source/owner", "contents")
        XCTAssertEqual(setxattr(owner.path, "com.example.tag", "v", 1, 0, 0), 0)
        try file("source/._owner", "user data")
        try fm.createSymbolicLink(atPath: source.appendingPathComponent("link").path, withDestinationPath: "missing")
        for clone in [false, true] {
            let target = root.appendingPathComponent("copy-\(clone)")
            try nativeCopy(source, target, clone: clone, job: FileJob())
            XCTAssertEqual(text(target.appendingPathComponent("._owner")), "user data")
            XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: target.appendingPathComponent("link").path), "missing")
            XCTAssertEqual(getxattr(target.appendingPathComponent("owner").path, "com.example.tag", nil, 0, 0, 0), 1)
        }
    }

    func testNativeCopyChecksCancellationFirst() throws {
        let job = FileJob()
        job.cancel()
        XCTAssertThrowsError(try nativeCopy(try file("a"), root.appendingPathComponent("b"), clone: true, job: job))
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("b").path))
    }

    func testAppleDoubleHeaderRecognition() {
        var header = [UInt8](repeating: 0, count: 50)
        let words: [(Int, UInt32)] = [(0, 0x0005_1607), (4, 0x0002_0000), (26, 9), (30, 50), (34, 32)]
        for (offset, value) in words {
            withUnsafeBytes(of: value.bigEndian) { header.replaceSubrange(offset..<offset + 4, with: $0) }
        }
        header[25] = 1
        XCTAssertTrue(isAppleDoubleHeader(header, size: 82))
        XCTAssertFalse(isAppleDoubleHeader(header, size: 81), "FinderInfo must fit in the file")
        header[25] = 2
        XCTAssertFalse(isAppleDoubleHeader(header, size: 82), "a second entry must be a resource fork")
        header[0] = 0
        XCTAssertFalse(isAppleDoubleHeader(header, size: 82))
    }
}
