import XCTest
@testable import IHateFinderCore

/// What an operation that did not go as planned, and undoing it, must never cost: an item, or the way back to it.
final class UndoSafetyTests: TempTestCase {
    private func transfer(_ items: [URL], to folder: URL, move: Bool = false, _ ops: FileOps, _ answer: Conflict = .replace) -> [Outcome] {
        ops.transfer(items, to: folder, move: move, job: FileJob(), resolve: Answer(answer).resolve)
    }

    private func setMode(_ mode: Int, _ url: URL) throws { try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }

    func testANewFolderStaysWhileSomethingIsInIt() throws {
        let (items, folder) = (try ["a.txt", "b.txt"].map { try file("g/\($0)") }, root.appendingPathComponent("g"))
        let grouped = ops().group(items, in: folder, job: FileJob())
        // An editor saves by putting another file in the place of the old one.
        let edited = folder.appendingPathComponent("새 폴더/a.txt")
        try Data("edited".utf8).write(to: edited, options: .atomic)
        let undone = ops().undo(grouped.flatMap(\.undo))
        XCTAssertEqual(undone.map(\.label), ["완료", "건너뜀", "건너뜀"])
        XCTAssertEqual(text(edited), "edited")
        XCTAssertEqual(names(folder), ["b.txt", "새 폴더"])
        try fm.moveItem(at: edited, to: folder.appendingPathComponent("a.txt"))
        XCTAssertEqual(ops().undo(undone.compactMap(\.retry)).map(\.label), ["완료"], "once it is empty it can go")
        XCTAssertEqual(names(folder), ["a.txt", "b.txt"])
    }

    func testAMoveThatCouldNotTakeEverythingCanBeUndone() throws {
        let (first, closed) = (try file("src/photos/1.jpg"), try file("src/photos/2.jpg"))
        try file("dest/photos/old.jpg", "old")
        try setMode(0, closed)
        defer { try? setMode(0o644, closed) }
        let (source, dest, crossing) = (first.deletingLastPathComponent(), root.appendingPathComponent("dest"), ops(sameVolume: false))
        let outcomes = transfer([source], to: dest, move: true, crossing)
        XCTAssertEqual(outcomes.map(\.label), ["실패"])
        let details = try XCTUnwrap(report(outcomes)?.details)
        XCTAssertTrue(details.contains("2.jpg: 접근 권한이") && details.contains("휴지통에 있습니다"), details)
        XCTAssertTrue(details.components(separatedBy: "\n").last?.hasPrefix(bin.path) == true, "it says where the replaced folder is now: \(details)")
        XCTAssertEqual(crossing.undo(outcomes.flatMap(\.undo)).map(\.label), ["완료", "완료"])
        XCTAssertEqual(try fm.subpathsOfDirectory(atPath: dest.path).sorted(), ["photos", "photos/old.jpg"])
        XCTAssertEqual(names(source), ["1.jpg", "2.jpg"])
    }

    func testACopyStaysWhenItsOriginalCannotComeBack() throws {
        let item = try file("src/a.txt")
        let (home, dest, crossing) = (item.deletingLastPathComponent(), try folder("dest"), ops(sameVolume: false))
        let moved = transfer([item], to: dest, move: true, crossing)
        try setMode(0o500, home)
        let undone = crossing.undo(moved.flatMap(\.undo))
        try setMode(0o700, home)
        XCTAssertEqual(undone.map(\.label), ["건너뜀"])
        XCTAssertEqual(names(dest), ["a.txt"])
        XCTAssertEqual(crossing.undo(undone.compactMap(\.retry)).map(\.label), ["완료"])
        XCTAssertEqual([names(home), names(dest)], [["a.txt"], []])
    }

    /// Both are there after a move that could not take the original away. Whoever deletes that by hand has one left.
    func testUndoingAFailedMoveKeepsTheLastCopy() throws {
        let (item, dest) = (try file("src/a.txt"), try folder("dest"))
        let moved = transfer([item], to: dest, move: true, ops(sameVolume: false, failTrash: ["a.txt"]))
        XCTAssertEqual(moved.map(\.label), ["실패"])
        XCTAssertEqual(names(dest), ["a.txt"])
        try fm.removeItem(at: item)
        let undone = ops().undo(moved.flatMap(\.undo))
        XCTAssertEqual(undone.map(\.label), ["건너뜀"])
        XCTAssertEqual([undone.compactMap(\.retry).count, names(dest).count], [0, 1])
        let away = URL(fileURLWithPath: "/Volumes/이런 디스크는 없음/a.txt")
        let waiting = ops().undo([.trash(Mark(dest.appendingPathComponent("a.txt")), whileThere: away)])
        XCTAssertEqual([waiting.compactMap(\.retry).count, names(dest).count], [1, 1], "its disk can come back")
        try file("src/a.txt")
        XCTAssertEqual(ops().undo(moved.flatMap(\.undo)).map(\.label), ["완료"])
        XCTAssertEqual([names(dest), names(item.deletingLastPathComponent())], [[], ["a.txt"]])
    }

    func testATemplateThatCannotBeReadWholeSaysWhatIsMissing() throws {
        let (template, closed) = (try file("틀/프로젝트/a.txt").deletingLastPathComponent(), try file("틀/프로젝트/closed.txt"))
        try setMode(0, closed)
        defer { try? setMode(0o644, closed) }
        let here = try folder("here")
        let made = ops().create(from: template, in: here, job: FileJob())
        XCTAssertTrue(report([made])?.details.contains("closed.txt") == true)
        XCTAssertEqual(made.destination.map(names), ["a.txt"])
        XCTAssertEqual(ops().undo(made.undo).map(\.label), ["완료"])
        XCTAssertEqual(names(here), [])
    }

    func testAFolderThatCannotBeWrittenToDoesNotStopAMerge() throws {
        for path in ["src/자료/closed/1.txt", "src/자료/open/2.txt", "src/자료/z.txt"] { try file(path) }
        let (dest, closed) = (root.appendingPathComponent("dest"), try folder("dest/자료/closed"))
        try setMode(0o500, closed)
        defer { try? setMode(0o700, closed) }
        let outcomes = transfer([root.appendingPathComponent("src/자료")], to: dest, ops(), .merge)
        XCTAssertEqual(outcomes.filter { $0.label != "완료" }.map(\.source.lastPathComponent), ["1.txt"])
        XCTAssertEqual(names(dest.appendingPathComponent("자료")), ["closed", "open", "z.txt"])
    }

    // MARK: Copies under way

    func testWhatAnotherTabIsCopyingStaysOutOfCopiesAndZips() throws {
        let project = try file("project/a.txt").deletingLastPathComponent()
        let stage = try Stage(beside: project.appendingPathComponent("movie.mov"), in: StageLog())
        try Data("half".utf8).write(to: stage.incoming)
        for clone in [false, true] {
            var copying = ops(sameVolume: clone)
            copying.clone = clone
            let dest = try folder("backup \(clone)")
            XCTAssertEqual(transfer([project], to: dest, copying).map(\.label), ["완료"])
            XCTAssertEqual(try fm.subpathsOfDirectory(atPath: dest.path).sorted(), ["project", "project/a.txt"])
        }
        let zip = try XCTUnwrap(ops().compress([project], job: FileJob()).destination)
        XCTAssertNil(try Data(contentsOf: zip).range(of: Data(".ihatefinder".utf8)))
    }

    func testAHalfMadeCopyOnAPulledDiskIsRemembered() throws {
        let (log, disk) = (StageLog(), try folder("disk"))
        var ops = ops()
        ops.stages = log
        var stage = try Stage(beside: disk.appendingPathComponent("a.txt"), in: log)
        // Without its disk nothing leads to the folder any more, and an empty one can be in its place.
        stage.handle = nil
        let away = root.appendingPathComponent("away")
        try fm.moveItem(at: disk, to: away)
        try folder("disk")
        XCTAssertTrue(stage.discard())
        try fm.removeItem(at: disk)
        try fm.moveItem(at: away, to: disk)
        XCTAssertEqual(names(disk).count, 1)
        ops.cleanUp()
        XCTAssertEqual(names(disk), [])
    }

    func testNothingStaysInAFolderThatWasRenamedDuringACopy() throws {
        let (item, dest, renamed) = (try file("src/a.txt"), try folder("dest"), root.appendingPathComponent("renamed"))
        let saved = Held<[String: Int32]>([:])
        var copying = ops(sameVolume: false)
        (copying.stages, copying.copy) = (StageLog { saved.value = $0 }, { source, target, clone, job in
            try nativeCopy(source, target, clone: clone, job: job)
            try FileManager.default.moveItem(at: dest, to: renamed)
        })
        XCTAssertEqual(transfer([item], to: dest, copying).map(\.label), ["실패"])
        XCTAssertEqual(names(renamed), [])
        XCTAssertEqual(saved.value, [:], "and nothing has to be looked for later")
        XCTAssertEqual(names(item.deletingLastPathComponent()), ["a.txt"])
    }

    func testAnotherDiskOfTheSameNameDoesNotEndTheSearch() throws {
        let disk = try XCTUnwrap(try fm.contentsOfDirectory(atPath: "/Volumes").first)
        let path = "/Volumes/\(disk)/.ihatefinder-transfer-\(UUID())"
        let isForgotten = Held(false)
        var ops = ops()
        ops.stages = StageLog([path: 1]) { isForgotten.value = $0[path] == nil }
        ops.cleanUp()
        XCTAssertFalse(isForgotten.value)
    }
}
