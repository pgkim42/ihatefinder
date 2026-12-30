import XCTest
@testable import IHateFinderCore

final class UndoTests: TempTestCase {
    private func undo(_ outcomes: [Outcome], with ops: FileOps? = nil) -> [Outcome] {
        (ops ?? self.ops()).undo(outcomes.flatMap(\.undo))
    }

    func testUndoingCopyMoveRenameTrashCreateAndCompress() throws {
        let dest = try folder("dest")
        let (copied, moved, renamed, trashed) = (try file("c.txt"), try file("m.txt"), try file("r.txt"), try file("t.txt"))
        let operations: [[Outcome]] = [
            ops().transfer([copied], to: dest, move: false, job: FileJob(), resolve: Answer(.skip).resolve),
            ops().transfer([moved], to: dest, move: true, job: FileJob(), resolve: Answer(.skip).resolve),
            ops().rename(renamed, to: "renamed.txt", job: FileJob(), resolve: Answer(.skip).resolve),
            ops().trash([trashed]),
            [ops().create(folder: true, in: dest)],
            [ops().compress([copied], job: FileJob())],
        ]
        for outcomes in operations.reversed() {
            XCTAssertEqual(undo(outcomes).map(\.label), ["완료"])
        }
        XCTAssertEqual(names(root), ["c.txt", "dest", "m.txt", "r.txt", "t.txt"])
        XCTAssertEqual(names(dest), [])
    }

    func testUndoingAReplaceBringsTheOldItemBack() throws {
        let source = try file("src/a.txt", "new")
        let dest = try folder("dest")
        let existing = try file("dest/a.txt", "old")
        for move in [false, true] {
            let outcomes = ops().transfer([source], to: dest, move: move, job: FileJob(), resolve: Answer(.replace).resolve)
            XCTAssertEqual(undo(outcomes).map(\.label), ["완료", "완료"])
            XCTAssertEqual(text(existing), "old")
            XCTAssertEqual(text(source), "new")
        }
    }

    func testUndoAndRedoRememberBothSpellingsOfAReplacedName() throws {
        let source = try file("src/doc.txt", "new")
        let dest = try folder("dest")
        let old = try file("dest/Doc.TXT", "old")
        let sameName = fm.fileExists(atPath: dest.appendingPathComponent("doc.txt").path)
        for move in [false, true] {
            let operations = ops()
            let answer = Answer(.replace)
            var changes = operations.transfer([source], to: dest, move: move, job: FileJob(), resolve: answer.resolve)
            XCTAssertEqual(answer.asked, sameName ? ["doc.txt"] : [])
            for pass in 1...2 {
                XCTAssertEqual(names(dest), sameName ? ["doc.txt"] : ["Doc.TXT", "doc.txt"])
                XCTAssertEqual(text(dest.appendingPathComponent("doc.txt")), "new")
                let restored = undo(changes, with: operations)
                XCTAssertEqual(names(dest), ["Doc.TXT"])
                XCTAssertEqual(text(old), "old")
                XCTAssertEqual(text(source), "new")
                if pass == 1 { changes = undo(restored, with: operations) }
            }
        }
    }

    func testAnItemReplacedByAnotherIsSkippedNotOverwritten() throws {
        let item = try file("a.txt", "A")
        let outcomes = ops().transfer([item], to: try folder("dest"), move: true, job: FileJob(), resolve: Answer(.skip).resolve)
        let moved = root.appendingPathComponent("dest/a.txt")
        try fm.removeItem(at: moved)
        let undone = undo(outcomes)
        XCTAssertEqual(undone, [.skipped(moved, reason: "‘a.txt’: 항목이 없어 건너뛰었습니다.")])
        try file("dest/a.txt", "impostor")
        guard case .skipped(_, let reason?) = undo(outcomes).first else { return XCTFail("expected a skip") }
        XCTAssertTrue(reason.contains("다른 항목으로 바뀌어"))
        XCTAssertEqual(text(moved), "impostor")
    }

    func testABlockedUndoChangesNothingAndCanBeRetried() throws {
        let item = try file("a.txt", "A")
        let outcomes = ops().transfer([item], to: try folder("dest"), move: true, job: FileJob(), resolve: Answer(.skip).resolve)
        try file("a.txt", "obstacle")
        let blocked = undo(outcomes)
        XCTAssertEqual(blocked.map(\.label), ["건너뜀"])
        XCTAssertEqual(text(root.appendingPathComponent("dest/a.txt")), "A")
        guard let retry = blocked.first?.retry else { return XCTFail("expected a retry step") }
        try fm.removeItem(at: item)
        XCTAssertEqual(ops().undo([retry]).map(\.label), ["완료"])
        XCTAssertEqual(text(item), "A")
    }

    func testUndoingACrossVolumeMoveKeepsEditsMadeAfterTheMove() throws {
        let item = try file("src/a.txt", "before")
        let crossing = ops(sameVolume: false)
        let outcomes = crossing.transfer([item], to: try folder("dest"), move: true, job: FileJob(), resolve: Answer(.skip).resolve)
        let moved = root.appendingPathComponent("dest/a.txt")
        let handle = try FileHandle(forWritingTo: moved)
        try handle.write(contentsOf: Data("edited".utf8))
        try handle.close()
        XCTAssertEqual(undo(outcomes, with: crossing).map(\.label), ["완료"])
        XCTAssertEqual(text(item), "edited")
        XCTAssertFalse(fm.fileExists(atPath: moved.path))
    }

    func testUndoKeepsAccessRulesAddedAfterMovingToAnotherDisk() throws {
        let item = try file("src/private.txt")
        let crossing = ops(sameVolume: false)
        let moved = crossing.transfer([item], to: try folder("dest"), move: true, job: FileJob(), resolve: Answer(.skip).resolve)
        let copy = try XCTUnwrap(moved.first?.destination)
        try denyWriting(copy)
        XCTAssertEqual(undo(moved, with: crossing).map(\.label), ["완료"])
        XCTAssertEqual(text(item), "x")
        XCTAssertFalse(fm.isWritableFile(atPath: item.path))
        XCTAssertFalse(fm.fileExists(atPath: copy.path))
    }

    func testUndoKeepsFlagsAndFolderDatesChangedAfterMovingToAnotherDisk() throws {
        let item = try file("src/file")
        let directory = try folder("src/box")
        let crossing = ops(sameVolume: false)
        let dest = try folder("dest")
        let moved = crossing.transfer([item, directory], to: dest, move: true, job: FileJob(), resolve: Answer(.skip).resolve)
        let flags = UInt32(UF_HIDDEN | UF_NODUMP)
        XCTAssertEqual(chflags(dest.appendingPathComponent("file").path, flags), 0)
        let date = Date(timeIntervalSince1970: 1_000_000_000)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: dest.appendingPathComponent("box").path)
        XCTAssertEqual(undo(moved, with: crossing).map(\.label), ["완료", "완료"])
        XCTAssertEqual(try Stat(item.path).raw.st_flags & flags, flags)
        XCTAssertEqual(try fm.attributesOfItem(atPath: directory.path)[.modificationDate] as? Date, date)
        XCTAssertEqual(names(dest), [])
    }

    func testUndoingACaseOnlyRename() throws {
        let item = try file("name.txt")
        let outcomes = ops().rename(item, to: "NAME.txt", job: FileJob(), resolve: Answer(.skip).resolve)
        XCTAssertEqual(undo(outcomes).map(\.label), ["완료"])
        XCTAssertEqual(names(root), ["name.txt"])
    }

    /// Undoing the undo does the operation again, as often as anyone likes.
    func testRedoIsUndoingTheUndo() throws {
        let dest = try folder("dest")
        let (copied, moved, renamed, trashed) = (try file("c.txt"), try file("m.txt"), try file("r.txt"), try file("t.txt"))
        try file("dest/m.txt", "old")
        let operations: [[Outcome]] = [
            ops().transfer([copied], to: dest, move: false, job: FileJob(), resolve: Answer(.skip).resolve),
            ops().transfer([moved], to: dest, move: true, job: FileJob(), resolve: Answer(.replace).resolve),
            ops().rename(renamed, to: "renamed.txt", job: FileJob(), resolve: Answer(.skip).resolve),
            ops().trash([trashed]),
            [ops().create(folder: true, in: dest)],
        ]
        let after = [names(root), names(dest)]
        XCTAssertEqual(after, [["c.txt", "dest", "renamed.txt"], ["c.txt", "m.txt", "새 폴더"]])
        var history = operations
        for _ in 0..<2 {
            let undone = history.reversed().map { undo($0) }
            XCTAssertEqual(Set(undone.flatMap { $0 }.map(\.label)), ["완료"])
            XCTAssertEqual([names(root), names(dest)], [["c.txt", "dest", "m.txt", "r.txt", "t.txt"], ["m.txt"]])
            XCTAssertEqual(text(dest.appendingPathComponent("m.txt")), "old")
            history = undone.reversed().map { undo($0) }
            XCTAssertEqual([names(root), names(dest)], after)
            XCTAssertEqual(text(dest.appendingPathComponent("m.txt")), "x")
        }
        XCTAssertEqual(try fm.subpathsOfDirectory(atPath: bin.path).filter { $0.hasSuffix("t.txt") }.count, 1, "trashing again goes through the Trash")
    }
}
