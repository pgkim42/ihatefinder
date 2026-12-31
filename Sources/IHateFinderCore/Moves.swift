import Foundation

/// Where things went in the course of file operations, in the order it happened. Names can go round in a circle, and a folder can get another
/// name right after something in it did.
public struct Moves: Sendable {
    /// What left a path, and how many moves there had been by then.
    private var steps: [String: [(turn: Int, place: URL)]] = [:]
    private var turns = 0
    /// How deep the uppermost of those paths lies. No folder above that has moved, which saves most of the work with very many items.
    private var top = Int.max

    public init() {}

    public var isEmpty: Bool { steps.isEmpty }

    /// What was only copied is still where it was. `isGone` tells of those that left without a way back.
    public mutating func add(_ outcomes: [Outcome], isGone: (URL) -> Bool = { _ in false }) {
        for case let .done(source, place, undo, _) in outcomes where undo.contains(where: { $0.origin == source }) || isGone(source) {
            let path = source.standardizedFileURL.path
            steps[path, default: []].append((turns, place))
            (turns, top) = (turns + 1, min(top, Self.depth(of: path)))
        }
    }

    /// Where an item is now, if it or a folder it is in went somewhere else.
    public func place(of url: URL) -> URL? {
        guard !isEmpty else { return nil }
        var (place, turn): (URL?, Int) = (nil, -1)
        while let next = move(of: place ?? url, after: turn) { (turn, place) = next }
        return place
    }

    /// Hangul can be written in more than one way, so the length of a path says nothing.
    private static func depth(of path: String) -> Int { path.utf8.count { $0 == UInt8(ascii: "/") } }

    private func move(of url: URL, after turn: Int) -> (turn: Int, place: URL)? {
        var found: (turn: Int, place: URL)?
        let whole = url.path
        var (path, depth) = (whole[...], Self.depth(of: whole))
        while depth >= top {
            if let step = steps[String(path)]?.first(where: { $0.turn > turn }), step.turn < found?.turn ?? .max {
                // A combining mark at the start of a name can share a Character with the slash.
                let inside = whole[path.endIndex...].unicodeScalars.dropFirst()
                found = (step.turn, inside.isEmpty ? step.place : step.place.appendingPathComponent(String(inside)))
            }
            path = path[..<(path.utf8.lastIndex(of: UInt8(ascii: "/")) ?? path.startIndex)]
            depth -= 1
        }
        return found
    }
}
