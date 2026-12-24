import XCTest
@testable import IHateFinderCore

/// What a list of search results shows after its items were moved, renamed or thrown away.
final class ResultsTests: TempTestCase {
    private func entries(_ urls: [URL]) throws -> [FileEntry] { try urls.compactMap { try FileEntry($0, includeHidden: true) } }

    /// The names shown, and where items went by the names they had.
    private func update(_ found: [FileEntry], after outcomes: [Outcome], belongs: (URL) -> Bool = { _ in false }) -> ([String], [String: String]) {
        let result = ops().update(found, after: outcomes, sort: Sort(), belongs: belongs)
        let moved = result.moved.map { ($0.key.lastPathComponent, $0.value.lastPathComponent) }
        return (result.entries.map(\.name), Dictionary(moved) { first, _ in first })
    }

    func testRenamedAndMovedItemsStayAndTrashedOnesLeave() throws {
        let found = try entries([try file("a/one.txt"), try file("a/two.txt"), try file("b/three.txt")])
        let renamed = ops().rename(found[0].url, to: "first.txt") { _, _ in .skip }
        XCTAssertEqual(update(found, after: renamed).0, ["first.txt", "three.txt", "two.txt"])
        XCTAssertEqual(update(found, after: renamed).1, ["one.txt": "first.txt"])
        XCTAssertEqual(update(Array(found.dropFirst()), after: ops().trash([found[1].url])).0, ["three.txt"])
    }

    func testItemsGoWithTheFolderTheyAreIn() throws {
        let found = try entries([try file("a/deep/one.txt")])
        try folder("b")
        let moved = ops().transfer([root.appendingPathComponent("a")], to: root.appendingPathComponent("b"), move: true, job: FileJob()) { _, _ in .skip }
        let result = ops().update(found, after: moved, sort: Sort()) { _ in false }
        XCTAssertEqual(result.entries.map(\.url.path), [root.appendingPathComponent("b/a/deep/one.txt").standardizedFileURL.path])
    }

    /// Of two items that swap their names one steps aside first, and then the folder they are in gets another name as well.
    func testItemsAreFollowedThroughEveryStep() throws {
        let found = try entries(["a", "b"].map { try file("box/\($0)", "was \($0)") })
        let renamed = [("box/a", "c"), ("box/b", "a"), ("box/c", "b"), ("box", "new box")].flatMap { path, name in
            ops().rename(root.appendingPathComponent(path), to: name) { _, _ in .skip }
        }
        let result = ops().update(found, after: renamed, sort: Sort()) { _ in false }
        XCTAssertEqual(result.entries.map { text($0.url) }, ["was b", "was a"])
        XCTAssertEqual(found.map { result.moved[$0.url].flatMap(text) }, ["was a", "was b"])
    }

    func testCopiesLeaveTheOriginalAndNewOnesJoinOnlyWhereTheyBelong() throws {
        let found = try entries([try file("a/one.txt")])
        try folder("b")
        let copied = ops().transfer([found[0].url], to: root.appendingPathComponent("b"), move: false, job: FileJob()) { _, _ in .skip }
        XCTAssertEqual(update(found, after: copied).0, ["one.txt"])
        XCTAssertEqual(update(found, after: copied) { _ in true }.0, ["one.txt", "one.txt"])
        XCTAssertTrue(update(found, after: copied).1.isEmpty)
    }

    /// All of that can happen while one search is running.
    func testACopyIsNotTakenForItsOriginalThatWentAwayLater() throws {
        let found = try entries([try file("a/one.txt"), try file("a/two.txt")])
        try folder("b")
        let copied = ops().transfer(found.map(\.url), to: root.appendingPathComponent("b"), move: false, job: FileJob()) { _, _ in .skip }
        let renamed = ops().rename(found[0].url, to: "first.txt") { _, _ in .skip }
        let trashed = ops().trash([found[1].url])
        XCTAssertEqual(update(found, after: copied + renamed + trashed).0, ["first.txt"])
        let undone = ops().undo(trashed.flatMap(\.undo))
        XCTAssertEqual(update(found, after: copied + renamed + trashed + undone).0, ["first.txt", "two.txt"])
    }

    /// Something new can have the name of what has moved.
    func testAStepOnlyConcernsWhatWasThereThen() {
        let place = { (path: String) in URL(fileURLWithPath: "/nowhere/" + path) }
        var moves = Moves()
        moves.add([("box", "old box"), ("box/a/b", "b")].map { .done(place($0), to: place($1), undo: [.move(Mark(place($1)), back: place($0))]) })
        XCTAssertEqual(moves.place(of: place("box/a/b"))?.path, "/nowhere/old box/a/b")
        XCTAssertEqual(moves.place(of: place("box"))?.path, "/nowhere/old box")
        XCTAssertNil(moves.place(of: place("boxes/a/b")))
        XCTAssertNil(moves.place(of: place("bo")))
    }

    func testAMovedItemIsFoundHoweverItsPathIsWritten() {
        let paths = ["가나/다라", "가나/다라".decomposedStringWithCanonicalMapping].map { URL(fileURLWithPath: "/nowhere/" + $0) }
        for (one, other) in [(paths[0], paths[1]), (paths[1], paths[0])] {
            var moves = Moves()
            moves.add([.done(one, to: root, undo: [.move(Mark(root), back: one)])])
            XCTAssertEqual(moves.place(of: other)?.path, root.path)
        }
    }

    func testAnUndoBringsAnItemBackIntoTheResults() throws {
        let item = try file("a/one.txt")
        let trashed = ops().trash([item])
        XCTAssertEqual(update([], after: trashed) { _ in true }.0, [], "the Trash is not part of any search")
        XCTAssertEqual(update([], after: ops().undo(trashed.flatMap(\.undo))) { _ in true }.0, ["one.txt"])
    }
}
