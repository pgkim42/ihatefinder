import Foundation
import XCTest
@testable import IHateFinderCore

final class VolumeRecoveryTests: TempTestCase {
    func testDisplacedFileWaitsForItsVolumeToReturn() throws {
        let image = root.appendingPathComponent("test.dmg")
        let name = "ihf-\(UUID())"
        let mount = URL(fileURLWithPath: "/Volumes/\(name)", isDirectory: true)
        try disk(["create", "-size", "32m", "-fs", "HFS+", "-volname", name, image.path])
        let saved = Held<[String: Int32]>([:])
        let target = mount.appendingPathComponent("report.pdf")
        try mounted(image, at: mount) {
            try Data("old".utf8).write(to: target, options: .withoutOverwriting)
            let stage = try Stage(beside: target, in: StageLog { saved.value = $0 })
            try fm.moveItem(at: target, to: stage.old)
            try Data("partial".utf8).write(to: stage.incoming)
        }
        let record = saved.value
        XCTAssertEqual(record.count, 1)
        var recovery = ops()
        recovery.stages = StageLog(record) { saved.value = $0 }
        recovery.cleanUp()
        XCTAssertEqual(saved.value, record)
        try mounted(image, at: mount) {
            XCTAssertFalse(fm.fileExists(atPath: target.path))
            recovery.cleanUp()
            XCTAssertEqual(try Data(contentsOf: target), Data("old".utf8))
            XCTAssertEqual(saved.value, [:])
            XCTAssertFalse(fm.fileExists(atPath: try XCTUnwrap(record.keys.first)))
        }
    }

    private func mounted(_ image: URL, at mount: URL, work: () throws -> Void) throws {
        guard !fm.fileExists(atPath: mount.path) else { throw POSIXError(.EEXIST) }
        try disk(["attach", "-nobrowse", "-mountpoint", mount.path, image.path])
        defer {
            do { try disk(["detach", mount.path]) } catch { XCTFail("Could not detach \(mount): \(error)") }
        }
        try work()
    }

    private func disk(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "hdiutil", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: arguments.joined(separator: " ")])
        }
    }
}
