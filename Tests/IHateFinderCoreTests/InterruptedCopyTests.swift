import Foundation
import XCTest
@testable import IHateFinderCore

final class InterruptedCopyTests: TempTestCase {
    private enum Interruption: Sendable {
        case failure(POSIXErrorCode, stopsBatch: Bool)
        case cancellation

        var stopsBatch: Bool {
            switch self {
            case .failure(_, let stopsBatch): stopsBatch
            case .cancellation: true
            }
        }

        func interrupt(_ job: FileJob) throws {
            switch self {
            case .failure(let code, _): throw POSIXError(code)
            case .cancellation:
                // Cancellation can arrive as the copier returns. Transfer must still check before committing.
                job.cancel()
            }
        }
    }

    func testPartialReplacementPreservesTheOldFileAndStopsOnlyForSharedFailures() throws {
        let cases: [(POSIXErrorCode, stopsBatch: Bool)] = [
            (.ENOSPC, true), (.EACCES, false), (.EIO, false),
            (.ENOENT, false), (.EROFS, true), (.ENODEV, true),
        ]
        for (code, stopsBatch) in cases {
            try checkInterruptedCopy(.failure(code, stopsBatch: stopsBatch), in: "error-\(code.rawValue)")
        }
    }

    func testCancellingAfterAPartialWritePreservesTheReplacementTargetAndStopsTheBatch() throws {
        try checkInterruptedCopy(.cancellation, in: "cancel")
    }

    private func checkInterruptedCopy(_ interruption: Interruption, in scenario: String) throws {
        let source = try file("\(scenario)/src/report.txt", "incoming report")
        let existing = try file("\(scenario)/dest/report.txt", "old report")
        let earlier = try file("\(scenario)/src/earlier.txt", "already complete")
        let later = try file("\(scenario)/src/later.txt", "later copy")
        let unrelated = try file("\(scenario)/dest/unrelated.txt", "leave this alone")
        let dest = existing.deletingLastPathComponent()
        let old = Mark(existing)
        let untouched = Mark(unrelated)
        let saved = Held<[String: Int32]>([:])
        var copying = ops()
        copying.clone = false
        copying.stages = StageLog { saved.value = $0 }
        let copy = copying.copy
        copying.copy = { from, incoming, clone, job in
            guard from == source else { return try copy(from, incoming, clone, job) }
            try Data("incoming".utf8).write(to: incoming)
            XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "old report")
            XCTAssertTrue(old.isCurrent)
            XCTAssertEqual(Set(saved.value.keys), [incoming.deletingLastPathComponent().path])
            try interruption.interrupt(job)
        }

        let outcomes = copying.transfer([earlier, source, later], to: dest, move: false, job: FileJob(), resolve: { _, _ in .replace })

        try checkResults(outcomes, from: [earlier, source, later], interruptedBy: interruption)
        XCTAssertEqual([earlier, source, later].map(text), ["already complete", "incoming report", "later copy"])
        XCTAssertEqual(text(existing), "old report")
        XCTAssertTrue(old.isCurrent)
        XCTAssertEqual(text(unrelated), "leave this alone")
        XCTAssertTrue(untouched.isCurrent)
        let firstTarget = dest.appendingPathComponent("earlier.txt")
        let lastTarget = dest.appendingPathComponent("later.txt")
        XCTAssertEqual(outcomes.map(\.destination?.path), [firstTarget.path, nil, interruption.stopsBatch ? nil : lastTarget.path])
        XCTAssertEqual(text(firstTarget), "already complete")
        XCTAssertEqual(text(lastTarget), interruption.stopsBatch ? nil : "later copy")
        let expected = interruption.stopsBatch ? ["earlier.txt", "report.txt", "unrelated.txt"] : ["earlier.txt", "later.txt", "report.txt", "unrelated.txt"]
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dest.path).sorted(), expected)
        XCTAssertEqual(saved.value, [:])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: bin.path), [])
    }

    private func checkResults(_ outcomes: [Outcome], from sources: [URL], interruptedBy interruption: Interruption) throws {
        XCTAssertEqual(outcomes.map(\.source), sources)
        let current = try XCTUnwrap(outcomes.dropFirst().first)
        switch interruption {
        case let .failure(code, stopsBatch):
            guard case .failed(_, let problem) = current else { return XCTFail("Expected failure, got \(current)") }
            XCTAssertEqual(problem.message, Problem.text(code.rawValue))
            XCTAssertEqual(problem.endsAll, stopsBatch)
            XCTAssertEqual(problem.keep, [])
            XCTAssertEqual(current.undo, [])
        case .cancellation:
            XCTAssertEqual(current, .cancelled(sources[1]))
        }
        if interruption.stopsBatch {
            XCTAssertEqual(outcomes.last, .unprocessed(sources[2]))
        }
    }
}
