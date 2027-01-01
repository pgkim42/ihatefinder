import Foundation
import SafetySupport
import XCTest
@testable import IHateFinderCore

final class TransferPropertyTests: TempTestCase {
    private struct Input: Codable {
        let originalTree: GeneratedTree
        let reduced: TransferExample
    }

    private struct Violation {
        enum Rule: String {
            case outcome = "Reported result matches the requested operation and interruption"
            case source = "Source unchanged unless successfully moved"
            case destination = "Destination matches the full source tree"
            case original = "Old target preserved in place or in the test Trash"
            case neighbor = "Unrelated file unchanged"
            case trash = "Only the replaced item enters the Trash"
            case stage = "No unfinished entries"
            case io = "Fixture and result trees are readable"
        }
        let rule: Rule
        let detail: String
    }

    func testGeneratedTransfersPreserveEveryUnchangedEntry() throws {
        if let input = try SafetyRun.load(Input.self, suite: "transfer") {
            if let failure = try runExample(input.reduced) { XCTFail("\(failure.rule): \(failure.detail)") }
            return
        }
        let batch = try TransferBatch()
        for offset in 0..<batch.count {
            let seed = batch.start &+ UInt64(offset)
            var example = TransferExample(seed: seed, stress: batch.stress)
            guard var failure = evaluate(example) else { continue }
            let original = example.tree
            // Recreate every candidate on a fresh disk tree. A different failure is not a reduction.
            var index = 0
            while index < example.tree.leaves.count {
                var candidate = example
                candidate.tree.leaves.remove(at: index)
                if let smaller = evaluate(candidate), smaller.rule == failure.rule {
                    example = candidate
                    failure = smaller
                    index = 0
                } else {
                    index += 1
                }
            }
            let record = Input(originalTree: original, reduced: example)
            let error = SafetyFailure(rule: "\(failure.rule)", expected: failure.rule.rawValue, actual: failure.detail)
            _ = try SafetyRun.save(suite: "transfer", seed: seed, input: record, failure: error)
            XCTFail("seed=\(seed) \(failure.rule): \(failure.detail)")
            return
        }
    }

    private func evaluate(_ example: TransferExample) -> Violation? {
        do {
            return try runExample(example)
        } catch { return Violation(rule: .io, detail: "\(error)") }
    }

    private func runExample(_ example: TransferExample) throws -> Violation? {
        let name = UUID().uuidString
        let base = try folder(name)
        defer {
            loosen(base)
            do { try fm.removeItem(at: base) } catch { XCTFail("Could not remove \(base): \(error)") }
        }
        let source = try folder("\(name)/src/자료")
        try example.tree.create(at: source)
        let dest = try folder("\(name)/dest")
        let neighbor = try file("\(name)/dest/unrelated", example.neighbor)
        let before = try TreeReading(source)
        let untouched = try TreeReading(neighbor)
        let existing = dest.appendingPathComponent("자료", isDirectory: true)
        let old = try example.conflict.map { _ in
            try file("\(name)/dest/자료/old", example.original)
            return try TreeReading(existing)
        }
        let trash = try folder("\(name)/bin")
        var worker = ops()
        worker.trashFolder = trash
        worker.trash = binTrash(trash)
        try example.configure(&worker, destination: dest)
        let answer = Answer(example.conflict ?? .skip)
        let results = worker.transfer([source], to: dest, move: example.move, job: FileJob(), resolve: answer.resolve)
        let completed = example.conflict != .skip && example.fault == .none
        let keepBoth = example.conflict == .keepBoth
        let target = keepBoth ? dest.appendingPathComponent("자료 (1)", isDirectory: true) : existing
        guard results.count == 1, results.first?.source == source, answer.asked.count == (old == nil ? 0 : 1),
              matches(results[0], example, target) else {
            return Violation(rule: .outcome, detail: "\(results), conflicts=\(answer.asked)")
        }
        if let failure = try checkSource(source, before, moved: example.move && completed) { return failure }
        if completed, let diff = difference(target, before, identity: example.move) { return Violation(rule: .destination, detail: diff) }
        if let diff = difference(neighbor, untouched) { return Violation(rule: .neighbor, detail: diff) }
        let expected = expectedNames(example, completed: completed)
        let names = try fm.contentsOfDirectory(atPath: dest.path).sorted()
        if names != expected { return Violation(rule: .stage, detail: "Expected \(expected), found \(names)") }
        let entries = try fm.contentsOfDirectory(atPath: trash.path)
        let replaced = completed && example.conflict == .replace
        if entries.count != (replaced ? 1 : 0) { return Violation(rule: .trash, detail: "Unexpected Trash: \(entries)") }
        return old.flatMap { tree in
            let retained = replaced ? trash.appendingPathComponent(entries[0]).appendingPathComponent("자료") : existing
            return difference(retained, tree).map { Violation(rule: .original, detail: $0) }
        }
    }

    private func expectedNames(_ example: TransferExample, completed: Bool) -> [String] {
        var names = ["unrelated"]
        if completed || example.conflict != nil { names.append("자료") }
        if completed && example.conflict == .keepBoth { names.append("자료 (1)") }
        return names
    }

    private func matches(_ outcome: Outcome, _ example: TransferExample, _ target: URL) -> Bool {
        switch (outcome, example.fault) {
        case (.skipped, .none): example.conflict == .skip
        case let (.done(_, url, _, nil), .none): example.conflict != .skip && url.path == target.path
        case (.cancelled, .cancelAfterCopy): true
        case let (.failed(_, problem), .failBeforeInstall): problem.keep.isEmpty && problem.message.contains(Problem.text(EIO))
        default: false
        }
    }

    private func checkSource(_ source: URL, _ before: TreeReading, moved: Bool) throws -> Violation? {
        if !moved { return difference(source, before).map { Violation(rule: .source, detail: $0) } }
        let left = try fm.contentsOfDirectory(atPath: source.deletingLastPathComponent().path)
        return left.isEmpty ? nil : Violation(rule: .source, detail: "Source left behind: \(left)")
    }

    private func difference(_ url: URL, _ before: TreeReading, identity: Bool = true) -> String? {
        do {
            return try TreeReading(url).difference(from: before, preservingIdentity: identity)
        } catch { return "Cannot read \(url.path): \(error)" }
    }
}
