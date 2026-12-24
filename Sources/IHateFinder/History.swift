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

    func last(_ direction: Direction) -> Entry? { entries[direction]?.last }

    /// Something new was done, so what had been undone before can no longer be done again.
    func record(_ entry: Entry) {
        push(entry, direction: .undo)
        entries[.redo]?.removeAll { $0.id < entry.id }
    }

    /// Keeps the newest 50, in the order they were asked for: a long copy ends after things that were asked for later.
    func push(_ entry: Entry, direction: Direction) {
        var stack = entries[direction] ?? []
        stack.insert(entry, at: (stack.lastIndex { $0.id < entry.id } ?? -1) + 1)
        entries[direction] = stack.suffix(50)
    }

    func drop(_ id: Int, _ direction: Direction) { entries[direction]?.removeAll { $0.id == id } }

    /// What the operations of this session did, which says where the items they moved came from.
    var steps: [UndoStep] { (entries[.undo] ?? []).flatMap(\.steps) }
}
