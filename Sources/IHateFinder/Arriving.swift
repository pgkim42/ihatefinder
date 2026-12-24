import AppKit
import IHateFinderCore

/// What a pane knows while someone has asked for another place that is not on screen yet. Finding it can take as long as reading it, as with a
/// disk that sleeps.
struct Way {
    /// How many places have been asked for. Each goes by its number.
    private var count = 0
    /// Those that still have to be found. Only the last one counts, unless it turns out to be no place at all.
    private var lookups: [Int] = []

    var isLooking: Bool { !lookups.isEmpty }

    fileprivate mutating func begin() -> Int {
        count += 1
        lookups.append(count)
        return count
    }

    /// False when it was called off, or when another one was asked for later.
    fileprivate mutating func find(_ number: Int) -> Bool {
        defer { lookups.removeAll { $0 == number } }
        return lookups.last == number
    }

    mutating func callOff() { lookups = [] }
}

extension FilePaneController {
    /// Finds a place off the main thread and goes on from there. Only the last one asked for counts, whichever is found first.
    func lookUp<Found: Sendable>(_ find: @escaping @Sendable () throws -> Found, then go: @escaping @MainActor (Result<Found, Error>) -> Void) {
        let arrive = setOut()
        background(find) { result in arrive { go(result) } }
    }

    /// For a place that is found in some other way. What this returns goes on from there, unless someone has asked for another one meanwhile.
    func setOut() -> @MainActor (_ go: () -> Void) -> Void {
        let number = way.begin()
        return { [weak self] go in
            guard let self, way.find(number) else { return }
            go()
        }
    }

    /// A place that has not been found yet does not matter any more.
    func callOff() { way.callOff() }
}
