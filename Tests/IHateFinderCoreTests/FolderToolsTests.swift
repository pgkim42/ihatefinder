import XCTest
@testable import IHateFinderCore

/// Measuring what is in folders.
final class FolderToolsTests: TempTestCase {
    // MARK: Measuring

    func testMeasuringCountsEverythingOnceWithoutFollowingLinks() throws {
        let folder = try folder("m")
        try file("m/a.txt", "12345")
        try file("m/.hidden", "1")
        try file("m/App.app/Contents/b", "123")
        let locked = try self.folder("m/locked")
        try fm.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: root)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let sum = try IHateFinderCore.measure([folder, folder.appendingPathComponent("a.txt")], job: FileJob())
        let link = Int64(root.path.utf8.count)
        XCTAssertEqual([sum.files, sum.folders, sum.unreadable], [5, 4, 1])
        XCTAssertEqual(sum.bytes, 5 + 1 + 3 + 5 + link)
        let job = FileJob()
        job.cancel()
        XCTAssertThrowsError(try IHateFinderCore.measure([folder], job: job))
    }
}
