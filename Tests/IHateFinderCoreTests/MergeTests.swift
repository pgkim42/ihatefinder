import XCTest
@testable import IHateFinderCore

final class MergeTests: TempTestCase {
    private func transfer(_ url: URL, to folder: URL, move: Bool, _ answer: Answer, sameVolume: Bool = true) -> [Outcome] {
        ops(sameVolume: sameVolume).transfer([url], to: folder, move: move, job: FileJob(), resolve: answer.resolve)
    }

    private func tree(_ url: URL) -> [String] {
        ((try? fm.subpathsOfDirectory(atPath: url.path)) ?? []).filter { !$0.hasPrefix(".bin") }.sorted()
    }

    private func fillFolders() throws -> (source: URL, dest: URL) {
        for (path, content) in [("src/자료/a.txt", "new a"), ("src/자료/sub/deep.txt", "new deep"), ("src/자료/sub/only.txt", "only"), ("src/자료/.hidden", "h"),
                                ("dest/자료/a.txt", "old a"), ("dest/자료/b.txt", "old b"), ("dest/자료/sub/deep.txt", "old deep")] {
            try file(path, content)
        }
        return (root.appendingPathComponent("src/자료"), root.appendingPathComponent("dest"))
    }

    func testMergingKeepsWhatIsOnlyInOneOfTheFolders() throws {
        for (move, sameVolume) in [(false, true), (false, false), (true, true), (true, false)] {
            try? fm.removeItem(at: root.appendingPathComponent("dest"))
            let (source, dest) = try fillFolders()
            let answer = Answer(.replace, folders: .merge)
            let outcomes = transfer(source, to: dest, move: move, answer, sameVolume: sameVolume)
            XCTAssertEqual(Set(outcomes.map(\.label)), ["완료"])
            XCTAssertEqual(answer.asked, ["자료", "a.txt", "deep.txt"], "a folder in a merged folder merges without a question")
            XCTAssertEqual(tree(dest), ["자료", "자료/.hidden", "자료/a.txt", "자료/b.txt", "자료/sub", "자료/sub/deep.txt", "자료/sub/only.txt"])
            XCTAssertEqual(text(dest.appendingPathComponent("자료/a.txt")), "new a")
            XCTAssertEqual(text(dest.appendingPathComponent("자료/b.txt")), "old b")
            XCTAssertEqual(fm.fileExists(atPath: source.path), !move)
            XCTAssertEqual(outcomes.last?.destination, dest.appendingPathComponent("자료"), "the folder itself comes last")

            let undone = ops(sameVolume: sameVolume).undo(outcomes.flatMap(\.undo))
            XCTAssertEqual(Set(undone.map(\.label)), ["완료"])
            XCTAssertEqual(tree(dest), ["자료", "자료/a.txt", "자료/b.txt", "자료/sub", "자료/sub/deep.txt"])
            XCTAssertEqual(text(dest.appendingPathComponent("자료/a.txt")), "old a")
            XCTAssertEqual(text(dest.appendingPathComponent("자료/sub/deep.txt")), "old deep")
            XCTAssertEqual(tree(source), [".hidden", "a.txt", "sub", "sub/deep.txt", "sub/only.txt"])
            XCTAssertEqual(text(source.appendingPathComponent("sub/deep.txt")), "new deep")
        }
    }

    func testAMoveThatSkipsSomethingKeepsTheSourceFolder() throws {
        let (source, dest) = try fillFolders()
        let outcomes = transfer(source, to: dest, move: true, Answer(.skip, folders: .merge))
        XCTAssertEqual(tree(source), ["a.txt", "sub", "sub/deep.txt"], "only what was not moved is left")
        XCTAssertEqual(outcomes.filter { $0.source == source }.map(\.label), ["건너뜀"], "a cut folder stays cut")
        XCTAssertEqual(text(dest.appendingPathComponent("자료/a.txt")), "old a")
        XCTAssertEqual(text(dest.appendingPathComponent("자료/sub/only.txt")), "only")
    }

    /// Another app gives the source folder another name while someone thinks about an answer.
    func testWhatWasMovedIsToldEvenWhenTheSourceFolderIsGoneAtTheEnd() throws {
        for name in ["a", "b", "c"] { try file("src/box/\(name)") }
        let (box, renamed) = (root.appendingPathComponent("src/box"), root.appendingPathComponent("src/renamed"))
        let dest = try file("dest/box/b", "old").deletingLastPathComponent()
        let resolve: Resolve = { source, _ in
            guard source.lastPathComponent == "b" else { return .merge }
            try? FileManager.default.moveItem(at: box, to: renamed)
            return .keepBoth
        }
        let outcomes = ops().transfer([box], to: dest.deletingLastPathComponent(), move: true, job: FileJob(), resolve: resolve)
        XCTAssertEqual(outcomes.map(\.label), ["완료", "실패", "실패", "실패"])
        XCTAssertEqual(names(dest), ["a", "b"])
        XCTAssertEqual(outcomes.flatMap(\.undo).count, 1)
    }

    /// Nothing comes at the end of a folder, and nothing when the disk gives up in the middle.
    func testAFolderThatCannotBeReadToItsEndIsNotTakenForAShortOne() throws {
        let folder = try file("box/a").deletingLastPathComponent()
        let stream = try XCTUnwrap(opendir(folder.path))
        defer { closedir(stream) }
        let nothing = open("/dev/null", O_RDONLY)
        defer { close(nothing) }
        dup2(nothing, dirfd(stream))
        XCTAssertThrowsError(try FolderWalk.items(in: stream, of: folder.path))
        XCTAssertEqual(try FolderWalk.read(folder.path).map(\.name), ["a"])
    }

    func testAFailureInsideLeavesTheOthersAlone() throws {
        let (source, dest) = try fillFolders()
        let next = try file("src/next.txt")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: source.appendingPathComponent("a.txt").path)
        let answer = Answer(.replace, folders: .merge)
        let outcomes = ops(sameVolume: false).transfer([source, next], to: dest, move: false, job: FileJob(), resolve: answer.resolve)
        XCTAssertEqual(outcomes.filter { $0.label != "완료" }.map(\.source.lastPathComponent), ["a.txt"])
        XCTAssertEqual(text(dest.appendingPathComponent("자료/a.txt")), "old a")
        XCTAssertEqual(tree(dest), ["next.txt", "자료", "자료/.hidden", "자료/a.txt", "자료/b.txt", "자료/sub", "자료/sub/deep.txt", "자료/sub/only.txt"])
    }

    func testAFileThatIsThereAlreadyIsNotAskedAbout() throws {
        let (source, dest) = try fillFolders()
        let old = try file("dest/자료/a.txt", "new a")
        let id = FileID(old)
        let answer = Answer(.replace, folders: .merge)
        let moved = transfer(source, to: dest, move: true, answer)
        XCTAssertEqual(answer.asked, ["자료", "deep.txt"], "the same size alone does not make the same file")
        XCTAssertEqual(FileID(old), id, "the one that is there stays")
        XCTAssertFalse(fm.fileExists(atPath: source.path))
        XCTAssertEqual(Set(ops().undo(moved.flatMap(\.undo)).map(\.label)), ["완료"])
        XCTAssertEqual(text(source.appendingPathComponent("a.txt")), "new a")
    }

    func testMergeAsksBeforeDiscardingDifferentPermissionsOrFlags() throws {
        let source = try folder("src/box")
        let dest = try folder("dest")
        for name in ["acl", "hidden", "nodump", "same"] {
            try file("src/box/" + name)
            try file("dest/box/" + name)
        }
        try denyWriting(source.appendingPathComponent("acl"))
        try denyWriting(source.appendingPathComponent("same"))
        try denyWriting(dest.appendingPathComponent("box/same"))
        XCTAssertEqual(chflags(source.appendingPathComponent("hidden").path, UInt32(UF_HIDDEN)), 0)
        XCTAssertEqual(chflags(source.appendingPathComponent("nodump").path, UInt32(UF_NODUMP)), 0)
        let answer = Answer(.skip, folders: .merge)
        let outcomes = transfer(source, to: dest, move: true, answer)
        XCTAssertEqual(answer.asked, ["box", "acl", "hidden", "nodump"])
        XCTAssertEqual(names(source), ["acl", "hidden", "nodump"])
        XCTAssertFalse(fm.isWritableFile(atPath: source.appendingPathComponent("acl").path))
        XCTAssertEqual(ops().undo(outcomes.flatMap(\.undo)).map(\.label), ["완료"])
        XCTAssertEqual(names(source), ["acl", "hidden", "nodump", "same"])
    }

    func testAnEmptiedFolderThatCannotBeTrashedIsReported() throws {
        try file("src/자료/new.txt")
        try file("dest/자료/old.txt")
        let source = root.appendingPathComponent("src/자료")
        let outcomes = ops(failTrash: ["자료"]).transfer([source], to: root.appendingPathComponent("dest"), move: true, job: FileJob(),
                                                       resolve: Answer(.merge).resolve)
        XCTAssertEqual(outcomes.map(\.label), ["완료", "완료"])
        guard case .done(_, _, _, let warning?) = outcomes.last else { return XCTFail("expected a warning") }
        XCTAssertEqual(warning.keep, [source])
        XCTAssertEqual(tree(root.appendingPathComponent("dest")), ["자료", "자료/new.txt", "자료/old.txt"])
    }

    func testOnlyRealFoldersMerge() throws {
        let (a, b, app) = (try folder("a/x"), try folder("b/x"), try folder("a/x.app"))
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: a)
        XCTAssertTrue(ops().canMerge(a, b))
        for (source, target) in [(a, try file("f")), (link, b), (b, link), (app, try folder("b/x.app"))] {
            XCTAssertFalse(ops().canMerge(source, target), "\(source.path) → \(target.path)")
        }
        try file("dest/a.txt")
        let outcomes = transfer(try file("a.txt"), to: root.appendingPathComponent("dest"), move: false, Answer(.merge))
        XCTAssertEqual(outcomes.map(\.label), ["실패"])
    }

    func testMovingAFolderOutOfOneWithTheSameNameMergesIntoItsParent() throws {
        try file("x/x/inner.txt", "inner")
        try file("x/outer.txt", "outer")
        let outcomes = transfer(root.appendingPathComponent("x/x"), to: root, move: true, Answer(.skip, folders: .merge))
        XCTAssertEqual(Set(outcomes.map(\.label)), ["완료"])
        XCTAssertEqual(tree(root.appendingPathComponent("x")), ["inner.txt", "outer.txt"])
    }
}
