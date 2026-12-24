import XCTest
@testable import IHateFinderCore

/// Where items are after they were moved or renamed.
final class ResultsTests: TempTestCase {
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
}
