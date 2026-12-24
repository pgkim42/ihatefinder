import XCTest
@testable import IHateFinderCore

final class ModelTests: XCTestCase {
    private func entry(_ name: String, folder: Bool = false, size: Int64 = 0, kind: String = "파일", modified: Double = 0) -> FileEntry {
        FileEntry(url: URL(fileURLWithPath: "/x/\(name)"), name: name, isDirectory: folder, size: size,
                  modified: Date(timeIntervalSince1970: modified), kind: kind)
    }

    func testNameSortPutsFoldersFirstInBothDirectionsWithNaturalOrder() {
        let entries = [entry("b10"), entry("Zeta", folder: true), entry("b2"), entry("alpha", folder: true)]
        XCTAssertEqual(entries.sorted(by: Sort()).map(\.name), ["alpha", "Zeta", "b2", "b10"])
        XCTAssertEqual(entries.sorted(by: Sort(.name, ascending: false)).map(\.name), ["Zeta", "alpha", "b10", "b2"])
    }

    func testOtherColumnsBreakTiesByName() {
        let entries = [entry("b", size: 5, kind: "B", modified: 1), entry("a", size: 5, kind: "B", modified: 1), entry("c", size: 1, kind: "A", modified: 2)]
        XCTAssertEqual(entries.sorted(by: Sort(.size)).map(\.name), ["c", "a", "b"])
        XCTAssertEqual(entries.sorted(by: Sort(.size, ascending: false)).map(\.name), ["a", "b", "c"], "names are read from the beginning all the same")
        XCTAssertEqual(entries.sorted(by: Sort(.kind)).map(\.name), ["c", "a", "b"])
        XCTAssertEqual(entries.sorted(by: Sort(.modified, ascending: false)).map(\.name), ["c", "a", "b"])
    }

    func testFoldersGoByWhatTheyAddUpToWhereThatIsKnown() {
        let folder = { (name: String) in FileEntry(url: URL(fileURLWithPath: "/x/\(name)", isDirectory: true), name: name, isDirectory: true) }
        let entries = [folder("a"), folder("b"), folder("c"), entry("d", size: 5)]
        let sums = [entries[1].url: Int64(9), entries[2].url: Int64(2)]
        XCTAssertEqual(entries.sorted(by: Sort(.size, ascending: false), sums: sums).map(\.name), ["b", "c", "a", "d"])
        XCTAssertEqual(entries.sorted(by: Sort(.size, ascending: false, foldersFirst: false), sums: sums).map(\.name), ["b", "d", "c", "a"])
        XCTAssertEqual(entries.sorted(by: Sort(.size, ascending: false)).map(\.name), ["a", "b", "c", "d"])
    }

    func testFilterIgnoresCaseAccentsAndSurroundingSpace() {
        let entries = [entry("Résumé.txt"), entry("notes.md"), entry("RESUME-old")]
        XCTAssertEqual(entries.filtered("  resume ").map(\.name), ["Résumé.txt", "RESUME-old"])
        XCTAssertEqual(entries.filtered("   ").count, 3)
    }

    func testRenameSelectsTheStemOfFilesOnly() {
        let cases: [(String, Bool, Int)] = [("report.final.pdf", false, 12), ("a.txt", false, 1), (".bashrc", false, 7),
                                            (".config.json", false, 7), ("Makefile", false, 8), ("photos.2024", true, 11),
                                            ("trailing.", false, 9), ("한글 문서.hwp", false, 5)]
        for (name, folder, length) in cases {
            XCTAssertEqual(entry(name, folder: folder).renameRange, NSRange(location: 0, length: length), name)
        }
    }

    func testOpenPlanEntersOneFolderAndOpensEverythingElse() {
        let url = { (name: String) in URL(fileURLWithPath: "/x/\(name)") }
        XCTAssertNil(OpenPlan([]))
        XCTAssertEqual(OpenPlan([entry("d", folder: true)]), .enter(url("d")))
        XCTAssertEqual(OpenPlan([entry("d", folder: true), entry("f")]), .open([url("f")], folders: [url("d")], confirm: false))
        XCTAssertEqual(OpenPlan([entry("a", folder: true), entry("b", folder: true)]), .open([], folders: [url("a"), url("b")], confirm: false))
        for (count, folder, asks) in [(20, false, false), (21, false, true), (10, true, false), (11, true, true)] {
            guard case .open(_, _, asks) = OpenPlan((1...count).map { entry("i\($0)", folder: folder) }) else { return XCTFail("\(count) \(folder)") }
        }
    }

    func testResultsCanBeSortedByTheirFolder() {
        let item = { (path: String) in
            FileEntry(url: URL(fileURLWithPath: path), name: (path as NSString).lastPathComponent, isDirectory: false)
        }
        let entries = [item("/x/10/a"), item("/x/2/c"), item("/x/2/b"), item("/w/z")]
        XCTAssertEqual(entries.sortedByFolder(ascending: true).map(\.url.path), ["/w/z", "/x/2/b", "/x/2/c", "/x/10/a"])
        XCTAssertEqual(entries.sortedByFolder(ascending: false).map(\.url.path), ["/x/10/a", "/x/2/b", "/x/2/c", "/w/z"])
    }

    func testAnAppIsShownByTheNameTheSystemGivesIt() throws {
        let calculator = try XCTUnwrap(FileEntry(URL(fileURLWithPath: "/System/Applications/Calculator.app"), includeHidden: false))
        XCTAssertEqual(calculator.name, "Calculator.app")
        XCTAssertTrue(calculator.isPackage)
        XCTAssertFalse(calculator.isDirectory)
        XCTAssertFalse(calculator.title.hasSuffix(".app"), "the end of its name says nothing: \(calculator.title)")
        XCTAssertEqual([calculator].filtered(calculator.title).count, 1)
        XCTAssertEqual([calculator].filtered("calculator").count, 1, "its real name is found as well")
    }

    func testSpeedIsMeasuredOverTheLastSeconds() {
        var pace = Pace()
        pace.add(0, at: 0)
        XCTAssertNil(pace.seconds(for: 100))
        pace.add(50, at: 0.5)
        XCTAssertNil(pace.perSecond, "too early to tell")
        for second in 1...10 { pace.add(Int64(second * 100), at: Double(second)) }
        XCTAssertEqual(pace.perSecond, 100)
        XCTAssertEqual(pace.seconds(for: 1_000), 10)
        for second in 11...20 { pace.add(1_000, at: Double(second)) }
        XCTAssertNil(pace.perSecond, "nothing has moved for a while")
        for second in 21...30 { pace.add(Int64(1_000 + (second - 20) * 10), at: Double(second)) }
        XCTAssertEqual(pace.perSecond, 10, "what was fast at the beginning no longer counts")
    }

    func testTheRestOfTheTimeIsRounded() {
        let cases: [(Double, String)] = [(1, "곧 끝남"), (6, "약 10초 남음"), (41, "약 45초 남음"), (58, "약 1분 남음"), (150, "약 3분 남음"),
                                         (3_580, "약 1시간 남음"), (5_400, "약 1시간 30분 남음")]
        for (seconds, text) in cases { XCTAssertEqual(timeLeftText(seconds), text) }
    }

    func testSmallSizesAreGivenOnce() {
        XCTAssertFalse(sizeText(999).contains("("))
        XCTAssertTrue(sizeText(1_234_567).hasSuffix("(\(1_234_567.formatted())바이트)"))
    }

    func testPermissionText() {
        XCTAssertEqual(permissionText(0o755), "rwxr-xr-x (755)")
        XCTAssertEqual(permissionText(0o100_640), "rw-r----- (640)")
    }

    func testReportListsOnlyItemsWorthShowing() {
        let url = URL(fileURLWithPath: "/a")
        XCTAssertNil(report([.done(url, to: url, undo: [])]))
        let problem = Problem("broken", keep: [URL(fileURLWithPath: "/kept")])
        let result = report([.done(url, to: url, undo: []), .failed(url, problem), .unprocessed(url), .unprocessed(url)])
        XCTAssertEqual(result?.summary, "완료 1 · 실패 1 · 미처리 2")
        XCTAssertEqual(result?.details.components(separatedBy: "\n\n").first, "[실패] /a\nbroken\n/kept")
    }

    func testInfoRowsDescribeAFolderAndAFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("info-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.txt")
        try Data("hello".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        let folderRows = Dictionary(uniqueKeysWithValues: infoRows(folder))
        XCTAssertEqual(folderRows["항목 수"], "1개")
        XCTAssertNil(folderRows["크기"])
        let fileRows = Dictionary(uniqueKeysWithValues: infoRows(file))
        XCTAssertEqual(fileRows["권한"], "rw-r----- (640)")
        XCTAssertEqual(fileRows["크기"], sizeText(5))
        XCTAssertNil(fileRows["전체 공간"])
        XCTAssertTrue(Set(["전체 공간", "사용 가능", "형식"]).isSubset(of: infoRows(URL(fileURLWithPath: "/")).map(\.0)), "a disk says what fits")
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertEqual(infoRows(link).first { $0.0 == "원본" }?.1.hasSuffix("/a.txt"), true)
        XCTAssertEqual(infoRows(folder.appendingPathComponent("missing")).last?.1, "정보를 읽지 못했습니다.")
    }

    func testJobThrottlesByteSamplesButKeepsMilestones() {
        let samples = Samples()
        let job = FileJob(interval: .infinity) { samples.append($0) }
        let file = URL(fileURLWithPath: "/f")
        job.start(file, item: 0, of: 2)
        for bytes in stride(from: Int64(0), through: 100, by: 10) { job.phase(.copying(bytes, of: 100)) }
        job.phase(.committing)
        XCTAssertEqual(samples.values.map(\.phase), [.preparing, .copying(0, of: 100), .copying(100, of: 100), .committing])
        job.cancel()
        XCTAssertThrowsError(try job.check())
    }
}

final class Samples: @unchecked Sendable {
    private(set) var values: [FileJob.Progress] = []
    func append(_ value: FileJob.Progress) { values.append(value) }
}
