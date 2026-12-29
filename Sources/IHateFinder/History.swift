import Foundation
import IHateFinderCore

/// File operations that can be undone, and undone ones that can be done again. Every window uses the same history,
/// so undoing always means the last thing that was done, wherever that was.
@MainActor
final class History {
    enum Direction {
        case undo, redo

        var title: String { self == .undo ? "실행 취소" : "다시 실행" }
        var opposite: Direction { self == .undo ? .redo : .undo }
    }

    struct Entry {
        /// The operation it comes from; later ones have higher numbers.
        let id: Int
        let title: String
        let steps: [UndoStep]
    }

    private var entries: [Direction: [Entry]] = [:]
    private var latestWork = Int.min

    func last(_ direction: Direction) -> Entry? { entries[direction]?.last }

    /// Something new was done, so what had been undone before can no longer be done again.
    func record(_ entry: Entry) {
        push(entry, direction: .undo)
        latestWork = max(latestWork, entry.id)
        entries[.redo]?.removeAll { $0.id < latestWork }
    }

    /// Keeps the newest 50, in the order they were asked for: a long copy ends after things that were asked for later.
    func push(_ entry: Entry, direction: Direction) {
        // An undo can finish after newer work has already cleared its redo.
        guard direction != .redo || entry.id >= latestWork else { return }
        var stack = entries[direction] ?? []
        stack.insert(entry, at: (stack.lastIndex { $0.id < entry.id } ?? -1) + 1)
        entries[direction] = stack.suffix(50)
    }

    func drop(_ id: Int, _ direction: Direction) { entries[direction]?.removeAll { $0.id == id } }
}
