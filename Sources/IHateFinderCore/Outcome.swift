import Foundation

/// A failure the user can act on: what happened and where surviving items are.
public struct Problem: Error, Equatable, Sendable, LocalizedError {
    public let message: String
    public let keep: [URL]

    public init(_ message: String, keep: [URL] = []) {
        self.message = message
        self.keep = keep
    }

    public init(_ error: Error) {
        self = error as? Problem ?? Problem(error.localizedDescription)
    }

    /// Nil when there is nothing to report.
    init?(merging problems: [Problem]) {
        guard !problems.isEmpty else { return nil }
        self.init(problems.map(\.message).joined(separator: "\n"), keep: problems.flatMap(\.keep))
    }

    public var errorDescription: String? { message }
}

struct Cancelled: LocalizedError {
    var errorDescription: String? { "작업을 취소했습니다." }
}

/// A path and the identity of the item an operation left there.
public struct Mark: Equatable, Sendable {
    public let url: URL
    let id: FileID?

    init(_ url: URL) {
        self.url = url
        id = FileID(url)
    }
}

/// One inverse action. A record's steps are undone last to first, and only into empty places.
public enum UndoStep: Equatable, Sendable {
    /// Send a created or copied item to the Trash.
    case trash(Mark)
    /// Move an item back where it came from, including out of the Trash.
    case move(Mark, back: URL)

    var mark: Mark {
        switch self {
        case let .trash(mark), let .move(mark, _): mark
        }
    }

    /// The item this step would change.
    public var item: URL { mark.url }
}

/// What happened to one item of an operation.
public enum Outcome: Equatable, Sendable {
    case done(URL, to: URL, undo: [UndoStep], warning: Problem? = nil)
    case skipped(URL, reason: String? = nil)
    /// Nothing changed because the place is taken or gone; `retry` can be undone again later.
    case blocked(URL, reason: String, retry: UndoStep)
    case failed(URL, Problem)
    case cancelled(URL)
    case unprocessed(URL)

    public var source: URL {
        switch self {
        case .done(let url, _, _, _), .skipped(let url, _), .blocked(let url, _, _),
             .failed(let url, _), .cancelled(let url), .unprocessed(let url): url
        }
    }

    public var label: String {
        switch self {
        case .done: "완료"
        case .skipped, .blocked: "건너뜀"
        case .failed: "실패"
        case .cancelled: "취소"
        case .unprocessed: "미처리"
        }
    }

    public var undo: [UndoStep] {
        guard case .done(_, _, let steps, _) = self else { return [] }
        return steps
    }

    public var retry: UndoStep? {
        guard case .blocked(_, _, let step) = self else { return nil }
        return step
    }

    /// Where a finished item ended up.
    public var destination: URL? {
        guard case .done(_, let url, _, _) = self else { return nil }
        return url
    }

    /// Succeeded with nothing to tell the user.
    var isClean: Bool {
        if case .done(_, _, _, nil) = self { true } else { false }
    }

    /// Lines worth showing the user about this item.
    var details: [String] {
        switch self {
        case .done(_, _, _, nil), .cancelled, .unprocessed: []
        case let .done(_, to, _, warning?): ["대상: \(to.path)", warning.message] + warning.keep.map(\.path)
        case .skipped(_, let reason): reason.map { [$0] } ?? []
        case .blocked(_, let reason, _): [reason]
        case .failed(_, let problem): [problem.message] + problem.keep.map(\.path)
        }
    }
}

/// Summary and per-item details for a result dialog; nil when every item simply succeeded.
public func report(_ outcomes: [Outcome]) -> (summary: String, details: String)? {
    let notes = outcomes.filter { !$0.isClean }.map { (["[\($0.label)] \($0.source.path)"] + $0.details).joined(separator: "\n") }
    guard !notes.isEmpty else { return nil }
    let counts = ["완료", "건너뜀", "실패", "취소", "미처리"].compactMap { label in
        let count = outcomes.filter { $0.label == label }.count
        return count == 0 ? nil : "\(label) \(count)"
    }
    return (counts.joined(separator: " · "), notes.joined(separator: "\n\n"))
}

/// Cancellation and throttled progress for one running operation. Thread-safe.
public final class FileJob: @unchecked Sendable {
    public enum Phase: Equatable, Sendable {
        case preparing
        case copying(Int64, of: Int64?)
        case committing
    }

    public struct Progress: Equatable, Sendable {
        public let file: URL
        public let item: Int
        public let total: Int
        public let phase: Phase
    }

    private let lock = NSLock()
    private let onProgress: @Sendable (Progress) -> Void
    private var cancelled = false
    private var current = Progress(file: URL(fileURLWithPath: "/"), item: 0, total: 1, phase: .preparing)
    private var lastSent = -Double.infinity
    private let interval: Double

    public init(interval: Double = 0.1, onProgress: @escaping @Sendable (Progress) -> Void = { _ in }) {
        self.interval = interval
        self.onProgress = onProgress
    }

    public var isCancelled: Bool { lock.withLock { cancelled } }

    public func cancel() { lock.withLock { cancelled = true } }

    func check() throws {
        if isCancelled { throw Cancelled() }
    }

    func start(_ file: URL, item: Int, of total: Int) {
        current = Progress(file: file, item: item, total: total, phase: .preparing)
        phase(.preparing)
    }

    /// Byte samples for the same file are sent at most every 0.1 s, except the last one.
    func phase(_ phase: Phase, file: URL? = nil) {
        let next = Progress(file: file ?? current.file, item: current.item, total: current.total, phase: phase)
        let now = ProcessInfo.processInfo.systemUptime
        if case let .copying(bytes, total) = phase, case .copying = current.phase,
           next.file == current.file, bytes != total, now - lastSent < interval { return }
        current = next
        lastSent = now
        onProgress(next)
    }
}
