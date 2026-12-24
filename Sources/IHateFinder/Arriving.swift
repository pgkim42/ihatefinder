import AppKit
import IHateFinderCore

/// What a pane knows while someone has asked for another place that is not on screen yet. Finding it can take as long as reading it, as with a
/// disk that sleeps.
struct Way {
    /// How many places have been asked for. Each goes by its number.
    private var count = 0
    /// Those that still have to be found. Only the last one counts, unless it turns out to be no place at all.
    private var lookups: [(number: Int, isLong: Bool)] = []
    /// The one that has been found, while the pane goes on from there. It can be a server, which then has to be found itself.
    fileprivate var found: Int?
    /// The one that is being read, or was read last.
    private var coming = 0
    /// The one that someone typed words for, because it was to be on screen next.
    fileprivate var aim: Int?
    /// What the folder on screen looked like before that.
    fileprivate(set) var behind: BrowserSession.View?

    var isLooking: Bool { !lookups.isEmpty }
    /// Whether the one looked for comes next. People go on where they are until a server has answered, which can take a minute.
    fileprivate var isNear: Bool { lookups.last?.isLong == false }
    /// The one that will be on screen next.
    fileprivate var next: Int { (isNear ? lookups.last?.number : nil) ?? coming }

    private mutating func number() -> Int {
        if found == nil { count += 1 }
        return found ?? count
    }

    fileprivate mutating func begin(isLong: Bool) -> Int {
        let number = number()
        lookups.append((number, isLong))
        return number
    }

    /// False when it was called off, or when another one was asked for later.
    fileprivate mutating func find(_ number: Int) -> Bool {
        defer { lookups.removeAll { $0.number == number } }
        guard lookups.last?.number == number else { return false }
        found = number
        return true
    }

    fileprivate mutating func callOff() { lookups = [] }

    /// Someone goes to another folder. Returns what the one on screen looked like before words were typed that are not about it.
    mutating func leave() -> BrowserSession.View? {
        (coming, lookups) = (number(), [])
        return behind
    }

    /// The next folder is about to be on screen, and looks like this by itself. True when it shows the words: they were typed for it, or for a
    /// place that still has to be found and gets them then.
    mutating func arrive(at view: BrowserSession.View) -> Bool {
        guard aim != nil, aim == lookups.last?.number else { return end() }
        behind = view
        return true
    }

    /// The words go nowhere else any more. True when they were typed for what is on screen now, or for the place asked for last, which there is not.
    @discardableResult
    mutating func end() -> Bool {
        defer { (behind, aim) = (nil, nil) }
        return aim == count || aim == coming
    }
}

extension FilePaneController {
    var isOnTheWay: Bool { session.isNavigating || way.isNear }

    /// Finds a place off the main thread and goes on from there. Only the last one asked for counts, whichever is found first.
    func lookUp<Found: Sendable>(_ find: @escaping @Sendable () throws -> Found, then go: @escaping @MainActor (Result<Found, Error>) -> Void) {
        let arrive = setOut()
        background(find) { result in arrive { go(result) } }
    }

    /// For a place that is found in some other way. What this returns goes on from there, unless someone has asked for another one meanwhile.
    func setOut(isLong: Bool = false) -> @MainActor (_ go: () -> Void) -> Void {
        let number = way.begin(isLong: isLong)
        return { [weak self] go in
            guard let self, way.find(number) else { return }
            go()
            way.found = nil
            stayHere()
        }
    }

    /// A place that has not been found yet does not matter any more.
    func callOff() {
        guard way.isLooking else { return }
        way.callOff()
        stayHere()
        // It may still say there that a server is being connected to.
        updateStatus()
    }

    /// To be asked before the words of a filter or a search change: on the way they are meant for the next folder. True for the first of them.
    @discardableResult
    func looksAhead() -> Bool {
        guard isOnTheWay, way.aim != way.next else { return false }
        (way.behind, way.aim) = (way.behind ?? currentView, way.next)
        return true
    }

    /// When the way has led nowhere, the words are about the folder on screen after all. Without any for this it gets back what it had.
    func stayHere() {
        guard let behind = way.behind, !isOnTheWay, isUpToDate else { return }
        let isAhead = way.end()
        guard !isAhead || lens.words.isEmpty else { return }
        let chosen = selectedBeforeFilter.union(selectedURLs)
        switch behind.lens {
        // Someone is about to type, and the field stays open for that.
        case .all where isAhead: return
        case .all: setLens(.all)
        case .filter(let words): setLens(.filter(words))
        case .search(let query): return runSearch(query, restoring: behind)
        }
        showRows(selecting: chosen.isEmpty ? behind.selection : chosen, scroll: behind.scroll.map(Scroll.offset) ?? .top)
    }
}
