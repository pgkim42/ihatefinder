import Foundation
import XCTest
@testable import IHateFinderCore

final class ReplacementFailureTests: TempTestCase {
    private struct Replacement {
        let source: URL
        let target: URL
        let neighbor: URL
        let sourceID: FileID
        let oldID: FileID
        let neighborID: FileID

        var folder: URL { target.deletingLastPathComponent() }
    }

    private let neighborDate = Date(timeIntervalSince1970: 1_600_000_000)

    func testFailedInstallRestoresTheOriginalTarget() throws {
        let item = try replacement()
        let saved = Held<[String: Int32]>([:])
        var ops = loggedOps(saved)
        let displaced = injectInstallFailure(in: &ops, at: item.target)

        let outcomes = ops.transfer([item.source], to: item.folder, move: false, job: FileJob()) { _, _ in .replace }

        guard case let .failed(source, problem)? = outcomes.first else {
            return XCTFail("Expected a failed replacement, got \(outcomes)")
        }
        let old = try XCTUnwrap(displaced.value, "The real move aside must succeed before installation fails")
        XCTAssertEqual(source, item.source)
        XCTAssertEqual(report(outcomes)?.summary, "실패 1")
        XCTAssertTrue(problem.message.contains(Problem.text(EIO)))
        XCTAssertEqual(problem.keep, [])
        XCTAssertEqual(try Data(contentsOf: item.target), Data("old report".utf8))
        XCTAssertEqual(FileID(item.target), item.oldID)
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: item.folder.path).sorted(), ["neighbor.txt", "report.pdf"])
        XCTAssertEqual(saved.value, [:])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: bin.path), [])
        try assertUntouched(item)
    }

    func testFailedRestorationReportsTheSavedTargetAndCleanupCanRestoreIt() throws {
        let item = try replacement()
        let saved = Held<[String: Int32]>([:])
        var ops = loggedOps(saved)
        let displaced = injectInstallFailure(in: &ops, at: item.target, failRestore: true)

        let outcomes = ops.transfer([item.source], to: item.folder, move: false, job: FileJob()) { _, _ in .replace }

        guard case let .failed(source, problem)? = outcomes.first else {
            return XCTFail("Expected a failed replacement, got \(outcomes)")
        }
        let old = try XCTUnwrap(displaced.value)
        let result = try XCTUnwrap(report(outcomes))
        XCTAssertEqual(source, item.source)
        XCTAssertEqual(result.summary, "실패 1")
        XCTAssertTrue(problem.message.contains(Problem.text(EIO)))
        XCTAssertEqual(problem.keep.map(\.path), [old.path])
        XCTAssertTrue(result.details.components(separatedBy: "\n").contains(old.path))
        XCTAssertEqual(try Data(contentsOf: old), Data("old report".utf8))
        XCTAssertEqual(FileID(old), item.oldID)
        let entries = try fm.contentsOfDirectory(atPath: item.folder.path).filter { $0 != "neighbor.txt" }
        let stage = item.folder.appendingPathComponent(try XCTUnwrap(entries.first), isDirectory: true)
        XCTAssertEqual(entries.count, 1)
        XCTAssertFalse(fm.fileExists(atPath: item.target.path))
        XCTAssertTrue(old.path.hasPrefix(stage.path + "/"))
        XCTAssertEqual(saved.value, [stage.path: getpid()])
        try assertUntouched(item)

        for _ in 0..<2 {
            ops.cleanUp()
            XCTAssertEqual(try Data(contentsOf: item.target), Data("old report".utf8))
            XCTAssertEqual(FileID(item.target), item.oldID)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: item.folder.path).sorted(), ["neighbor.txt", "report.pdf"])
            XCTAssertEqual(saved.value, [:])
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: bin.path), [])
            try assertUntouched(item)
        }
    }

    func testCancellationAfterDisplacementFinishesTheReplacement() throws {
        let item = try replacement()
        let next = try file("source/next.txt", "next")
        let last = try file("source/last.txt", "last")
        let job = FileJob()
        let saved = Held<[String: Int32]>([:])
        let real = loggedOps(saved)
        var ops = real
        let target = item.target
        ops.moveAtCommit = { from, to in
            try real.moveItem(from, to: to)
            if from.path == target.path { job.cancel() }
        }

        let outcomes = ops.transfer([item.source, next, last], to: item.folder, move: false, job: job) { _, _ in .replace }

        XCTAssertTrue(job.isCancelled)
        XCTAssertEqual(outcomes.map(\.source), [item.source, next, last])
        XCTAssertEqual(Array(outcomes.dropFirst()), [.cancelled(next), .unprocessed(last)])
        guard case let .done(_, installed, _, warning)? = outcomes.first else {
            return XCTFail("The replacement had already committed to finishing, got \(outcomes)")
        }
        XCTAssertEqual(installed, item.target)
        XCTAssertNil(warning)
        XCTAssertEqual(try Data(contentsOf: installed), Data("incoming report".utf8))
        XCTAssertEqual(try Data(contentsOf: next), Data("next".utf8))
        XCTAssertEqual(try Data(contentsOf: last), Data("last".utf8))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: item.folder.path).sorted(), ["neighbor.txt", "report.pdf"])
        let paths = try fm.subpathsOfDirectory(atPath: bin.path)
        XCTAssertEqual(paths.count, 2, "One bin folder containing the old target")
        let old = bin.appendingPathComponent(try XCTUnwrap(paths.first { $0.hasSuffix("/report.pdf") }))
        XCTAssertEqual(try Data(contentsOf: old), Data("old report".utf8))
        XCTAssertEqual(FileID(old), item.oldID)
        XCTAssertEqual(saved.value, [:])
        try assertUntouched(item)
    }

    private func replacement() throws -> Replacement {
        let source = try file("source/report.pdf", "incoming report")
        let target = try file("destination/report.pdf", "old report")
        let neighbor = try file("destination/neighbor.txt", "unrelated")
        try fm.setAttributes([.posixPermissions: 0o640, .modificationDate: neighborDate], ofItemAtPath: neighbor.path)
        return Replacement(source: source, target: target, neighbor: neighbor,
                           sourceID: try XCTUnwrap(FileID(source)), oldID: try XCTUnwrap(FileID(target)),
                           neighborID: try XCTUnwrap(FileID(neighbor)))
    }

    private func loggedOps(_ saved: Held<[String: Int32]>) -> FileOps {
        var ops = ops()
        ops.stages = StageLog { saved.value = $0 }
        return ops
    }

    private func injectInstallFailure(in ops: inout FileOps, at target: URL, failRestore: Bool = false) -> Held<URL?> {
        let real = ops
        let displaced = Held<URL?>(nil)
        ops.moveAtCommit = { from, to in
            if to.path == target.path, let old = displaced.value {
                if from.path != old.path { throw POSIXError(.EIO) }
                if failRestore { throw POSIXError(.EACCES) }
            }
            try real.moveItem(from, to: to)
            if from.path == target.path { displaced.value = to }
        }
        return displaced
    }

    private func assertUntouched(_ item: Replacement, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try Data(contentsOf: item.source), Data("incoming report".utf8), file: file, line: line)
        XCTAssertEqual(FileID(item.source), item.sourceID, file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: item.neighbor), Data("unrelated".utf8), file: file, line: line)
        XCTAssertEqual(FileID(item.neighbor), item.neighborID, file: file, line: line)
        let attributes = try fm.attributesOfItem(atPath: item.neighbor.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o640, file: file, line: line)
        XCTAssertEqual(attributes[.modificationDate] as? Date, neighborDate, file: file, line: line)
    }
}
