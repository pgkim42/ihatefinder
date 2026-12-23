import CoreServices
import Foundation

/// Runs `work` off the main thread and delivers the result on the main actor.
public func background<T: Sendable>(on queue: DispatchQueue = .global(qos: .userInitiated), _ work: @escaping @Sendable () throws -> T,
                                    then deliver: @escaping @MainActor @Sendable (Result<T, Error>) -> Void) {
    queue.async {
        let result = Result(catching: work)
        DispatchQueue.main.async { deliver(result) }
    }
}

/// One folder with its visit history. State lives on the main actor; reading the disk does not.
@MainActor
public final class BrowserSession {
    public enum Load: Equatable { case idle, loading(URL), failed(URL, String) }

    /// How a visit narrowed its listing: the whole folder, a name filter, or a subfolder search.
    public enum Lens: Equatable, Sendable { case all, filter(String), search(SearchQuery) }

    /// What one history visit looked like when it was left.
    public struct View: Equatable, Sendable {
        public var selection: Set<URL>
        /// The list's vertical offset; nil shows the top.
        public var scroll: Double?
        public var lens: Lens

        public init(selection: Set<URL> = [], scroll: Double? = nil, lens: Lens = .all) {
            self.selection = selection
            self.scroll = scroll
            self.lens = lens
        }
    }

    private enum Step { case reload, visit, back, forward }

    private struct Request {
        let url: URL
        let step: Step
        var leaving: View?
        var arriving: View?
    }

    public let ops: FileOps
    public private(set) var url: URL
    public private(set) var entries: [FileEntry] = []
    public private(set) var load = Load.idle
    /// Advances with each committed listing.
    public private(set) var revision = 0
    /// The view to restore for the listing just committed by back, forward or a new visit.
    public private(set) var arrived: View?
    public private(set) var sort: Sort
    public private(set) var notice: String?
    public var includeHidden: Bool
    public var onChange: (() -> Void)?
    /// Asked before every navigation, including requests from outside the pane.
    public var captureView: (() -> View)?
    private var backStack: [(url: URL, view: View?)] = []
    private var forwardStack: [(url: URL, view: View?)] = []
    private var ticket = 0
    private var pending: Request?
    private var changedWhileLoading = false
    private var observer: DirectoryObserver?
    /// The saved folder and the fallbacks still to try at startup.
    private var restoring: (original: URL, fallbacks: [URL], failure: String?)?

    public init(_ state: PaneState, ops: FileOps = FileOps(), fallbacks: [URL] = []) {
        url = URL(fileURLWithPath: state.path, isDirectory: true).standardizedFileURL
        sort = Sort(state.sortColumn, ascending: state.ascending)
        includeHidden = state.includeHidden
        self.ops = ops
        let others = fallbacks.map(\.standardizedFileURL).filter { $0 != url }
        restoring = fallbacks.isEmpty ? nil : (url, others, nil)
    }

    public var isLoading: Bool { pending != nil }
    /// On the way to another place. Reading the same folder again leaves what is shown valid.
    public var isNavigating: Bool { pending.map { $0.step != .reload } ?? false }
    public var canGoBack: Bool { !backStack.isEmpty }
    public var canGoForward: Bool { !forwardStack.isEmpty }

    /// Nil until a listing has been committed, so an unread startup folder never replaces a saved one.
    public var state: PaneState? {
        revision == 0 ? nil : PaneState(path: url.path, sortColumn: sort.column, ascending: sort.ascending, includeHidden: includeHidden)
    }

    public func reload() {
        start(pending ?? Request(url: url, step: .reload))
    }

    public func navigate(to target: URL) {
        let destination = URL(fileURLWithPath: target.standardizedFileURL.path, isDirectory: true)
        let leaving = captureView?()
        guard destination != url || leaving?.lens.isSearch == true else { return reload() }
        // Leaving a search for its own folder is still a new visit.
        start(Request(url: destination, step: .visit, leaving: leaving, arriving: destination == url ? View() : nil))
    }

    @discardableResult
    public func goUp() -> Bool {
        let parent = url.deletingLastPathComponent().standardizedFileURL
        guard parent != url else { return false }
        navigate(to: parent)
        return true
    }

    public func goBack() {
        guard let visit = backStack.last else { return }
        start(Request(url: visit.url, step: .back, leaving: captureView?(), arriving: visit.view))
    }

    public func goForward() {
        guard let visit = forwardStack.last else { return }
        start(Request(url: visit.url, step: .forward, leaving: captureView?(), arriving: visit.view))
    }

    /// Re-sorts off the main thread without reading the folder again.
    public func setSort(_ sort: Sort) {
        guard sort != self.sort else { return }
        self.sort = sort
        guard !isLoading, revision > 0 else { return reload() }
        ticket += 1
        let (ticket, entries) = (ticket, entries)
        background({ entries.sorted(by: sort) }, then: { [weak self] result in
            guard let self, ticket == self.ticket, case .success(let sorted) = result else { return }
            self.entries = sorted
            self.onChange?()
        })
    }

    private func start(_ request: Request) {
        if request.step != .reload { restoring = nil; notice = nil }
        ticket += 1
        pending = request
        load = .loading(request.url)
        onChange?()
        let (ticket, ops, hidden, sort) = (ticket, ops, includeHidden, sort)
        let since = FSEventsGetCurrentEventId()
        background({
            // A folder reached through a link is shown at its real path; Foundation does not list a link.
            let folder = URL(fileURLWithPath: request.url.resolvingSymlinksInPath().path, isDirectory: true)
            return (folder, try ops.list(folder, includeHidden: hidden).sorted(by: sort))
        }, then: { [weak self] (result: Result<(URL, [FileEntry]), Error>) in
            guard let self, ticket == self.ticket else { return }
            self.pending = nil
            switch result {
            case let .success((folder, entries)): self.commit(request, at: folder, entries, since: since)
            case .failure(let error): self.fail(request, Problem(error).message)
            }
        })
    }

    private func commit(_ request: Request, at folder: URL, _ entries: [FileEntry], since: FSEventStreamEventId) {
        if let restoring, let failure = restoring.failure {
            notice = "이전 폴더 \(restoring.original.path)를 열 수 없습니다: \(failure). 대신 \(folder.path)를 열었습니다."
        }
        restoring = nil
        let left = (url: url, view: request.leaving)
        switch request.step {
        case .reload: break
        case .visit where revision == 0: break
        case .visit: backStack.append(left); forwardStack.removeAll()
        case .back: backStack.removeLast(); forwardStack.append(left)
        case .forward: forwardStack.removeLast(); backStack.append(left)
        }
        if observer == nil || url != folder {
            observer = DirectoryObserver(folder, since: since) { [weak self] in self?.folderChanged() }
        }
        (url, self.entries, arrived, load) = (folder, entries, request.arriving, .idle)
        revision += 1
        onChange?()
        if changedWhileLoading { folderChanged() }
    }

    private func fail(_ request: Request, _ message: String) {
        changedWhileLoading = false
        if var restoring {
            restoring.failure = restoring.failure ?? message
            if let next = restoring.fallbacks.first {
                restoring.fallbacks.removeFirst()
                self.restoring = restoring
                notice = "이전 폴더 \(restoring.original.path)를 열 수 없습니다: \(message). \(next.path)를 여는 중…"
                return start(Request(url: next, step: .reload))
            }
            notice = "이전 폴더 \(restoring.original.path)와 대체 폴더를 열 수 없습니다. 위치를 직접 선택해 주세요."
            self.restoring = nil
        }
        load = .failed(request.url, message)
        onChange?()
    }

    private func folderChanged() {
        changedWhileLoading = isLoading
        if !isLoading { reload() }
    }
}

extension BrowserSession.Lens {
    public var isSearch: Bool {
        if case .search = self { true } else { false }
    }
}

/// Reports changes to a folder's items, to the folder itself, and to files' contents.
/// Watches the parent with file-level FSEvents, so a replaced folder never orphans the watch.
final class DirectoryObserver {
    private final class Box: Sendable {
        let path: String
        let onChange: @MainActor @Sendable () -> Void

        init(path: String, onChange: @escaping @MainActor @Sendable () -> Void) {
            self.path = path
            self.onChange = onChange
        }
    }

    private let stream: FSEventStreamRef

    /// Replays events since `since`, so a change made while the folder was being read is not lost.
    init?(_ url: URL, since: FSEventStreamEventId, onChange: @escaping @MainActor @Sendable () -> Void) {
        // FSEvents reports real paths; Foundation strips /private from /private/var, so ask realpath.
        guard let real = realpath(url.path, nil) else { return nil }
        let path = String(cString: real)
        free(real)
        let box = Unmanaged.passRetained(Box(path: path, onChange: onChange))
        var context = FSEventStreamContext(version: 0, info: box.toOpaque(), retain: nil,
                                           release: { $0.map { Unmanaged<Box>.fromOpaque($0).release() } }, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot
        guard let stream = FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
            guard let info else { return }
            let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
            let paths = unsafeBitCast(paths, to: NSArray.self).compactMap { $0 as? String }
            let rescan = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
            let history = UInt32(kFSEventStreamEventFlagHistoryDone)
            let relevant = (0..<count).contains { index in
                flags[index] & history == 0 && (flags[index] & rescan != 0 || paths[index] == box.path
                    || (paths[index] as NSString).deletingLastPathComponent == box.path)
            }
            if relevant { MainActor.assumeIsolated { box.onChange() } }
        }, &context, [(path as NSString).deletingLastPathComponent] as CFArray, since, 0.15, FSEventStreamCreateFlags(flags)) else {
            box.release()
            return nil
        }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
