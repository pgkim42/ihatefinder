import XCTest
@testable import IHateFinderCore

/// Putting back, grouping, linking and measuring.
final class FolderToolsTests: TempTestCase {
    // MARK: Putting back

    /// The smallest `.DS_Store` that says where trashed items were: one block with every record in it.
    private func records(_ items: [(name: String, folder: String, original: String)]) -> Data {
        func number(_ value: Int) -> Data { Data((0..<4).map { UInt8(value >> (24 - $0 * 8) & 0xFF) }) }
        func text(_ value: String) -> Data { number(value.utf16.count) + Data(value.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }) }
        var node = number(0) + number(items.count * 3)
        for item in items {
            node += text(item.name) + Data("Ilocblob".utf8) + number(16) + Data(count: 16)
            node += text(item.name) + Data("ptbLustr".utf8) + text(item.folder)
            node += text(item.name) + Data("ptbNustr".utf8) + text(item.original)
        }
        // Blocks start at multiples of 32, counted after the first four bytes.
        let (table, tree, leaf) = (4096, 32, 8192)
        var root = number(3) + number(0) + [table | 11, tree | 5, leaf | 13].map(number).reduce(Data(), +) + Data(count: 253 * 4)
        root += number(1) + Data([4]) + Data("DSDB".utf8) + number(1)
        var file = number(1) + Data("Bud1".utf8) + number(table) + number(2048) + number(table) + Data(count: 16)
        file += number(2) + number(0) + number(items.count * 3) + number(1) + number(4096)
        file += Data(count: table + 4 - file.count) + root
        return file + Data(count: leaf + 4 - file.count) + node
    }

    private func putBack(_ items: [URL], known: [UndoStep] = [], _ answer: Answer = Answer(.skip)) -> [Outcome] {
        ops().putBack(items, known: known, job: FileJob(), resolve: answer.resolve)
    }

    func testTrashedItemsGoBackWhereTheRecordSays() throws {
        let (a, b, c) = (try file(".bin/a 12-30-00.txt", "A"), try file(".bin/보고서.txt", "B"), try file(".bin/unknown.txt"))
        let home = root.path.hasPrefix("/") ? root.path : ""
        try records([("a 12-30-00.txt", home + "/gone/deeper/", "a.txt"), ("보고서.txt".decomposedStringWithCanonicalMapping, home + "/", "보고서.txt")])
            .write(to: bin.appendingPathComponent(".DS_Store"))
        try file("보고서.txt", "newer")
        let outcomes = putBack([a, b, c], Answer(.keepBoth))
        XCTAssertEqual(outcomes.map(\.label), ["완료", "완료", "건너뜀"])
        XCTAssertEqual(text(root.appendingPathComponent("gone/deeper/a.txt")), "A", "a folder that is gone is made again")
        XCTAssertEqual([text(root.appendingPathComponent("보고서.txt")), text(root.appendingPathComponent("보고서 (1).txt"))], ["newer", "B"])
        XCTAssertTrue(fm.fileExists(atPath: c.path))
        XCTAssertEqual(ops().undo(outcomes.flatMap(\.undo)).map(\.label), ["완료", "완료"], "undoing puts them into the Trash again")
        XCTAssertEqual(names(root), ["gone", "보고서.txt"])
    }

    func testWhatThisAppTrashedNeedsNoRecord() throws {
        let item = try file("here/a.txt", "A")
        let trashed = try XCTUnwrap(ops().trash([item]).first?.destination)
        XCTAssertEqual(putBack([trashed]).map(\.label), ["건너뜀"])
        let back = putBack([trashed], known: [.move(Mark(trashed), back: item)])
        XCTAssertEqual(back.map(\.label), ["완료"])
        XCTAssertEqual(text(item), "A")
        guard case let .trash(mark, _, _)? = back.first?.undo.first else { return XCTFail("only the system can put something into the Trash") }
        XCTAssertEqual(mark.url, item)
    }

    /// The system writes down where a replaced item lay when it was thrown away, which was a hidden folder.
    func testAReplacedItemGoesBackToTheFolderItWasIn() throws {
        let item = try file(".bin/a.txt", "old")
        try records([("a.txt", root.path + "/dest/.ihatefinder-transfer-1/old/", "a.txt")]).write(to: bin.appendingPathComponent(".DS_Store"))
        try file("dest/a.txt", "new")
        let answer = Answer(.keepBoth)
        XCTAssertEqual(putBack([item], answer).map(\.label), ["완료"])
        XCTAssertEqual(answer.asked, ["a.txt"])
        XCTAssertEqual(names(root.appendingPathComponent("dest")), ["a (1).txt", "a.txt"])
    }

    func testAnotherItemOfThatNameIsNotTakenForTheOneThisAppTrashed() throws {
        let item = try file("here/a.txt", "A")
        let trashed = try XCTUnwrap(ops().trash([item]).first?.destination)
        let known: [UndoStep] = [.move(Mark(trashed), back: item)]
        try fm.removeItem(at: trashed)
        try Data("B".utf8).write(to: trashed)
        XCTAssertEqual(putBack([trashed], known: known).map(\.label), ["건너뜀"], "nothing says where this one was")
    }

    func testDamagedRecordsAreIgnored() throws {
        let good = records([("a", "/x/", "a")])
        XCTAssertEqual(try FolderRecords(good).places, ["a": "/x/a"])
        for count in [0, 3, 8, 40, 4100, good.count - 1] { XCTAssertThrowsError(try FolderRecords(good.prefix(count)), "\(count) bytes") }
        var loop = good
        loop.replaceSubrange(8196..<8200, with: [0, 0, 0, 2])
        XCTAssertThrowsError(try FolderRecords(loop), "a block that leads to itself")
    }

    // MARK: Grouping, linking and measuring

    func testGroupingMovesItemsIntoANewFolder() throws {
        let items = try ["a", "b"].map { try file("g/\($0)") }
        let folder = root.appendingPathComponent("g")
        let outcomes = ops().group(items, in: folder, job: FileJob())
        XCTAssertEqual(names(folder), ["새 폴더"])
        XCTAssertEqual(names(folder.appendingPathComponent("새 폴더")), ["a", "b"])
        XCTAssertEqual(Set(ops().undo(outcomes.flatMap(\.undo)).map(\.label)), ["완료"])
        XCTAssertEqual(names(folder), ["a", "b"])
    }

    func testLinksLeadToTheirItem() throws {
        let item = try file("l/문서.txt", "content")
        let made = (0..<2).flatMap { _ in ops().link([item]) }.compactMap(\.destination)
        XCTAssertEqual(made.map(\.lastPathComponent), ["문서 바로가기.txt", "문서 바로가기 (2).txt"])
        XCTAssertEqual(made.map(text), ["content", "content"])
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: made[0].path), item.path)
    }

    func testMeasuringCountsEverythingOnceWithoutFollowingLinks() throws {
        let folder = try folder("m")
        try file("m/a.txt", "12345")
        try file("m/.hidden", "1")
        try file("m/App.app/Contents/b", "123")
        let locked = try self.folder("m/locked")
        try fm.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: root)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let sum = try IHateFinderCore.measure([folder, folder.appendingPathComponent("a.txt")], job: FileJob())
        let link = Int64(root.path.utf8.count)
        XCTAssertEqual([sum.files, sum.folders, sum.unreadable], [5, 4, 1])
        XCTAssertEqual(sum.bytes, 5 + 1 + 3 + 5 + link)
        let job = FileJob()
        job.cancel()
        XCTAssertThrowsError(try IHateFinderCore.measure([folder], job: job))
    }

    func testTheWholeCopyHasATotal() throws {
        let samples = Samples()
        try file("t/a", String(repeating: "x", count: 3000))
        try file("t/b/c", String(repeating: "x", count: 2000))
        let skipped = try file("s", String(repeating: "x", count: 500))
        try file("dest/s")
        let job = FileJob(interval: 0) { samples.append($0) }
        let outcomes = ops(sameVolume: false).transfer([root.appendingPathComponent("t"), skipped], to: root.appendingPathComponent("dest"), move: false,
                                                       job: job, resolve: Answer(.skip).resolve)
        XCTAssertEqual(outcomes.map(\.label), ["완료", "건너뜀"])
        XCTAssertEqual(samples.values.first?.expected, 5500)
        XCTAssertEqual(samples.values.last { if case .copying = $0.phase { true } else { false } }?.bytes, 5000)
        XCTAssertTrue(zip(samples.values, samples.values.dropFirst()).allSatisfy { $0.bytes <= $1.bytes })
    }
}
