import XCTest
@testable import IHateFinderCore

final class ArchiveTests: ArchiveTestCase {
    func testAZipKeepsNamesLinksAndModesAndLeavesOutMacFiles() throws {
        let script = try file("보고서/하위/실행 #1=\\.sh", "#!/bin/sh")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try file("보고서/.DS_Store")
        try folder("보고서/빈 폴더")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("보고서/링크").path, withDestinationPath: "하위")
        let zip = try XCTUnwrap(ops().compress([root.appendingPathComponent("보고서")], job: FileJob()).destination)
        XCTAssertEqual(zip.lastPathComponent, "보고서.zip")
        let bytes = try Data(contentsOf: zip)
        XCTAssertNotNil(bytes.range(of: Data("보고서/하위/".precomposedStringWithCanonicalMapping.utf8)), "Windows shows Hangul in pieces otherwise")
        XCTAssertNil(ZipIndex(zip)?.charset)
        XCTAssertNil(bytes.range(of: Data("__MACOSX".utf8)))

        let (outcome, _) = extract(zip)
        XCTAssertEqual(outcome.destination?.lastPathComponent, "보고서 (2)", "nothing is overwritten")
        XCTAssertEqual(tree(outcome.destination), ["링크", "빈 폴더", "하위", "하위/실행 #1=\\.sh"])
        let unpacked = try XCTUnwrap(outcome.destination)
        XCTAssertTrue(fm.isExecutableFile(atPath: unpacked.appendingPathComponent("하위/실행 #1=\\.sh").path))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: unpacked.appendingPathComponent("링크").path), "하위")
        XCTAssertEqual(ops().undo(outcome.undo).map(\.label), ["완료"])
        XCTAssertFalse(fm.fileExists(atPath: unpacked.path))
    }

    func testSeveralItemsShareAZipNamedAfterTheirFolder() throws {
        let items = [try file("일/a.txt", "1"), try file("일/b.txt", "2"), try file("다른 곳/a.txt", "3")]
        let zip = try XCTUnwrap(ops().compress(items, job: FileJob()).destination)
        XCTAssertEqual(zip.path, root.appendingPathComponent("일/일.zip").path)
        let (outcome, _) = extract(zip)
        XCTAssertEqual(outcome.destination?.lastPathComponent, "일", "more than one item gets a folder")
        XCTAssertEqual(tree(outcome.destination), ["a (1).txt", "a.txt", "b.txt"])
        XCTAssertEqual(outcome.destination.map { $0.appendingPathComponent("a (1).txt") }.flatMap(text), "3")
    }

    func testRelativeLinkFollowsTheNumberedFileEvenWhenPackedFirst() throws {
        let first = try file("first/note.txt", "alpha")
        let second = try file("second/note.txt", "beta")
        let link = root.appendingPathComponent("second/shortcut")
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "note.txt")
        for items in [[first, second, link], [link, first, second], [second, first, link]] {
            let zip = try XCTUnwrap(ops().compress(items, job: FileJob()).destination)
            let result = try XCTUnwrap(extract(zip).outcome.destination)
            let shortcut = result.appendingPathComponent("shortcut")
            let target = items.first == second ? "note.txt" : "note (1).txt"
            XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: shortcut.path), target)
            XCTAssertEqual(text(shortcut), "beta")
        }
    }

    func testRelativeLinkUsesTheVolumesSpellingWhenZipNamesCollide() throws {
        let first = try file("first/note.txt", "alpha")
        let second = try file("second/note.txt", "beta")
        let upper = root.appendingPathComponent("second/NOTE.TXT")
        let link = root.appendingPathComponent("second/shortcut")
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "NOTE.TXT")
        var items = [first, link, second]
        if !fm.fileExists(atPath: upper.path) { items.append(try file("second/NOTE.TXT", "third")) }
        let zip = try XCTUnwrap(ops().compress(items, job: FileJob()).destination)
        let result = try XCTUnwrap(extract(zip).outcome.destination)
        let shortcut = result.appendingPathComponent("shortcut")
        XCTAssertEqual(text(shortcut), items.count == 3 ? "beta" : "third")
        XCTAssertEqual(text(result.appendingPathComponent("note.txt")), "alpha")
    }

    func testLongZipNamesLeaveRoomForNumbersAndExtractWithoutOverwriting() throws {
        let item = try file(String(repeating: "x", count: 251) + ".txt", "original")
        for suffix in [".zip", " (2).zip"] {
            let archive = try XCTUnwrap(ops().compress([item], job: FileJob()).destination)
            XCTAssertTrue(archive.lastPathComponent.hasSuffix(suffix))
            let copy = try XCTUnwrap(extract(archive).outcome.destination)
            XCTAssertNotEqual(copy.path, item.path)
            XCTAssertEqual(copy.pathExtension, "txt")
            XCTAssertEqual(text(copy), "original")
        }
        XCTAssertEqual(names(root).count, 5)
        XCTAssertEqual(text(item), "original")
    }

    func testAnUnreadableItemFailsTheWholeZip() throws {
        let locked = try file("a/locked.txt")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        guard case .failed(_, let problem) = ops().compress([root.appendingPathComponent("a")], job: FileJob()) else { return XCTFail("expected a failure") }
        XCTAssertTrue(problem.message.contains("locked.txt"), problem.message)
        XCTAssertEqual(names(root), ["a"])
    }

    func testNamesFromAnOldKoreanWindowsAreReadable() throws {
        let zip = try oldZip("받은 파일.zip", [(korean("견적서/최종 똠방.txt"), "yes"), (Data("견적서/utf8.txt".utf8), "no")])
        XCTAssertEqual(ZipIndex(zip)?.charset, "CP949")
        XCTAssertEqual(ZipIndex(zip)?.total, 5)
        let single = try oldZip("하나.zip", [(korean("견적서/최종 똠방.txt"), "yes")])
        let (outcome, _) = extract(single)
        XCTAssertEqual(outcome.destination?.lastPathComponent.precomposedStringWithCanonicalMapping, "견적서")
        XCTAssertEqual(tree(outcome.destination), ["최종 똠방.txt"])
        XCTAssertNil(ZipIndex(try oldZip("u.zip", [(Data("견적서.txt".utf8), "x")]))?.charset, "unmarked UTF-8 is left alone")
    }

    func testAPasswordIsAskedForUntilItFits() throws {
        // One wrong password in 256 passes for a single file.
        for name in ["a", "b", "c"] { try file("비밀/\(name).txt", "secret") }
        try run(["/usr/bin/zip", "-q", "-r", "-P", "open", "locked.zip", "비밀"])
        try fm.removeItem(at: root.appendingPathComponent("비밀"))
        let zip = root.appendingPathComponent("locked.zip")
        XCTAssertEqual(extract(zip).outcome.label, "취소")
        XCTAssertEqual(names(root), ["locked.zip"])
        let (outcome, asked) = extract(zip, passwords: ["wrong", "open"])
        XCTAssertEqual(asked, [false, true], "the second time says that the first was wrong")
        XCTAssertEqual(outcome.destination.map { $0.appendingPathComponent("a.txt") }.flatMap(text), "secret")
    }

    /// Every program writes the letters in its own way, and the archive does not say which.
    func testAPasswordInHangulFitsHoweverItWasWritten() throws {
        for name in ["a", "b", "c"] { try file("비밀/\(name).txt", "secret") }
        for (index, bytes) in try [Data("열려라".utf8), Data("열려라".decomposedStringWithCanonicalMapping.utf8), korean("열려라")].enumerated() {
            let escaped = bytes.map { String(format: "\\%03o", $0) }.joined()
            try run(["/bin/sh", "-c", "/usr/bin/zip -q -r -P \"$(printf '\(escaped)')\" \(index).zip 비밀"])
            let (outcome, asked) = extract(root.appendingPathComponent("\(index).zip"), passwords: ["닫혀라", "열려라"])
            XCTAssertEqual(outcome.destination.map { $0.appendingPathComponent("b.txt") }.flatMap(text), "secret", "\(index): \(outcome)")
            XCTAssertEqual(asked, [false, true], "it is asked for once, and not once for each way")
        }
    }

    /// What marks an item as downloaded must not go through a link, which can have any mode it likes.
    func testALinkInADownloadedArchiveChangesNothingOutside() throws {
        let outside = try file("Documents/thesis.txt").deletingLastPathComponent()
        try file("list", "#mtree\nphotos type=dir mode=0755\nphotos/docs type=link link=../../../../Documents mode=0000\nphotos/a type=dir mode=0755\n")
        try folder("Downloads")
        try run(["/usr/bin/tar", "-cf", "Downloads/photos.tar", "@list"])
        let (archive, mark) = (root.appendingPathComponent("Downloads/photos.tar"), Array("0083;00000000;Safari;".utf8))
        XCTAssertEqual(setxattr(archive.path, "com.apple.quarantine", mark, mark.count, 0, 0), 0)
        let before = try Stat(outside.path).bytes
        XCTAssertEqual(extract(archive).outcome.label, "완료")
        XCTAssertEqual(try Stat(outside.path).bytes, before)
        XCTAssertEqual(tree(root.appendingPathComponent("Downloads/photos")), ["a", "docs"])
    }

    func testNamesThatDifferOnlyByCaseAreNotLostWithoutAWord() throws {
        let isSensitive = try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames
        try XCTSkipIf(isSensitive == true, "this disk keeps both")
        let (outcome, _) = extract(try oldZip("two.zip", [(Data("src/README".utf8), "upper"), (Data("src/readme".utf8), "lower"), (Data("src/z".utf8), "z")]))
        XCTAssertEqual(outcome.label, "완료")
        XCTAssertTrue(report([outcome])?.details.contains("src/README, src/readme") == true, report([outcome])?.details ?? "nothing")
        // A file gives way to a folder without a word, and two ways to write Hangul are one name as well.
        for path in ["proj/build/x", "proj/z"] { try file(path) }
        try file("other/proj/BUILD")
        try run(["/usr/bin/bsdtar", "-cf", "three.tar", "-C", root.appendingPathComponent("other").path, "proj", "-C", root.path, "proj"])
        let folders = report([extract(root.appendingPathComponent("three.tar")).outcome])?.details ?? "nothing"
        XCTAssertTrue(folders.contains("proj/BUILD, proj/build/"), folders)
        let spellings = [("n/보고서.hwp", "1"), ("n/보고서.hwp".decomposedStringWithCanonicalMapping, "2"), ("n/z", "z")].map { (Data($0.utf8), $1) }
        let hangul = report([extract(try oldZip("four.zip", spellings)).outcome])?.details ?? "nothing"
        XCTAssertTrue(hangul.contains("n/보고서.hwp (2개)"), hangul)
    }

    /// A tar is added to by writing the newer file at its end.
    func testAFileThatIsTwiceInATarIsNotReported() throws {
        try file("t/a.txt", "old")
        try file("t/b.txt")
        try run(["/usr/bin/bsdtar", "-cf", "t.tar", "t"])
        try file("t/a.txt", "newer")
        try run(["/usr/bin/bsdtar", "-rf", "t.tar", "t/a.txt"])
        let (outcome, _) = extract(root.appendingPathComponent("t.tar"))
        XCTAssertNil(report([outcome])?.details)
        XCTAssertEqual(outcome.destination.map { $0.appendingPathComponent("a.txt") }.flatMap(text), "newer")
    }

    /// Writing to a program that has ended kills whoever writes, unless told otherwise.
    func testAToolThatEndsBeforeItIsToldThePasswordIsHarmless() throws {
        let keyboard = Pipe()
        try keyboard.fileHandleForReading.close()
        Tool.type(Data("password".utf8), into: keyboard)
        XCTAssertTrue(try Tool(command: ["/usr/bin/true"], input: Data()).run(log: root.appendingPathComponent("log"), job: FileJob()).succeeded)
    }

    func testAnArchiveCannotWriteOutsideItsFolder() throws {
        let zip = try oldZip("in/evil.zip", [(Data("../../evil.txt".utf8), "bad"), (Data("fine.txt".utf8), "ok")])
        let (outcome, _) = extract(zip)
        guard case let .done(_, target, _, warning?) = outcome else { return XCTFail("expected a warning, got \(outcome)") }
        XCTAssertEqual(target.lastPathComponent, "fine.txt")
        XCTAssertTrue(warning.message.contains("evil.txt"), warning.message)
        XCTAssertEqual(names(root), ["in"])
        XCTAssertEqual(names(root.appendingPathComponent("in")), ["evil.zip", "fine.txt"])
    }

    func testDownloadsStayMarkedAndMacMetadataComesBack() throws {
        let item = try file("mac/a.txt")
        XCTAssertEqual(setxattr(item.path, "com.example.tag", "v", 1, 0, 0), 0)
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: item.path)
        try run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", "mac", "mac.zip"])
        let zip = root.appendingPathComponent("mac.zip")
        XCTAssertEqual(setxattr(zip.path, "com.apple.quarantine", "0083;0;Safari;", 14, 0, 0), 0)
        let (outcome, _) = extract(zip)
        XCTAssertEqual(tree(outcome.destination), ["a.txt"], "__MACOSX is not a folder of the archive")
        let copy = try XCTUnwrap(outcome.destination).appendingPathComponent("a.txt")
        XCTAssertEqual(getxattr(copy.path, "com.example.tag", nil, 0, 0, 0), 1)
        XCTAssertEqual(getxattr(copy.path, "com.apple.quarantine", nil, 0, 0, 0), 14)
        XCTAssertEqual(try fm.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int, 0o444)
    }

    func testDamagedArchivesFailAndTheOthersGoOn() throws {
        let broken = try file("broken.zip", "PK\u{3}\u{4}garbage")
        try file("t/a.txt", "A")
        try run(["/usr/bin/tar", "-czf", "good.tar.gz", "t"])
        try run(["/usr/bin/gzip", "-k", "t/a.txt"])
        let archives = [broken, root.appendingPathComponent("good.tar.gz"), root.appendingPathComponent("t/a.txt.gz")]
        XCTAssertTrue(archives.allSatisfy(FileOps.isArchive))
        let outcomes = ops().extract(archives, job: FileJob(), password: { _, _ in nil })
        XCTAssertEqual(outcomes.map(\.label), ["실패", "완료", "완료"])
        XCTAssertEqual(outcomes.compactMap(\.destination?.lastPathComponent), ["t (2)", "a (2).txt"])
        XCTAssertEqual(outcomes.last?.destination.flatMap(text), "A")
        XCTAssertEqual(names(root), ["broken.zip", "good.tar.gz", "t", "t (2)"])
    }

    func testTheOtherKindsOfArchivesUnpackWithTheirNamesToo() throws {
        try file("보고서/하위/가.txt", "가")
        try file("보고서/b.txt", "b")
        let kinds = ["a.7z": ["--format", "7zip"], "b.tar": [], "c.tgz": ["-z"], "d.tar.bz2": ["-j"], "e.tar.xz": ["-J"], "f.txz": ["-J"],
                     "g.cpio": ["--format", "cpio"]]
        for (name, options) in kinds {
            try run(["/usr/bin/bsdtar"] + options + ["-cf", name, "-C", "보고서", "하위", "b.txt"])
            let (outcome, asked) = extract(root.appendingPathComponent(name))
            XCTAssertEqual(outcome.destination?.lastPathComponent, String(name.prefix(1)), name)
            XCTAssertNil(report([outcome])?.details, name)
            XCTAssertEqual(tree(outcome.destination), ["b.txt", "하위", "하위/가.txt"], name)
            XCTAssertEqual(outcome.destination.flatMap { text($0.appendingPathComponent("하위/가.txt")) }, "가", name)
            XCTAssertTrue(asked.isEmpty, name)
        }
    }

    func testOtherFilesAreNotArchives() {
        for name in ["a.txt", "a.dmg", "a", "a.xz", "zip"] { XCTAssertFalse(FileOps.isArchive(URL(fileURLWithPath: "/\(name)")), name) }
        for name in ["a.ZIP", "a.tar.xz", "a.7z", "a.rar"] { XCTAssertTrue(FileOps.isArchive(URL(fileURLWithPath: "/\(name)")), name) }
    }
}
