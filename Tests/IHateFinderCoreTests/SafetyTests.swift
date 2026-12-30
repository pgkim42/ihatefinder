import XCTest
@testable import IHateFinderCore

/// What keeps a copy or an undo from working on real disks: rules, read-only folders, cut-off copies and items inside each other.
final class SafetyTests: TempTestCase {
    private func transfer(_ items: [URL], to folder: URL, move: Bool = false, _ ops: FileOps, _ answer: Conflict = .replace) -> [Outcome] {
        ops.transfer(items, to: folder, move: move, job: FileJob(), resolve: Answer(answer).resolve)
    }

    /// An attribute that did not fit is reported twice, the second time only as the end of the copy.
    func testAFullDiskEndsTheCopyForThatReason() {
        let context = CopyContext(root: "/a", limit: .max, job: FileJob())
        context.follow("/a/b", COPYFILE_RECURSE_FILE)
        XCTAssertEqual([ENOSPC, ECANCELED].map { context.leaveOut($0, nil) }, [COPYFILE_QUIT, COPYFILE_QUIT])
        XCTAssertEqual(context.end, ENOSPC)
    }

    func testWhatAnotherTabWasCopyingIsNotMissed() {
        let job = FileJob()
        let context = CopyContext(root: "/a", limit: .max, job: job)
        for (name, isMissed) in [(".ihatefinder-transfer-1", false), ("b", true)] {
            context.follow("/a/" + name, COPYFILE_RECURSE_DIR)
            XCTAssertEqual(context.leaveOut(ENOENT, nil), COPYFILE_SKIP)
            XCTAssertEqual(job.takeMissing().isEmpty, !isMissed)
        }
    }

    private func mode(_ url: URL) throws -> Int { Int(try Stat(url.path).raw.st_mode & 0o7777) }

    private func rules(_ url: URL) -> Bool {
        guard let rules = acl_get_link_np(url.path, ACL_TYPE_EXTENDED) else { return false }
        acl_free(UnsafeMutableRawPointer(rules))
        return true
    }

    private func start(_ program: String, _ arguments: String...) throws -> Process {
        let tool = Process()
        (tool.executableURL, tool.arguments, tool.standardError) = (URL(fileURLWithPath: program), arguments, FileHandle.nullDevice)
        try tool.run()
        return tool
    }

    private func forbidDeleting(_ url: URL) throws {
        try start("/bin/chmod", "+a", "group:everyone deny delete", url.path).waitUntilExit()
        XCTAssertTrue(rules(url))
    }

    func testReadOnlyAndProtectedFoldersAreCopiedAsTheyAre() throws {
        let (readOnly, music) = (try file("mod/pkg/a.go", "A").deletingLastPathComponent(), try file("Music/1.mp3").deletingLastPathComponent())
        let mod = readOnly.deletingLastPathComponent()
        for folder in [readOnly, mod] { try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path) }
        try forbidDeleting(music)
        for (index, clone) in [true, false].enumerated() {
            var copying = ops(sameVolume: clone)
            copying.clone = clone
            let dest = try folder("dest\(index)")
            let outcomes = transfer([mod, music], to: dest, copying)
            XCTAssertNil(report(outcomes)?.details)
            XCTAssertEqual(try fm.subpathsOfDirectory(atPath: dest.path).sorted(), ["Music", "Music/1.mp3", "mod", "mod/pkg", "mod/pkg/a.go"])
            XCTAssertEqual(try mode(dest.appendingPathComponent("mod")), 0o555)
            XCTAssertEqual(try mode(dest.appendingPathComponent("mod/pkg")), 0o555)
            XCTAssertTrue(rules(dest.appendingPathComponent("Music")))
        }
        // They move, go to the Trash and come back like anything else.
        let dest = try folder("moved")
        let moved = transfer([mod], to: dest, move: true, ops())
        XCTAssertEqual(moved.map(\.label), ["완료"])
        let trashed = ops().trash([dest.appendingPathComponent("mod")])
        XCTAssertEqual(trashed.map(\.label), ["완료"])
        XCTAssertEqual(try mode(try XCTUnwrap(trashed.first?.destination)), 0o555)
        XCTAssertEqual(ops().undo(moved.flatMap(\.undo) + trashed.flatMap(\.undo)).map(\.label), ["완료", "완료"])
        XCTAssertEqual(try mode(mod), 0o555)
        for index in 0..<2 { loosen(root.appendingPathComponent("dest\(index)")) }
        loosen(mod)
        loosen(music)
    }

    func testDatesSurviveACopyToAnotherDisk() throws {
        let photo = try file("album/photo.jpg")
        let album = photo.deletingLastPathComponent()
        let (made, changed) = (Date(timeIntervalSince1970: 1_580_000_000), Date(timeIntervalSince1970: 1_680_000_000))
        for url in [photo, album] { try fm.setAttributes([.creationDate: made, .modificationDate: changed], ofItemAtPath: url.path) }
        let dest = try folder("dest")
        XCTAssertEqual(transfer([album], to: dest, ops(sameVolume: false)).map(\.label), ["완료"])
        for name in ["album", "album/photo.jpg"] {
            let values = try fm.attributesOfItem(atPath: dest.appendingPathComponent(name).path)
            XCTAssertEqual(values[.creationDate] as? Date, made, name)
            XCTAssertEqual(values[.modificationDate] as? Date, changed, name)
        }
    }

    func testHolesInAFileStayHoles() throws {
        let image = try file("disk.img", "start")
        let handle = try FileHandle(forWritingTo: image)
        try handle.truncate(atOffset: 64 << 20)
        try handle.close()
        let last = Held<FileJob.Progress?>(nil)
        let job = FileJob { last.value = $0 }
        let outcomes = ops(sameVolume: false).transfer([image], to: try folder("dest"), move: false, job: job, resolve: Answer(.skip).resolve)
        XCTAssertEqual(outcomes.map(\.label), ["완료"])
        let copy = try Stat(root.appendingPathComponent("dest/disk.img").path).raw
        XCTAssertEqual(copy.st_size, 64 << 20)
        XCTAssertLessThan(Int(copy.st_blocks) * 512, 8 << 20)
        XCTAssertEqual(last.value?.bytes, last.value?.expected, "what was never copied is not waited for")
    }

    func testAFolderAndSomethingInsideItGoTogether() throws {
        let inner = try file("report/report.txt")
        let (folder, other, dest) = (inner.deletingLastPathComponent(), try file("z-report.txt"), try self.folder("dest"))
        XCTAssertEqual(transfer([inner, folder, other], to: dest, move: true, ops()).map(\.label), ["완료", "완료"])
        XCTAssertEqual(try fm.subpathsOfDirectory(atPath: dest.path).sorted(), ["report", "report/report.txt", "z-report.txt"])
        let gone = ops().trash(["report", "report/report.txt", "z-report.txt"].map(dest.appendingPathComponent))
        XCTAssertEqual(gone.map(\.label), ["완료", "완료"])
        XCTAssertEqual(names(dest), [])
    }

    func testEverythingGoesIntoOneOfTheChosenFolders() throws {
        let (a, sorted) = (try file("a.txt"), try folder("정리"))
        XCTAssertEqual(transfer([sorted, a], to: sorted, move: true, ops()).map(\.label), ["완료"])
        XCTAssertEqual(names(sorted), ["a.txt"])
        XCTAssertEqual(transfer([sorted], to: sorted, move: true, ops()).map(\.label), ["실패"])
    }

    func testAFolderCannotReplaceTheOneItIsIn() throws {
        let inner = try file("프로젝트/프로젝트/a.txt").deletingLastPathComponent()
        for (move, sameVolume) in [(true, true), (true, false), (false, true), (false, false)] {
            let outcomes = transfer([inner], to: root, move: move, ops(sameVolume: sameVolume))
            XCTAssertTrue(report(outcomes)?.details.contains("바꾸려는 폴더 안에 있습니다") == true)
            XCTAssertTrue(fm.fileExists(atPath: inner.appendingPathComponent("a.txt").path))
        }
        XCTAssertEqual(names(root), names(root).filter { !$0.hasPrefix(".") })
        XCTAssertEqual(Set(transfer([inner], to: root, move: true, ops(), .merge).map(\.label)), ["완료"], "merging takes the inner folder away")
        XCTAssertEqual(try fm.subpathsOfDirectory(atPath: root.appendingPathComponent("프로젝트").path), ["a.txt"])
    }

    func testANumberComesAfterTheWholeNameOfAFolder() throws {
        let (version, package) = (try folder("버전 1.2"), try folder("Tool.app"))
        let outcomes = transfer([version, package], to: root, ops())
        XCTAssertEqual(outcomes.compactMap(\.destination?.lastPathComponent), ["버전 1.2 (1)", "Tool (1).app"])
    }

    func testALinkedFolderCountsForTheDiskItLeadsTo() throws {
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/dev"))
        XCTAssertFalse(FileOps.volumesMatch(root, link))
        XCTAssertTrue(FileOps.volumesMatch(link, root), "the link itself is where its folder is")
    }

    // MARK: Undo

    func testUndoingAMoveToAnotherDiskTakesTheOriginalOutOfTheTrash() throws {
        let source = try file("src/album/1.jpg", "one")
        let (album, dest, crossing) = (source.deletingLastPathComponent(), try folder("dest"), ops(sameVolume: false))
        let id = FileID(album)
        let renamed = ops().rename(album, to: "사진", job: FileJob(), resolve: Answer(.skip).resolve)
        let moved = transfer([root.appendingPathComponent("src/사진")], to: dest, move: true, crossing)
        XCTAssertEqual(moved.map(\.label), ["완료"])
        var silent = crossing
        silent.copy = { _, _, _, _ in XCTFail("nothing has to be copied") }
        let undone = silent.undo(moved.flatMap(\.undo))
        XCTAssertEqual(undone.map(\.label), ["완료"])
        XCTAssertEqual([names(dest), names(root.appendingPathComponent("src"))], [[], ["사진"]].map { $0.map(\.decomposedStringWithCanonicalMapping) })
        XCTAssertEqual(crossing.undo(undone.flatMap(\.undo)).map(\.label), ["완료"], "redo moves it over again")
        XCTAssertEqual(names(dest).map(\.precomposedStringWithCanonicalMapping), ["사진"])
        _ = transfer([dest.appendingPathComponent("사진")], to: root.appendingPathComponent("src"), move: true, ops())
        XCTAssertNotEqual(FileID(root.appendingPathComponent("src/사진")), id)
        XCTAssertEqual(renamed.map(\.label), ["완료"])
    }

    func testAnUndoThatFailedOrWasCancelledCanBeTriedAgain() throws {
        let item = try file("src/a.txt")
        let moved = transfer([item], to: try folder("dest"), move: true, ops())
        let home = item.deletingLastPathComponent()
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: home.path)
        let failed = ops().undo(moved.flatMap(\.undo))
        XCTAssertNotNil(failed.first?.retry)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: home.path)
        let job = FileJob()
        job.cancel()
        let cancelled = ops().undo(failed.compactMap(\.retry), job: job)
        XCTAssertEqual(ops().undo(cancelled.compactMap(\.retry)).map(\.label), ["완료"])
        XCTAssertEqual(names(home), ["a.txt"])
    }

    func testAReplacedItemStaysInSightOnADiskWithoutATrash() throws {
        let source = try file("src/a.txt", "new")
        let dest = try folder("dest")
        try file("dest/a.txt", "old")
        let noTrash = FileOps(trash: { _ in throw CocoaError(.featureUnsupported) }, sameVolume: { _, _ in true })
        let outcomes = transfer([source], to: dest, move: true, noTrash)
        XCTAssertEqual(names(dest), ["a (1).txt", "a.txt"])
        XCTAssertEqual(text(dest.appendingPathComponent("a (1).txt")), "old")
        XCTAssertEqual(noTrash.undo(outcomes.flatMap(\.undo)).map(\.label), ["완료", "완료"])
        XCTAssertEqual(text(dest.appendingPathComponent("a.txt")), "old")
    }

    // MARK: Cut-off copies

    func testWhatACrashLeavesIsCleanedUpLater() throws {
        let saved = Held<[String: Int32]>([:])
        let log = StageLog { saved.value = $0 }
        let source = try file("src/a.txt", "new")
        try file("dest/a.txt", "old")
        try file("dest/b.txt", "old b")
        let dest = root.appendingPathComponent("dest", isDirectory: true)
        // A copy that never got to its end, and one cut off while the old item was aside.
        let first = try Stage(beside: dest.appendingPathComponent("a.txt"), in: log)
        let second = try Stage(beside: dest.appendingPathComponent("b.txt"), in: log)
        // Foundation does not mention an item with such a name.
        let third = try Stage(beside: dest.appendingPathComponent("._c"), in: log)
        try Data("half".utf8).write(to: first.incoming)
        try fm.moveItem(at: dest.appendingPathComponent("b.txt"), to: second.old)
        try Data("old c".utf8).write(to: third.old)
        XCTAssertEqual(saved.value.count, 3)
        var ops = ops()
        ops.stages = log
        ops.cleanUp()
        XCTAssertEqual(names(dest).filter { $0.hasPrefix(".ihatefinder") }.count, 3, "a running copy is left alone")
        let away = "/Volumes/이런 디스크는 없음/.ihatefinder-transfer-1"
        // The number of the process that crashed can belong to another program by now.
        let left = saved.value.mapValues { _ in getppid() }
        ops.stages = StageLog(left.merging([away: 1, source.path: 1]) { $1 }) { saved.value = $0 }
        ops.cleanUp()
        XCTAssertEqual(names(dest), ["a.txt", "b.txt"])
        XCTAssertEqual(["a.txt", "b.txt", "._c"].map { text(dest.appendingPathComponent($0)) }, ["old", "old b", "old c"])
        XCTAssertEqual(text(source), "new", "only its own folders are ever removed")
        XCTAssertNotNil(saved.value[away], "a disk that is not here is cleaned up when it comes back")
        ops.stages = StageLog { saved.value = $0 }
        XCTAssertEqual(transfer([source], to: dest, ops).map(\.label), ["완료"])
        XCTAssertEqual(saved.value, [:])
    }

    /// Another app gives the folder a new name at the moment when the replaced item is neither in its place nor in the Trash.
    func testAReplacedItemIsNeverDeletedWhenItsFolderIsRenamed() throws {
        let (source, dest, renamed) = (try file("src/a.txt", "new"), try folder("dest"), root.appendingPathComponent("renamed"))
        try file("dest/a.txt", "old")
        let rename: @Sendable (URL) throws -> URL = { _ in
            try FileManager.default.moveItem(at: dest, to: renamed)
            throw CocoaError(.fileNoSuchFile)
        }
        let outcomes = transfer([source], to: dest, FileOps(trash: rename, sameVolume: { _, _ in true }))
        XCTAssertEqual(names(renamed), ["a (1).txt", "a.txt"])
        XCTAssertEqual(["a.txt", "a (1).txt"].map { text(renamed.appendingPathComponent($0)) }, ["new", "old"])
        XCTAssertEqual(outcomes.first?.destination, renamed.appendingPathComponent("a.txt"))
        XCTAssertTrue(report(outcomes)?.details.contains(renamed.appendingPathComponent("a (1).txt").path) == true)
        XCTAssertEqual(ops().undo(outcomes.flatMap(\.undo)).map(\.label), ["완료", "완료"])
        XCTAssertEqual([names(renamed), [text(renamed.appendingPathComponent("a.txt")) ?? ""]], [["a.txt"], ["old"]])
    }

    func testAStageThatHoldsAReplacedItemIsKeptUntilItCanGoBack() throws {
        let saved = Held<[String: Int32]>([:])
        let (dest, renamed) = (try file("dest/a.txt", "old").deletingLastPathComponent(), root.appendingPathComponent("renamed"))
        let stage = try Stage(beside: dest.appendingPathComponent("a.txt"), in: StageLog { saved.value = $0 })
        try fm.moveItem(at: dest.appendingPathComponent("a.txt"), to: stage.old)
        try fm.moveItem(at: dest, to: renamed)
        XCTAssertFalse(stage.discard())
        XCTAssertEqual(text(stage.old), "old")
        var ops = ops()
        ops.stages = StageLog(saved.value.mapValues { _ in getppid() }) { saved.value = $0 }
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: stage.old.deletingLastPathComponent().path)
        ops.cleanUp()
        XCTAssertEqual(saved.value.count, 1, "what cannot be read now stays for another time")
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stage.old.deletingLastPathComponent().path)
        ops.cleanUp()
        XCTAssertEqual(names(renamed), ["a.txt"])
        XCTAssertEqual(saved.value, [:])
    }

    /// The app can be started a second time from another place, as one does to try a new version.
    func testWhatAnotherRunningCopyOfTheAppIsCopyingIsLeftAlone() throws {
        let program = root.appendingPathComponent("elsewhere/" + (CommandLine.arguments[0] as NSString).lastPathComponent)
        try folder("elsewhere")
        try fm.copyItem(atPath: "/bin/sleep", toPath: program.path)
        // The system only runs its own programs where they belong, unless they are signed anew.
        try start("/usr/bin/codesign", "-f", "-s", "-", program.path).waitUntilExit()
        let other = try start(program.path, "60")
        defer { other.terminate() }
        let stage = try Stage(beside: try folder("dest").appendingPathComponent("a.txt"), in: StageLog())
        var ops = ops()
        ops.stages = StageLog([stage.url.path: other.processIdentifier])
        ops.cleanUp()
        XCTAssertTrue(fm.fileExists(atPath: stage.url.path))
        other.terminate()
        other.waitUntilExit()
        ops.cleanUp()
        XCTAssertFalse(fm.fileExists(atPath: stage.url.path), "once it has ended nobody needs it")
    }

    // MARK: Items in the cloud

    private func stat(_ url: URL, _ change: (inout stat) -> Void) throws -> Stat {
        var raw = try Stat(url.path).raw
        change(&raw)
        return Stat(raw: raw)
    }

    func testFetchingAnItemFromTheCloudDoesNotCountAsAChange() throws {
        let (item, album) = (try file("a.txt", "1234"), try folder("album"))
        let away = try stat(item) { ($0.st_flags, $0.st_blocks, $0.st_ctimespec.tv_sec) = (UInt32(SF_DATALESS | UF_COMPRESSED), 0, 1) }
        let fetched = try Stat(item.path)
        XCTAssertTrue(away.isSame(as: fetched))
        XCTAssertFalse(fetched.isSame(as: away), "one that was here does not go away by itself")
        XCTAssertFalse(away.isSame(as: try stat(item) { $0.st_size += 1 }))
        XCTAssertFalse(away.isSame(as: try stat(item) { $0.st_mtimespec.tv_sec += 1 }))
        let empty = try stat(album) { ($0.st_flags, $0.st_size, $0.st_mtimespec.tv_sec) = (UInt32(SF_DATALESS), 0, 1) }
        XCTAssertTrue(empty.isSame(as: try Stat(album.path)), "how much is in a folder is only known then")
        let (before, after) = (try Snapshot(root), try Snapshot(root))
        var cloudy = before
        cloudy.stamps["/a.txt"] = away
        XCTAssertTrue(before.isSame(as: after) && cloudy.isSame(as: after))
        XCTAssertFalse(after.isSame(as: cloudy))
    }

    func testProgramsKeepTheMarkThatTheyWereDownloaded() {
        for path in ["/disk/Tool.app", "/disk/Tool.app/Contents/MacOS/Tool", "/disk/설치.PKG", "/disk/a/run.command"] {
            XCTAssertTrue(FileOps.canRun(path), path)
        }
        for path in ["/disk/보고서.hwp", "/disk/app/a.txt", "/disk/사진.jpg", "/disk/tool"] { XCTAssertFalse(FileOps.canRun(path), path) }
    }

    func testAnItemTheSystemCannotDescribeDoesNotHideTheOthers() throws {
        try file("list/a.txt")
        try file("list/b.txt")
        XCTAssertEqual(try ops().list(root.appendingPathComponent("list"), includeHidden: false).count, 2)
        var trash = ops()
        let locked = try folder("other/.Trashes")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        try file(".bin/mine.txt")
        trash.otherTrashes = { [locked] }
        XCTAssertEqual(try trash.trashedItems().map(\.url.lastPathComponent), ["mine.txt"])
        XCTAssertEqual(try trash.list(bin, includeHidden: false).map(\.name), ["mine.txt"])
    }
}
