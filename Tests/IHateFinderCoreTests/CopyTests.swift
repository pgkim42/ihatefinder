import XCTest
@testable import IHateFinderCore

/// What a copy does with names, locks, unreadable items and full disks.
final class CopyTests: TempTestCase {
    private func transfer(_ items: [URL], to folder: URL, move: Bool = false, _ ops: FileOps) -> [Outcome] {
        ops.transfer(items, to: folder, move: move, job: FileJob(), resolve: Answer(.replace).resolve)
    }

    /// Whether the disk holds every name in whole syllables. Foundation would not tell.
    private func isComposed(_ folder: URL) throws -> Bool {
        let stream = try XCTUnwrap(opendir(folder.path))
        defer { closedir(stream) }
        while let item = readdir(stream) {
            let length = Int(item.pointee.d_namlen)
            let bytes = withUnsafeBytes(of: item.pointee.d_name) { Array($0.prefix(length)) }
            let name = try XCTUnwrap(String(bytes: bytes, encoding: .utf8))
            guard Array(name.precomposedStringWithCanonicalMapping.utf8) == bytes else { return false }
        }
        return true
    }

    func testNamesAreWrittenInWholeSyllables() throws {
        let (made, dest) = (try folder("made"), try folder("dest"))
        XCTAssertFalse(try isComposed(try file("원본/보고서.txt").deletingLastPathComponent()), "Foundation takes them apart")
        let source = root.appendingPathComponent("원본/보고서.txt")
        let created = ops().create(folder: true, in: made)
        let outcomes = transfer([source], to: made, ops()) + ops().create(folder: false, in: made).asList + ops().link([made.appendingPathComponent("보고서.txt")])
            + ops().rename(try XCTUnwrap(created.destination), to: "이름", job: FileJob(), resolve: Answer(.skip).resolve)
            + ops().compress([source], job: FileJob()).asList
        XCTAssertEqual(Set(outcomes.map(\.label)), ["완료"])
        XCTAssertEqual(transfer([try XCTUnwrap(outcomes.last?.destination)], to: made, move: true, ops()).map(\.label), ["완료"])
        XCTAssertEqual(names(made).map(\.precomposedStringWithCanonicalMapping),
                       ["보고서 바로가기.txt", "보고서.txt", "보고서.txt.zip", "새 텍스트 문서.txt", "이름"].sorted())
        XCTAssertTrue(try isComposed(made))
        for sameVolume in [true, false] { _ = transfer([made.appendingPathComponent("보고서.txt")], to: dest, move: true, ops(sameVolume: sameVolume)) }
        XCTAssertTrue(try isComposed(dest))
    }

    func testCopyingOverlappingSearchResultsKeepsOnlyIndependentRoots() throws {
        let parent = try folder("report")
        let child = try file("report/note.txt", "nested")
        let other = try file("elsewhere/note.txt", "independent")
        for (index, selection) in [[parent, child], [child, parent], [child, parent, other]].enumerated() {
            let dest = try folder("out-\(index)")
            let results = transfer(selection, to: dest, ops())
            XCTAssertEqual(results.map(\.source), index == 2 ? [parent, other] : [parent])
            XCTAssertEqual(text(dest.appendingPathComponent("report/note.txt")), "nested")
            XCTAssertEqual(text(dest.appendingPathComponent("note.txt")), index == 2 ? "independent" : nil)
        }
    }

    func testDuplicateAndKeepBothPreserveTheExtensionAtTheNameLimit() throws {
        for length in [251, 252, 255] {
            let name = String(repeating: "x", count: length - 4) + ".txt"
            let source = try file("in-\(length)/\(name)", "new")
            let existing = try file("out-\(length)/\(name)", "old")
            for dest in [source.deletingLastPathComponent(), existing.deletingLastPathComponent()] {
                for number in 1...2 {
                    let results = ops().transfer([source], to: dest, move: false, job: FileJob(), resolve: Answer(.keepBoth).resolve)
                    let copy = try XCTUnwrap(results.first?.destination)
                    XCTAssertEqual(copy.lastPathComponent, String(repeating: "x", count: 247) + " (\(number)).txt")
                    XCTAssertEqual(text(copy), "new")
                }
            }
            XCTAssertEqual(text(existing), "old")
            XCTAssertEqual(text(source), "new")
        }
    }

    func testALockedFileIsCopiedWithItsLock() throws {
        let (source, dest) = (try file("folder/a.txt", "A"), try folder("dest"))
        let folder = source.deletingLastPathComponent()
        XCTAssertTrue(ops().setLocked(source, true))
        XCTAssertFalse(ops().setLocked(source, true), "it is locked already")
        XCTAssertEqual(transfer([source, folder], to: dest, ops()).map(\.label), ["완료"])
        XCTAssertEqual(transfer([source], to: dest, ops()).map(\.label), ["완료"])
        let copies = [dest.appendingPathComponent("a.txt"), dest.appendingPathComponent("folder/a.txt")]
        XCTAssertEqual(ops().locked(copies + [dest]), copies)
        XCTAssertEqual(names(dest), ["a.txt", "folder"], "nothing hidden is left behind")
        let refused = [transfer([source], to: dest, ops()), transfer([source], to: dest, move: true, ops(sameVolume: false)),
                       ops().rename(source, to: "b", job: FileJob(), resolve: Answer(.skip).resolve)]
        for outcomes in refused {
            XCTAssertTrue(report(outcomes)?.details.contains("은(는) 잠긴 항목입니다.") == true, "\(outcomes)")
        }
        XCTAssertEqual(names(dest), ["a.txt", "folder"])
        for url in copies + [source] { ops().setLocked(url, false) }
        XCTAssertEqual(ops().locked(copies), [])
    }

    func testEmptyingTheTrashTakesLockedItemsAlong() throws {
        let locked = try file(".bin/folder/a.txt")
        for url in [locked, try file(".bin/folder/._note")] { ops().setLocked(url, true) }
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.deletingLastPathComponent().path)
        XCTAssertEqual(ops().deleteTrashed(try ops().trashedItems(), job: FileJob()).map(\.label), ["완료"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: bin.path), [])
    }

    func testAnUnreadableItemIsLeftOutAndNamed() throws {
        let (good, bad) = (try file("photos/a/good.jpg", "good"), try file("photos/a/bad.jpg", "bad"))
        let (photos, dest) = (root.appendingPathComponent("photos"), try folder("dest"))
        try file("photos/z.jpg", "z")
        XCTAssertEqual(mkfifo(photos.appendingPathComponent("pipe").path, 0o600), 0)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: bad.path)
        for move in [false, true] {
            let outcomes = transfer([photos, good], to: dest, move: move, ops(sameVolume: !move))
            XCTAssertEqual(try fm.subpathsOfDirectory(atPath: dest.path).sorted(), ["photos", "photos/a", "photos/a/good.jpg", "photos/z.jpg"])
            let details = report(outcomes)?.details ?? ""
            for part in ["빠진 항목이 2개", "a/bad.jpg: ", "pipe: "] { XCTAssertTrue(details.contains(part), "\(part) in \(details)") }
            XCTAssertEqual(outcomes.first?.label, move ? "실패" : "완료", "a source with something left out is never trashed")
            XCTAssertTrue(fm.fileExists(atPath: bad.path))
        }
    }

    /// Another disk may tell `Makefile` from `makefile`. Where both names mean one item, the one that could be read is there and stays.
    func testOnlyHalfFilesAreCleanedUp() throws {
        let (folder, dest) = (try file("project/Makefile", "all:").deletingLastPathComponent(), try folder("dest"))
        try file("project/half.bin", "ha")
        var broken = ops()
        broken.copy = { source, target, clone, job in
            try nativeCopy(source, target, clone: clone, job: job)
            job.miss(source.path + "/makefile", .init(code: EACCES, isHalf: false))
            job.miss(source.path + "/half.bin", .init(code: EIO, isHalf: true))
        }
        let outcomes = transfer([folder], to: dest, broken)
        XCTAssertEqual(names(dest.appendingPathComponent("project")), ["Makefile"])
        XCTAssertTrue(report(outcomes)?.details.contains("빠진 항목이 2개") == true)
        let (job, bad) = (FileJob(), try file("project/secret", "x"))
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: bad.path)
        try nativeCopy(folder, root.appendingPathComponent("copy"), clone: false, job: job)
        XCTAssertEqual(job.takeMissing()[bad.path]?.isHalf, false, "nothing was written of what cannot even be opened")
    }

    /// A file that is cut off in the middle would look like a whole one. The system does that here to every file after a megabyte.
    func testHalfOfAFileDoesNotStay() throws {
        let (folder, dest) = (try file("project/a.txt", "a").deletingLastPathComponent(), try folder("dest"))
        try file("project/big.bin", String(repeating: "x", count: 3 << 20))
        var limit = rlimit()
        getrlimit(RLIMIT_FSIZE, &limit)
        let usual = limit.rlim_cur
        signal(SIGXFSZ, SIG_IGN)
        limit.rlim_cur = 1 << 20
        setrlimit(RLIMIT_FSIZE, &limit)
        defer {
            limit.rlim_cur = usual
            setrlimit(RLIMIT_FSIZE, &limit)
            signal(SIGXFSZ, SIG_DFL)
        }
        let outcomes = transfer([folder], to: dest, ops(sameVolume: false))
        XCTAssertEqual(names(dest.appendingPathComponent("project")), ["a.txt"])
        XCTAssertTrue(report(outcomes)?.details.contains("빠진 항목이 1개") == true)
    }

    /// The system makes links last, when their folder is closed again and has its dates.
    func testLinksComeAlongIntoClosedFoldersAndLeaveTheirDates() throws {
        for path in ["project/open/a.txt", "project/closed/a.txt", "project/locked/a.txt"] { try file(path) }
        let (project, date) = (root.appendingPathComponent("project"), Date(timeIntervalSince1970: 1_580_000_000))
        let folders = ["open", "closed", "locked"].map(project.appendingPathComponent)
        for folder in folders + [project] {
            try fm.createSymbolicLink(atPath: folder.appendingPathComponent("link").path, withDestinationPath: "a.txt")
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: folder.path)
        }
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folders[1].path)
        ops().setLocked(folders[2], true)
        for clone in [false, true] {
            var copying = ops(sameVolume: clone)
            copying.clone = clone
            let dest = try folder("dest \(clone)")
            XCTAssertNil(report(transfer([project], to: dest, copying))?.details)
            let copy = dest.appendingPathComponent("project")
            XCTAssertEqual(try fm.subpathsOfDirectory(atPath: copy.path).sorted(), try fm.subpathsOfDirectory(atPath: project.path).sorted())
            for folder in ["", "open", "closed", "locked"].map(copy.appendingPathComponent) {
                XCTAssertEqual(try fm.attributesOfItem(atPath: folder.path)[.modificationDate] as? Date, date, folder.lastPathComponent)
            }
            XCTAssertEqual(try Stat(copy.appendingPathComponent("closed").path).raw.st_mode & 0o777, 0o555)
            XCTAssertEqual(ops().locked([copy.appendingPathComponent("locked")]).count, 1)
            loosen(dest)
        }
        loosen(project)
    }

    func testALockedFolderCanBeDuplicated() throws {
        let folder = try file("보관/a.txt").deletingLastPathComponent()
        ops().setLocked(folder, true)
        var copying = ops()
        copying.clone = true
        let made = transfer([folder], to: root, copying)
        XCTAssertNil(report(made)?.details)
        let copy = try XCTUnwrap(made.first?.destination)
        XCTAssertEqual(names(copy), ["a.txt"])
        XCTAssertEqual(ops().locked([copy]), [copy])
        for url in [folder, copy] { ops().setLocked(url, false) }
    }

    func testAFullDiskEndsTheOperation() throws {
        let (a, b, dest) = (try file("a"), try file("b"), try folder("dest"))
        var full = ops()
        full.copy = { _, _, _, _ in throw POSIXError(.ENOSPC) }
        XCTAssertEqual(transfer([a, b], to: dest, full).map(\.label), ["실패", "미처리"])
        full = ops(sameVolume: false)
        full.freeSpace = { _ in 1 }
        try file("a", String(repeating: "a", count: 1 << 16))
        let outcomes = transfer([a, b], to: dest, move: true, full)
        XCTAssertEqual(outcomes.map(\.label), ["실패", "미처리"])
        XCTAssertTrue(report(outcomes)?.details.contains("디스크 공간이 부족해 시작하지 않았습니다.") == true)
        XCTAssertEqual(names(dest), [])
    }

    func testNewFilesComeFromDataAndTemplates() throws {
        let (template, dest) = (try file("틀/회의록.md", "# "), try folder("dest"))
        let made = (0..<2).map { _ in ops().create(from: template, in: dest, job: FileJob()) } + [ops().create("그림.png", containing: Data([1]), in: dest)]
        XCTAssertEqual(made.compactMap(\.destination?.lastPathComponent), ["회의록.md", "회의록 (2).md", "그림.png"])
        XCTAssertEqual(text(dest.appendingPathComponent("회의록 (2).md")), "# ")
        XCTAssertEqual(ops().undo(made.flatMap(\.undo)).map(\.label), ["완료", "완료", "완료"])
        XCTAssertEqual(names(dest), [])
    }
}

private extension Outcome {
    var asList: [Outcome] { [self] }
}
