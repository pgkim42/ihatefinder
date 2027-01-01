import Foundation
@testable import IHateFinderCore

/// All paths are relative to a new TempTestCase. Only the generated leaves choose filenames.
struct TransferExample: Codable {
    enum Action: String, Codable { case copy, clone, move }
    enum Collision: String, Codable {
        case absent, skip, keepBoth, replace

        var response: Conflict? {
            switch self {
            case .absent: nil
            case .skip: .skip
            case .keepBoth: .keepBoth
            case .replace: .replace
            }
        }
    }

    enum Fault: String, Codable { case none, cancelAfterCopy, failBeforeInstall }

    var tree: GeneratedTree
    let neighbor: String
    let original: String
    let action: Action
    let collision: Collision
    let fault: Fault
    var move: Bool { action == .move }
    var conflict: Conflict? { collision.response }

    init(seed: UInt64, stress: Bool) {
        tree = GeneratedTree(seed: seed)
        neighbor = "neighbor"
        original = "original"
        action = seed & 4 != 0 ? .move : (seed & 8 != 0 ? .clone : .copy)
        collision = [Collision.absent, .skip, .keepBoth, .replace][Int(seed % 4)]
        if stress && action != .move && collision != .skip {
            fault = [Fault.none, .none, .cancelAfterCopy, .failBeforeInstall][Int(seed >> 4 & 3)]
        } else {
            fault = .none
        }
    }

    func configure(_ ops: inout FileOps, destination: URL) throws {
        ops.clone = action == .clone
        guard fault != .none else { return }
        guard !move, collision != .skip else { throw CocoaError(.fileReadCorruptFile) }
        switch fault {
        case .none: break
        case .cancelAfterCopy:
            let copy = ops.copy
            ops.copy = { from, to, clone, job in
                try copy(from, to, clone, job)
                job.cancel()
            }
        case .failBeforeInstall:
            let real = ops
            ops.moveAtCommit = { from, to in
                if from.lastPathComponent == "new", to.deletingLastPathComponent().path == destination.path {
                    throw POSIXError(.EIO)
                }
                try real.moveItem(from, to: to)
            }
        }
    }
}

struct TransferBatch {
    let count: Int
    let start: UInt64
    let stress: Bool

    init() throws {
        let env = ProcessInfo.processInfo.environment
        guard let requested = env["IHF_SAFETY_COUNT"] else {
            (count, start, stress) = (24, 0, false)
            return
        }
        guard let total = Int(requested), (1...1_000_000).contains(total) else { throw CocoaError(.fileReadCorruptFile) }
        count = total
        stress = true
        if let value = env["IHF_SAFETY_SEED"], !value.isEmpty {
            guard let seed = UInt64(value) else { throw CocoaError(.fileReadCorruptFile) }
            start = seed
        } else {
            start = UInt64.random(in: .min ... .max)
        }
        FileHandle.standardError.write(Data("Safety stress: count=\(count) seed=\(start)\n".utf8))
    }
}
