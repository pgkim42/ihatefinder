import XCTest
@testable import IHateFinderCore

/// Archives that other programs make: rar, 7z, tar and single compressed files.
final class OtherArchiveTests: ArchiveTestCase {
    func testARarIsUnpackedAndItsFoldersAreNotTakenForFiles() throws {
        for isNew in [false, true] {
            let archive = try rar("a \(isNew).rar", [("proj", nil), ("proj/a.txt", "A"), ("b.txt", "B")], isNew: isNew)
            let (outcome, _) = extract(archive)
            XCTAssertNil(report([outcome])?.details)
            XCTAssertEqual(tree(outcome.destination), ["b.txt", "proj", "proj/a.txt"])
            XCTAssertEqual(outcome.destination.flatMap { text($0.appendingPathComponent("proj/a.txt")) }, "A")
        }
    }

    /// The system's tool leaves files of the right size with nothing readable in them, and sometimes says that all went well.
    func testAProtectedArchiveLeavesNoUselessFiles() throws {
        let seven = "N3q8ryccAASjRyS3EAAAAAAAAABGAAAAAAAAADFQmBQpcrsETZbfKHG6A0yV3idwAQQGAAEJEAAHCwEAAiEhARgkBvEHAQpTBwcHBwcHBwcHAAEMBRAACA0BCQoBeFY0EgAA"
            + "BQERDQBhAC4AdAB4AHQAAAAAAA=="
        let archive = root.appendingPathComponent("a.7z")
        try XCTUnwrap(Data(base64Encoded: seven)).write(to: archive)
        let archives = [archive, try rar("b.rar", [("a.txt", nil), ("b.txt", "secret")], isNew: false, isLocked: true),
                        try rar("c.rar", [("a.txt", nil), ("b.txt", "secret")], isNew: true, isLocked: true)]
        for archive in archives {
            let (outcome, asked) = extract(archive)
            XCTAssertEqual(outcome.label, "실패", archive.lastPathComponent)
            XCTAssertTrue(report([outcome])?.details.contains("암호가 걸려 있습니다") == true, report([outcome])?.details ?? "nothing")
            XCTAssertTrue(asked.isEmpty, "a password would not help")
        }
        XCTAssertEqual(names(root), ["a.7z", "b.rar", "c.rar"])
    }

    /// Such as a web page that was saved under the name of the download.
    func testAFileThatIsNotCompressedLeavesNoEmptyOne() throws {
        for name in ["data.csv.gz", "data.csv.bz2"] { XCTAssertEqual(extract(try file(name, "<html>")).outcome.label, "실패", name) }
        XCTAssertEqual(names(root), ["data.csv.bz2", "data.csv.gz"])
    }

    func testTwoWaysToWriteHangulInATarAreNotLostWithoutAWord() throws {
        try file("1", "one")
        try file("2", "two")
        let escaped = { (name: String) in name.utf8.map { String(format: "\\%03o", $0) }.joined() }
        let names = ["보고서", "보고서".decomposedStringWithCanonicalMapping].map(escaped)
        try file("list", "#mtree\nn type=dir mode=0755\nn/\(names[0]) type=file mode=0644 contents=1\nn/\(names[1]) type=file mode=0644 contents=2\n")
        try run(["/usr/bin/env", "LC_ALL=en_US.UTF-8", "/usr/bin/bsdtar", "--format", "gnutar", "-cf", "a.tar", "@list"])
        let details = report([extract(root.appendingPathComponent("a.tar")).outcome])?.details ?? "nothing"
        XCTAssertTrue(details.contains("n/보고서 (2개)"), details)
    }

    /// Foundation does not mention names that begin with `._`, whether a Mac left them there or someone chose them.
    func testAnItemWithAStrangeNameIsPackedAndUnpacked() throws {
        let photo = try file("앨범/photo.jpg")
        XCTAssertEqual(setxattr(photo.path, "com.example.tag", "v", 1, 0, 0), 0)
        let left = photo.deletingLastPathComponent().appendingPathComponent("._photo.jpg")
        XCTAssertEqual(copyfile(photo.path, left.path, nil, copyfile_flags_t(COPYFILE_PACK | COPYFILE_XATTR)), 0)
        XCTAssertTrue(isAppleDouble(left.path))
        try file("앨범/._settings", "mine")
        let album = photo.deletingLastPathComponent()
        let zip = try XCTUnwrap(ops().compress([album], job: FileJob()).destination)
        XCTAssertEqual(tree(extract(zip).outcome.destination), ["._settings", "photo.jpg"], "what a Mac keeps beside a photo is not in there")
        try run(["/usr/bin/zip", "-q", "-j", "two.zip", "앨범/photo.jpg", "앨범/._settings"])
        let unpacked = extract(root.appendingPathComponent("two.zip")).outcome.destination
        XCTAssertEqual(unpacked?.lastPathComponent, "two", "there are two items in it")
        XCTAssertEqual(unpacked.flatMap { text($0.appendingPathComponent("._settings")) }, "mine")
    }
}
