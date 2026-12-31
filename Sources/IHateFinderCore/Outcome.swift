import Foundation

/// A failure the user can act on: what happened and where surviving items are.
public struct Problem: Error, Equatable, Sendable, LocalizedError {
    public let message: String
    public let keep: [URL]
    /// Nothing that follows can work either, because the disk is full, read-only or gone.
    public let endsAll: Bool
    /// Takes back what had been changed before it failed.
    var undo: [UndoStep] = []

    public init(_ message: String, keep: [URL] = [], endsAll: Bool = false) {
        self.message = message
        self.keep = keep
        self.endsAll = endsAll
    }

    public init(_ error: Error) {
        let (outer, inner) = (error as NSError, (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError)
        let code = [outer, inner].compactMap { $0 }.first { $0.domain == NSPOSIXErrorDomain }.map { Int32($0.code) }
        let text = outer.domain == NSPOSIXErrorDomain ? code.map(Self.text) : nil
        self = error as? Problem ?? Problem(text ?? error.localizedDescription, endsAll: code.map(Self.endsAll) ?? false)
    }

    /// What went wrong, without the names of files that only this app knows about.
    static func reason(_ error: Error) -> String {
        let errors = [error as NSError, (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError].compactMap { $0 }
        return errors.first { $0.domain == NSPOSIXErrorDomain }.map { text(Int32($0.code)) } ?? error.localizedDescription
    }

    static func endsAll(_ code: Int32) -> Bool {
        [ENOSPC, EDQUOT, EROFS, ENXIO, ENODEV].contains(code)
    }

    /// The system describes these in English whatever language it speaks.
    public static func text(_ code: Int32) -> String {
        switch code {
        case ENOSPC, EDQUOT: "디스크 공간이 부족합니다."
        case EROFS: "읽기만 할 수 있는 디스크입니다."
        case ENXIO, ENODEV: "디스크 연결이 끊겼습니다."
        case EACCES, EPERM: "접근 권한이 없거나 잠긴 항목입니다."
        case ENOENT: "항목이 없습니다."
        case EFBIG: "이 디스크에 담을 수 있는 가장 큰 파일보다 큽니다."
        case ENOTSUP: "이 종류의 항목은 복사할 수 없습니다."
        case ENAMETOOLONG: "이름이 너무 깁니다."
        case EIO: "디스크를 읽거나 쓰는 중에 오류가 났습니다."
        case EBUSY: "다른 앱이 사용하고 있습니다."
        case EEXIST: "같은 이름의 항목이 이미 있습니다."
        default: POSIXErrorCode(rawValue: code).map { POSIXError($0).localizedDescription } ?? "알 수 없는 오류(\(code))가 났습니다."
        }
    }

    /// Nil when there is nothing to report.
    init?(merging problems: [Problem]) {
        guard !problems.isEmpty else { return nil }
        self.init(problems.map(\.message).joined(separator: "\n"), keep: problems.flatMap(\.keep), endsAll: problems.contains(where: \.endsAll))
    }

    public var errorDescription: String? { message }
}

struct Cancelled: LocalizedError {
    var errorDescription: String? { "작업을 취소했습니다." }
}

/// A path and the identity of the item chosen or left there.
public struct Mark: Equatable, Sendable {
    public let url: URL
    let id: FileID?

    package init(_ url: URL) {
        self.url = url
        id = FileID(url)
    }

    package var isCurrent: Bool { id != nil && id == FileID(url) }
}

/// One inverse action. A record's steps are undone last to first, and only into empty places.
public enum UndoStep: Equatable, Sendable {
    /// Send a created or copied item to the Trash. A new folder only while there is nothing in it that would go along,
    /// and the copy of a move that went wrong only while the original is there.
    case trash(Mark, ifEmpty: Bool = false, whileThere: URL? = nil)
    /// Move an item back where it came from, including out of the Trash.
    case move(Mark, back: URL)
    /// Take back a move to another disk. Its original is in the Trash and comes out again, unless the copy was changed since.
    case restore(Mark, original: Mark, back: URL)

    var mark: Mark {
        switch self {
        case let .trash(mark, _, _), let .move(mark, _), let .restore(mark, _, _): mark
        }
    }

    /// The item this step would change.
    public var item: URL { mark.url }

    /// Where the item was before.
    public var origin: URL? {
        switch self {
        case .trash: nil
        case let .move(_, back), let .restore(_, _, back): back
        }
    }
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
        switch self {
        case .done(_, _, let steps, _): steps
        case .failed(_, let problem): problem.undo
        default: []
        }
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
    // A name rotation moves one item twice. Keep both steps for undo, but count the item only once.
    var moved: [String: FileID] = [:]
    var totals: [String: Int] = [:]
    for outcome in outcomes {
        if case let .done(source, place, steps, _) = outcome, case let .move(mark, back)? = steps.last,
           back == source, mark.url == place, let id = mark.id {
            let previous = moved.removeValue(forKey: source.path)
            moved[place.path] = id
            if previous == id { continue }
        }
        totals[outcome.label, default: 0] += 1
    }
    let counts = ["완료", "건너뜀", "실패", "취소", "미처리"].compactMap { label in
        totals[label].map { "\(label) \($0)" }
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
        /// The bytes copied so far of the whole operation, and how many there are when that is known.
        public var bytes: Int64 = 0
        public var expected: Int64?
    }

    private let lock = NSLock()
    private let onProgress: @Sendable (Progress) -> Void
    private var cancelled = false
    private var current = Progress(file: URL(fileURLWithPath: "/"), item: 0, total: 1, phase: .preparing)
    private var lastSent = -Double.infinity
    private let interval: Double
    /// The bytes of the current file that are in the sum already.
    private var counted: Int64 = 0
    /// What a copy could not read and went on without, by path.
    private var missing: [String: Miss] = [:]

    struct Miss {
        let code: Int32
        /// Some of it was written before that.
        let isHalf: Bool
    }

    public init(interval: Double = 0.1, onProgress: @escaping @Sendable (Progress) -> Void = { _ in }) {
        self.interval = interval
        self.onProgress = onProgress
    }

    public var isCancelled: Bool { lock.withLock { cancelled } }

    public func cancel() { lock.withLock { cancelled = true } }

    func check() throws {
        if isCancelled { throw Cancelled() }
    }

    /// How many bytes the operation will copy besides those it has already.
    func expect(_ bytes: Int64) { current.expected = (current.expected ?? current.bytes) + bytes }

    /// A clone, or a file with holes, is done with fewer bytes than its size.
    func endFile(_ size: Int64) {
        if size > counted { leaveOut(size - counted) }
        counted = 0
    }

    /// Bytes that turned out not to be copied, such as those of a skipped item.
    func leaveOut(_ bytes: Int64) { current.expected = current.expected.map { max(current.bytes, $0 - bytes) } }

    func miss(_ path: String, _ miss: Miss) { missing[path] = missing[path] ?? miss }

    /// What has been missed since this was last asked.
    func takeMissing() -> [String: Miss] {
        defer { missing = [:] }
        return missing
    }

    func start(_ file: URL, item: Int, of total: Int) {
        counted = 0
        current = Progress(file: file, item: item, total: total, phase: .preparing, bytes: current.bytes, expected: current.expected)
        phase(.preparing)
    }

    /// Byte samples for the same file are sent at most every 0.1 s, except the last one.
    /// An archive counts bytes across entries even as the displayed file changes.
    func phase(_ phase: Phase, file: URL? = nil, cumulative: Bool = false) {
        var next = Progress(file: file ?? current.file, item: current.item, total: current.total, phase: phase,
                            bytes: current.bytes, expected: current.expected)
        if case let .copying(bytes, _) = phase {
            if bytes < counted || (!cumulative && next.file != current.file) { counted = 0 }
            next.bytes += bytes - counted
            counted = bytes
        }
        let now = ProcessInfo.processInfo.systemUptime
        if case let .copying(bytes, total) = phase, case .copying = current.phase,
           next.file == current.file, bytes != total, now - lastSent < interval {
            current.bytes = next.bytes
            return
        }
        current = next
        lastSent = now
        onProgress(next)
    }
}
