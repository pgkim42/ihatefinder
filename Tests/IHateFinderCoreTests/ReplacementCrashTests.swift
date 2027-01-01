import Darwin
import Foundation
import XCTest
@testable import IHateFinderCore

final class ReplacementCrashTests: XCTestCase {
    private let fm = FileManager.default

    func testRestartRestoresOnlyVacantDestinations() throws {
        let environment = ProcessInfo.processInfo.environment
        if let token = environment["IHF_REPLACEMENT_CHILD"] {
            let id = try XCTUnwrap(UUID(uuidString: token))
            try interruptReplacement(in: directory(id), store: Store(try defaults(id)))
            return
        }
        for occupied in [false, true] {
            try restart(occupied: occupied)
        }
    }

    private func directory(_ id: UUID) -> URL {
        fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("ihf-\(id)", isDirectory: true)
    }

    private func defaults(_ id: UUID) throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: "ihf-replacement-\(id)"))
    }

    private func operations(_ root: URL, store: Store) -> FileOps {
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        var ops = FileOps(trash: binTrash(bin))
        ops.trashFolder = bin
        ops.otherTrashes = { [] }
        ops.stages = StageLog(store.unfinishedCopies) { store.unfinishedCopies = $0 }
        return ops
    }

    private func interruptReplacement(in root: URL, store: Store) throws {
        let dest = root.appendingPathComponent("dest", isDirectory: true)
        let target = dest.appendingPathComponent("report.pdf")
        let original = operations(root, store: store)
        var writer = original
        writer.moveAtCommit = { from, to in
            try original.moveItem(from, to: to)
            // Stop in the writer itself, before any parent can wait for defaults to propagate.
            if from.path == target.path { raise(SIGKILL) }
        }
        let source = root.appendingPathComponent("report.pdf")
        let results = writer.transfer([source], to: dest, move: false, job: FileJob(), resolve: Answer(.replace).resolve)
        XCTFail("Expected the writer to be killed after moving the old file: \(results)")
    }

    private func runWriter(_ id: UUID) throws -> Int32 {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        let method = "\(NSStringFromClass(Self.self))/testRestartRestoresOnlyVacantDestinations"
        child.arguments = ["xctest", "-XCTest", method, Bundle(for: Self.self).bundlePath]
        child.environment = ["IHF_REPLACEMENT_CHILD": id.uuidString, "TMPDIR": fm.temporaryDirectory.path]
        let stopped = expectation(description: "replacement writer exited")
        child.terminationHandler = { _ in stopped.fulfill() }
        try child.run()
        defer {
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
            child.waitUntilExit()
        }
        guard XCTWaiter.wait(for: [stopped], timeout: 15) == .completed else { throw POSIXError(.ETIMEDOUT) }
        XCTAssertEqual(child.terminationReason, .uncaughtSignal)
        XCTAssertEqual(child.terminationStatus, SIGKILL)
        return child.processIdentifier
    }

    private func restart(occupied: Bool) throws {
        let id = UUID()
        let root = directory(id)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            UserDefaults.standard.removePersistentDomain(forName: "ihf-replacement-\(id)")
            do { try fm.removeItem(at: root) } catch { XCTFail("\(error)") }
        }
        let dest = root.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: dest, withIntermediateDirectories: false)
        let source = root.appendingPathComponent("report.pdf")
        let target = dest.appendingPathComponent("report.pdf")
        let neighbor = dest.appendingPathComponent("other")
        try Data("new".utf8).write(to: source)
        try Data("old".utf8).write(to: target)
        try Data("unrelated".utf8).write(to: neighbor)

        let owner = try runWriter(id)
        let store = Store(try defaults(id))
        let entries = try fm.contentsOfDirectory(atPath: dest.path).filter { $0 != "other" }
        XCTAssertEqual(entries.count, 1)
        let stage = dest.appendingPathComponent(try XCTUnwrap(entries.first), isDirectory: true)
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        let saved = store.unfinishedCopies
        guard saved == [stage.path: owner] else { return XCTFail("Expected \(stage.path) owned by \(owner), got \(saved)") }
        let old = try XCTUnwrap(try fm.subpathsOfDirectory(atPath: stage.path).first { $0.hasSuffix("/report.pdf") })
        XCTAssertEqual(try Data(contentsOf: stage.appendingPathComponent(old)), Data("old".utf8))
        if occupied { try Data("external".utf8).write(to: target, options: .withoutOverwriting) }

        try verifyRecovery(in: root, store: store, occupied: occupied)
    }

    private func verifyRecovery(in root: URL, store: Store, occupied: Bool) throws {
        let ops = operations(root, store: store)
        let dest = root.appendingPathComponent("dest")
        let source = root.appendingPathComponent("report.pdf")
        let target = dest.appendingPathComponent("report.pdf")
        let neighbor = dest.appendingPathComponent("other")
        for _ in 0..<2 {
            ops.cleanUp()
            XCTAssertEqual(try Data(contentsOf: source), Data("new".utf8))
            XCTAssertEqual(try Data(contentsOf: target), Data((occupied ? "external" : "old").utf8))
            XCTAssertEqual(try Data(contentsOf: neighbor), Data("unrelated".utf8))
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: dest.path).sorted(), ["other", "report.pdf"])
            XCTAssertEqual(store.unfinishedCopies, [:])
            if occupied {
                let paths = try fm.subpathsOfDirectory(atPath: ops.trashFolder.path).filter { $0.hasSuffix("/report.pdf") }
                XCTAssertEqual(paths.count, 1)
                let kept = ops.trashFolder.appendingPathComponent(try XCTUnwrap(paths.first))
                XCTAssertEqual(try Data(contentsOf: kept), Data("old".utf8))
            }
        }
    }
}
