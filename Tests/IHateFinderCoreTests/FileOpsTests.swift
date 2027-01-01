import XCTest
@testable import IHateFinderCore

final class FileOpsTests: TempTestCase {
    /// Names that came from another Mac can be stored in pieces, which Windows shows as such.
    func testAHangulNameIsPutTogetherAlthoughItLooksTheSame() throws {
        let pieces = "보고서.txt".decomposedStringWithCanonicalMapping
        let item = root.appendingPathComponent("a")
        try Data().write(to: item)
        XCTAssertEqual(rename(item.path, root.path + "/" + pieces), 0)
        let stored = { (try? self.fm.contentsOfDirectory(atPath: self.root.path)).flatMap { $0.first { $0.hasSuffix(".txt") } } ?? "" }
        XCTAssertTrue(FileOps.isInPieces(stored()), "the disk keeps a name as it is given")
        XCTAssertEqual(ops().rename(root.appendingPathComponent(pieces), to: "보고서.txt", job: FileJob(), resolve: Answer(.skip).resolve).count, 0)
        XCTAssertFalse(FileOps.isInPieces(stored()))
    }

    func testListSkipsHiddenItemsUnlessAsked() throws {
        try file("a/visible.txt")
        try file("a/.dot")
        let entries = try ops().list(root.appendingPathComponent("a"), includeHidden: false)
        XCTAssertEqual(entries.map(\.name), ["visible.txt"])
        XCTAssertEqual(try ops().list(root.appendingPathComponent("a"), includeHidden: true).count, 2)
    }

    /// Foundation leaves them out of every list, although only disks without attributes use such names for something of their own.
    func testNamesThatBeginLikeSidecarsAreItemsLikeAnyOther() throws {
        for path in ["src/album/._a.txt", "src/album/a.txt", "dest/album/b.txt", ".bin/._old"] { try file(path) }
        let (album, dest) = (root.appendingPathComponent("src/album"), root.appendingPathComponent("dest"))
        XCTAssertEqual(try ops().list(album, includeHidden: true).map(\.name).sorted(), ["._a.txt", "a.txt"])
        XCTAssertEqual(try ops().list(album, includeHidden: false).map(\.name), ["a.txt"])
        XCTAssertEqual(try ops().trashedItems().map(\.url.lastPathComponent), ["._old"], "emptying the Trash leaves nothing in it")
        let merged = ops().transfer([album], to: dest, move: false, job: FileJob(), resolve: Answer(.merge).resolve)
        XCTAssertEqual(Set(merged.map(\.label)), ["완료"])
        XCTAssertEqual(try fm.subpathsOfDirectory(atPath: dest.path).sorted(), ["album", "album/._a.txt", "album/a.txt", "album/b.txt"])
    }

    /// Reads the real folders: every macOS keeps Calculator in /System/Applications and Terminal in its Utilities.
    func testApplicationsIncludeTheAppsMacOSKeepsApart() throws {
        for (folder, app) in [("/Applications", "Calculator.app"), ("/Applications/Utilities", "Terminal.app")] {
            let entries = try ops().list(URL(fileURLWithPath: folder, isDirectory: true), includeHidden: false)
            XCTAssertEqual(entries.filter { $0.name == app }.map(\.url.path), ["/System\(folder)/\(app)"])
            XCTAssertEqual(Set(entries.map(\.name)).count, entries.count, "a name in both places shows once")
        }
        let found = try search(URL(fileURLWithPath: "/Applications"), for: "Calculator.app", includeHidden: false, sort: Sort(), job: FileJob())
        XCTAssertTrue(found.entries.map(\.url.path).contains("/System/Applications/Calculator.app"))
        XCTAssertFalse(try ops().list(root, includeHidden: false).contains { $0.name == "Calculator.app" })
    }

    func testTheTrashListsWhatOtherDisksKeep() throws {
        try file(".bin/mine.txt")
        try file("disk/.Trashes/501/theirs.txt")
        let other = root.appendingPathComponent("disk/.Trashes/501")
        var ops = ops()
        ops.otherTrashes = { [other] }
        XCTAssertEqual(try ops.list(bin, includeHidden: false).map(\.name).sorted(), ["mine.txt", "theirs.txt"])
        for (path, inside) in [(".bin", true), (".bin/a/b", true), ("disk/.Trashes/501/theirs.txt", true), (".binary", false), ("disk/a", false)] {
            XCTAssertEqual(ops.isInTrash(root.appendingPathComponent(path)), inside, path)
        }
    }

    /// What is trashed in iCloud Drive or a folder of another service does not go to the Trash of the home folder.
    func testTheTrashListsWhatCloudServicesKeep() throws {
        let kept = ["Mobile Documents/.Trash/cloud.txt", "CloudStorage/OneDrive-Personal/.Trash/one.txt"]
        for path in kept + ["CloudStorage/Dropbox/a.txt", "Mobile Documents/com~apple~CloudDocs/b.txt"] { try file("Library/" + path) }
        let library = root.appendingPathComponent("Library", isDirectory: true)
        var ops = ops()
        ops.otherTrashes = { FileOps.cloudTrashes(in: library) }
        XCTAssertEqual(try ops.list(bin, includeHidden: false).map(\.name).sorted(), ["cloud.txt", "one.txt"])
        for path in kept { XCTAssertTrue(ops.isInTrash(library.appendingPathComponent(path)), path) }
        // Someone may keep a copy of an old home folder.
        for path in ["CloudStorage/Dropbox/a.txt", "CloudStorage/Dropbox/old/.Trash/a.txt", "Mobile Documents/com~apple~CloudDocs/b.txt", ".Trash/a.txt"] {
            XCTAssertFalse(ops.isInTrash(library.appendingPathComponent(path)), path)
        }
        XCTAssertEqual(ops.deleteTrashed(try ops.trashedItems(), job: FileJob()).map(\.label), ["완료", "완료"])
        XCTAssertEqual(try fm.subpathsOfDirectory(atPath: library.path).filter { $0.hasSuffix(".txt") }.sorted(),
                       ["CloudStorage/Dropbox/a.txt", "Mobile Documents/com~apple~CloudDocs/b.txt"])
    }

    func testEmptyingDeletesExactlyWhatWasListed() throws {
        let (kept, link) = (try file("kept/precious.txt"), root.appendingPathComponent(".bin/link"))
        for path in [".bin/a.txt", ".bin/.hidden", ".bin/folder/deep/b.txt", ".bin/swapped", ".bin/.DS_Store", "disk/c.txt"] { try file(path) }
        try fm.createSymbolicLink(at: link, withDestinationURL: kept.deletingLastPathComponent())
        let disk = root.appendingPathComponent("disk")
        var ops = ops()
        ops.otherTrashes = { [disk] }
        let listed = try ops.trashedItems()
        XCTAssertEqual(listed.map(\.url.lastPathComponent).sorted(), [".hidden", "a.txt", "c.txt", "folder", "link", "swapped"])
        try fm.moveItem(at: bin.appendingPathComponent("swapped"), to: root.appendingPathComponent("restored"))
        try file(".bin/swapped", "another file")
        try file(".bin/late.txt")
        let outcomes = ops.deleteTrashed(listed + [Mark(kept)], job: FileJob())
        XCTAssertEqual(outcomes.filter { $0.label == "실패" }.map(\.source.lastPathComponent).sorted(), ["precious.txt", "swapped"])
        XCTAssertEqual(outcomes.filter { $0.label == "완료" }.count, 5)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: bin.path).sorted(), [".DS_Store", "late.txt", "swapped"])
        XCTAssertEqual(names(disk), [])
        XCTAssertEqual(text(kept), "x", "a link is deleted, not what it leads to")
    }

    func testEmptyingStopsWhenCancelled() throws {
        for name in ["a", "b", "c"] { try file(".bin/" + name) }
        let ops = ops()
        let job = FileJob(interval: 0) { if $0.item == 1 { cancelJob?.cancel() } }
        cancelJob = job
        XCTAssertEqual(ops.deleteTrashed(try ops.trashedItems(), job: job).map(\.label), ["완료", "완료", "미처리"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: bin.path).count, 1)
    }

    func testCreateNumbersNamesFromTwo() throws {
        let parent = try folder("p")
        let made = (0..<3).compactMap { _ in ops().create(folder: true, in: parent).destination?.lastPathComponent }
        XCTAssertEqual(made, ["새 폴더", "새 폴더 (2)", "새 폴더 (3)"])
        XCTAssertEqual(ops().create(folder: false, in: parent).destination?.lastPathComponent, "새 텍스트 문서.txt")
    }

    func testCopyAndMoveIntoAnotherFolder() throws {
        let (a, b, dest) = (try file("src/a.txt", "A"), try file("src/b.txt", "B"), try folder("dest"))
        let copied = ops().transfer([a], to: dest, move: false, job: FileJob(), resolve: Answer(.skip).resolve)
        XCTAssertEqual(copied.map(\.label), ["완료"])
        XCTAssertEqual(text(a), "A")
        XCTAssertEqual(text(dest.appendingPathComponent("a.txt")), "A")
        let moved = ops().transfer([b], to: dest, move: true, job: FileJob(), resolve: Answer(.skip).resolve)
        XCTAssertEqual(moved.first?.destination, dest.appendingPathComponent("b.txt"))
        XCTAssertFalse(fm.fileExists(atPath: b.path))
        XCTAssertEqual(names(root.appendingPathComponent("dest")), ["a.txt", "b.txt"])
    }

    func testConflictsKeepBothSkipOrReplaceThroughTheTrash() throws {
        let source = try file("src/a.txt", "new")
        let dest = try folder("dest")
        let existing = try file("dest/a.txt", "old")
        let skip = Answer(.skip)
        XCTAssertEqual(ops().transfer([source], to: dest, move: false, job: FileJob(), resolve: skip.resolve).map(\.label), ["건너뜀"])
        XCTAssertEqual(skip.asked, ["a.txt"])
        _ = ops().transfer([source], to: dest, move: false, job: FileJob(), resolve: Answer(.keepBoth).resolve)
        XCTAssertEqual(text(dest.appendingPathComponent("a (1).txt")), "new")
        let replaced = ops().transfer([source], to: dest, move: false, job: FileJob(), resolve: Answer(.replace).resolve)
        XCTAssertEqual(text(existing), "new")
        XCTAssertEqual(replaced.first?.undo.count, 2, "replacing records the old item's Trash place")
        XCTAssertEqual(try fm.subpathsOfDirectory(atPath: bin.path).filter { $0.hasSuffix("a.txt") }.count, 1)
        XCTAssertEqual(names(dest), ["a (1).txt", "a.txt"], "no staging folder is left behind")
    }

    func testCopyIntoItsOwnFolderDuplicatesWithoutAsking() throws {
        let source = try file("home/a.txt", "A")
        let home = source.deletingLastPathComponent()
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: home)
        let answer = Answer(.replace)
        for (folder, name) in [(home, "a (1).txt"), (link, "a (2).txt")] {
            let copied = ops().transfer([source], to: folder, move: false, job: FileJob(), resolve: answer.resolve)
            XCTAssertEqual(copied.first?.destination?.lastPathComponent, name)
        }
        XCTAssertEqual(answer.asked, [])
        XCTAssertEqual(names(home), ["a (1).txt", "a (2).txt", "a.txt"])
        XCTAssertEqual(text(source), "A")
        let sameFolderMove = ops().transfer([source], to: home, move: true, job: FileJob(), resolve: Answer(.skip).resolve)
        XCTAssertEqual(sameFolderMove, [.done(source, to: source, undo: [])])
    }

    func testOneFailureDoesNotCostTheOthersAndCancelStopsTheRest() throws {
        let (missing, b, c) = (root.appendingPathComponent("missing"), try file("b"), try file("c"))
        let dest = try folder("dest")
        let outcomes = ops().transfer([missing, b], to: dest, move: false, job: FileJob(), resolve: Answer(.skip).resolve)
        XCTAssertEqual(outcomes.map(\.label), ["실패", "완료"])
        let job = FileJob()
        let cancelled = ops().transfer([b, c], to: dest, move: true, job: job, resolve: { _, _ in job.cancel(); return .skip })
        XCTAssertEqual(cancelled.map(\.label), ["취소", "미처리"])
        XCTAssertTrue(fm.fileExists(atPath: c.path))
    }

    func testAFolderCannotGoInsideItselfEvenThroughALink() throws {
        let parent = try folder("parent")
        let child = try folder("parent/child")
        try fm.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: child)
        for target in [parent, child, root.appendingPathComponent("link")] {
            let outcome = ops().transfer([parent], to: target, move: true, job: FileJob(), resolve: Answer(.skip).resolve)
            XCTAssertEqual(outcome.map(\.label), ["실패"], target.path)
        }
        XCTAssertTrue(fm.fileExists(atPath: child.path))
    }

    func testCancellingDuringACopyLeavesTheTargetAndNoStage() throws {
        let source = try file("src/big", String(repeating: "x", count: 1 << 20))
        let dest = try folder("dest")
        let existing = try file("dest/big", "old")
        let job = FileJob(interval: 0) { if case .copying = $0.phase { cancelJob?.cancel() } }
        cancelJob = job
        let outcome = ops(sameVolume: false).transfer([source], to: dest, move: false, job: job, resolve: Answer(.replace).resolve)
        XCTAssertEqual(outcome.map(\.label), ["취소"])
        XCTAssertEqual(text(existing), "old")
        XCTAssertEqual(names(dest), ["big"])
    }

    func testMoveAcrossVolumesTrashesTheSourceOnlyAfterTheCopy() throws {
        let source = try file("src/a.txt", "A")
        let dest = try folder("dest")
        let outcome = ops(sameVolume: false).transfer([source], to: dest, move: true, job: FileJob(), resolve: Answer(.skip).resolve)
        guard case let .restore(copy, original, back, _)? = outcome.first?.undo.first else { return XCTFail("expected the way back") }
        XCTAssertEqual([copy, Mark(back.url)], [Mark(dest.appendingPathComponent("a.txt")), Mark(source)])
        XCTAssertEqual(text(original.url), "A")
        XCTAssertFalse(fm.fileExists(atPath: source.path))
        XCTAssertEqual(text(dest.appendingPathComponent("a.txt")), "A")
        XCTAssertEqual(try fm.subpathsOfDirectory(atPath: bin.path).filter { $0.hasSuffix("a.txt") }.count, 1)
    }

    func testASourceChangedDuringACrossVolumeMoveIsKeptOnBothSides() throws {
        let source = try file("src/note.txt", "before")
        let next = try file("src/next.txt")
        let dest = try folder("dest")
        var crossing = ops(sameVolume: false)
        crossing.copy = { from, to, clone, job in
            try nativeCopy(from, to, clone: clone, job: job)
            if from == source { try Data("latest".utf8).write(to: source, options: .atomic) }
        }
        let outcomes = crossing.transfer([source, next], to: dest, move: true, job: FileJob(), resolve: Answer(.skip).resolve)
        XCTAssertEqual(outcomes.map(\.label), ["실패", "완료"])
        guard case .failed(_, let problem) = outcomes[0] else { return XCTFail("expected a failure") }
        XCTAssertEqual(problem.keep, [source, dest.appendingPathComponent("note.txt")])
        XCTAssertEqual(text(source), "latest")
        XCTAssertEqual(text(dest.appendingPathComponent("note.txt")), "before")
    }

    func testAReplacedItemThatCannotBeTrashedIsKeptAndReported() throws {
        let source = try file("src/a.txt", "new")
        let dest = try folder("dest")
        try file("dest/a.txt", "old")
        let noTrash = FileOps(trash: { _ in throw CocoaError(.fileWriteNoPermission) }, sameVolume: { _, _ in true })
        let outcome = noTrash.transfer([source], to: dest, move: false, job: FileJob(), resolve: Answer(.replace).resolve)
        guard case let .done(_, _, undo, warning?) = outcome.first else { return XCTFail("expected a warning") }
        XCTAssertEqual(undo.count, 2)
        XCTAssertEqual(warning.keep, [dest.appendingPathComponent("a (1).txt")])
        XCTAssertEqual(warning.keep.first.flatMap(text), "old")
        XCTAssertEqual(text(dest.appendingPathComponent("a.txt")), "new")
    }

    func testCloneIsUsedOnlyOnTheSameVolume() throws {
        let source = try file("src/a.txt")
        let dest = try folder("dest")
        let clones = Samples2()
        for local in [true, false] {
            var cloning = ops(sameVolume: local)
            cloning.clone = true
            cloning.copy = { from, to, clone, job in
                clones.add(clone)
                try nativeCopy(from, to, clone: clone, job: job)
            }
            _ = cloning.transfer([source], to: dest, move: false, job: FileJob(), resolve: Answer(.keepBoth).resolve)
        }
        XCTAssertEqual(clones.values, [true, false])
    }

    func testTrashStopsWhereTheDiskHasNone() throws {
        let (a, b, c) = (try file("a"), try file("b"), try file("c"))
        let outcomes = ops(failTrash: ["b"]).trash([a, b, c])
        XCTAssertEqual(outcomes.map(\.label), ["완료", "실패", "미처리"])
        guard case .failed(_, let problem) = outcomes[1] else { return XCTFail("expected a failure") }
        XCTAssertTrue(problem.message.hasPrefix("‘b’을(를) 휴지통으로 보내지 못했습니다. 아무것도 지우지 않았습니다."))
        XCTAssertTrue(problem.message.hasSuffix("이 디스크는 휴지통을 지원하지 않을 수 있습니다."))
        XCTAssertEqual(names(root), ["b", "c"])
    }

    func testRenameValidatesNamesAndHandlesCaseOnlyChanges() throws {
        let item = try file("name.txt")
        let answer = Answer(.skip)
        XCTAssertEqual(ops().rename(item, to: " name.txt ", job: FileJob(), resolve: answer.resolve), [])
        for bad in ["", "a/b", ".", ".."] {
            XCTAssertEqual(ops().rename(item, to: bad, job: FileJob(), resolve: answer.resolve).map(\.label), ["실패"], bad)
        }
        let caseOnly = ops().rename(item, to: "NAME.txt", job: FileJob(), resolve: answer.resolve)
        XCTAssertEqual(caseOnly.map(\.label), ["완료"])
        XCTAssertEqual(answer.asked, [], "a case-only rename is not a conflict")
        XCTAssertEqual(names(root), ["NAME.txt"])
        try file("other.txt")
        XCTAssertEqual(ops().rename(root.appendingPathComponent("NAME.txt"), to: "other.txt", job: FileJob(), resolve: answer.resolve).map(\.label), ["건너뜀"])
    }

    func testCompressNumbersZipsAndReportsToolFailures() throws {
        let item = try file("folder/a.txt", "A")
        let source = item.deletingLastPathComponent()
        let zips = (0..<2).compactMap { _ in ops().compress([source], job: FileJob()).destination?.lastPathComponent }
        XCTAssertEqual(zips, ["folder.zip", "folder (2).zip"])
        let failed = ops().compress([source], job: FileJob(), tool: ["/bin/sh", "-c", "echo 'a folder/a.txt' >&2; echo boom >&2; exit 3", "sh"])
        guard case .failed(_, let problem) = failed else { return XCTFail("expected a failure") }
        XCTAssertEqual(problem.message, "‘folder’을(를) 압축하지 못했습니다. (boom)")
        XCTAssertEqual(ops().compress([source], job: FileJob(), tool: ["/usr/bin/true"]).label, "실패")
        XCTAssertEqual(names(root), ["folder", "folder (2).zip", "folder.zip"])
    }

    func testCancellingCompressionStopsTheToolAndLeavesNothing() throws {
        let source = try file("a.txt")
        let job = FileJob { _ in cancelJob?.cancel() }
        cancelJob = job
        XCTAssertEqual(ops().compress([source], job: job, tool: ["/bin/sh", "-c", "sleep 30", "sh"]).label, "취소")
        XCTAssertEqual(names(root), ["a.txt"])
    }
}

/// The job a progress callback cancels; set right after the job is made.
nonisolated(unsafe) var cancelJob: FileJob?

final class Samples2: @unchecked Sendable {
    private(set) var values: [Bool] = []
    func add(_ value: Bool) { values.append(value) }
}
