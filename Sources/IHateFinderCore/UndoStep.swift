import Foundation

/// One inverse action. A record's steps are undone last to first, and only into empty places.
public enum UndoStep: Equatable, Sendable {
    /// The parent may move away and a different folder may take exactly its name.
    public struct Home: Equatable, Sendable {
        public let url: URL
        var parent: FileID?

        init(_ url: URL) {
            self.url = url
            parent = FileID(url.deletingLastPathComponent().real)
        }

        var isCurrent: Bool { parent != nil && parent == FileID(url.deletingLastPathComponent().real) }
    }

    /// Some volumes round timestamps on write. Only allow the difference observed at copy time.
    public struct CopyDates: Equatable, Sendable {
        private let source: timespec
        private let copy: timespec

        init?(_ source: URL, _ copy: URL) {
            guard let before = try? Stat(source.path), !before.isDirectory, !before.isLink,
                  let after = try? Stat(copy.path) else { return nil }
            self.source = before.raw.st_mtimespec
            self.copy = after.raw.st_mtimespec
        }

        func matches(_ source: timespec, _ copy: timespec) -> Bool {
            self.source.tv_sec == source.tv_sec && self.source.tv_nsec == source.tv_nsec &&
                self.copy.tv_sec == copy.tv_sec && self.copy.tv_nsec == copy.tv_nsec
        }

        public static func == (lhs: Self, rhs: Self) -> Bool { lhs.matches(rhs.source, rhs.copy) }
    }

    /// Send a created or copied item to the Trash. A new folder only while there is nothing in it that would go along,
    /// and the copy of a move that went wrong only while the original is there.
    case trash(Mark, ifEmpty: Bool = false, whileThere: URL? = nil)
    /// Move an item back where it came from, including out of the Trash.
    case move(Mark, to: Home)
    /// Take back a move to another disk. Its original is in the Trash and comes out again, unless the copy was changed since.
    case restore(Mark, original: Mark, to: Home, dates: CopyDates?)

    static func move(_ mark: Mark, back: URL) -> Self {
        .move(mark, to: Home(back))
    }

    var mark: Mark {
        switch self {
        case let .trash(mark, _, _), let .move(mark, _), let .restore(mark, _, _, _): mark
        }
    }

    /// The item this step would change.
    public var item: URL { mark.url }

    /// Where the item was before.
    public var origin: URL? { home?.url }

    var home: Home? {
        switch self {
        case .trash: nil
        case let .move(_, back), let .restore(_, _, back, _): back
        }
    }

    /// A parent restored by copying rather than renaming has a new identity, including on retry.
    func following(_ restored: [String: (before: FileID, after: FileID)]) -> Self {
        guard !restored.isEmpty, var home, let change = restored[home.url.deletingLastPathComponent().path],
              home.parent == change.before else { return self }
        home.parent = change.after
        switch self {
        case .trash: return self
        case let .move(mark, _): return .move(mark, to: home)
        case let .restore(copy, original, _, dates): return .restore(copy, original: original, to: home, dates: dates)
        }
    }
}
