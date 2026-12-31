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

    private enum Step: Equatable { case reload, visit, back(Int), forward(Int) }

    private struct Request {
        let url: URL
        let step: Step
        var leaving: View?
        var arriving: View?
        /// Goes to the closest folder above that still exists when this one is gone.
        var climbs = false
    }

    public let ops: FileOps
    public private(set) var url: URL
    public private(set) var entries: [FileEntry] = []
    public private(set) var load = Load.idle
    /// Losing the current folder and failing to visit a different one are independent failures.
    private var listingFailure: String?
    package var hasCurrentListing: Bool { revision > 0 && listingFailure == nil }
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
    /// Whether the folder is on a server, where every question takes a while.
    public private(set) var isRemote = false
    /// Whether the listing just committed holds the same items as the one before it.
    public private(set) var isSameAsBefore = false
    /// Off while nobody can see the folder. Whoever shows it again reads it again.
    public var isWatching = true { didSet { if !isWatching { observer = nil } } }
    /// What folders add up to, which their order by size goes by.
    public private(set) var sums: [URL: Int64] = [:]
    private var ticket = 0
    private var sorting = 0
    private var pending: Request?
    /// If a visit takes over a refresh but fails, the folder still on screen needs that refresh.
    private var refreshRequested = false
    private var changedWhileLoading = false
    /// A folder that keeps changing is not read again before this.
    private var rest = DispatchTime.now()
    private var isResting = false
    private(set) var observer: DirectoryObserver?
    /// Holds on to the folder itself, so that it can be found under another name.
    private var handle: FolderHandle?
    private var id: FileID?
    /// The saved folder and the fallbacks still to try at startup.
    private var restoring: (original: URL, fallbacks: [URL], failure: String?)?

    public init(_ state: PaneState, ops: FileOps = FileOps(), fallbacks: [URL] = [], foldersFirst: Bool = true) {
        url = URL(fileURLWithPath: state.path, isDirectory: true).standardizedFileURL
        sort = Sort(state.sortColumn, ascending: state.ascending, foldersFirst: foldersFirst)
        includeHidden = state.includeHidden
        self.ops = ops
        let others = fallbacks.map(\.standardizedFileURL).filter { $0 != url }
        restoring = fallbacks.isEmpty ? nil : (url, others, nil)
    }

    public var isLoading: Bool { pending != nil }
    /// On the way to another place. Reading the same folder again leaves what is shown valid.
    public var isNavigating: Bool { pending.map { $0.step != .reload } ?? false }
    /// How often someone asked for another place.
    public private(set) var visits = 0
    /// Where the session is going, or where it is.
    public var destination: URL { pending?.url ?? url }
    public var canGoBack: Bool { historyOffset(-1) >= -backStack.count }
    public var canGoForward: Bool { historyOffset(1) <= forwardStack.count }
    /// Where going back and forward leads, nearest first.
    public var placesBehind: [URL] { backStack.reversed().map(\.url) }
    public var placesAhead: [URL] { forwardStack.reversed().map(\.url) }

    /// Nil until a listing has been committed, so an unread startup folder never replaces a saved one.
    public var state: PaneState? {
        revision == 0 ? nil : PaneState(path: url.path, sortColumn: sort.column, ascending: sort.ascending, includeHidden: includeHidden)
    }

    public func reload() {
        refreshRequested = revision > 0
        start(pending ?? Request(url: url, step: .reload))
    }

    public func navigate(to target: URL) { navigate(to: target, climbs: false) }

    private func navigate(to target: URL, climbs: Bool) {
        let destination = URL(fileURLWithPath: target.standardizedFileURL.path, isDirectory: true)
        let leaving = captureView?()
        guard destination != url || leaving?.lens.isSearch == true else {
            // Coming back to where we are gives up the way elsewhere.
            return isNavigating ? start(Request(url: url, step: .reload)) : reload()
        }
        // Leaving a search for its own folder is still a new visit.
        start(Request(url: destination, step: .visit, leaving: leaving, arriving: destination == url ? View() : nil, climbs: climbs))
    }

    /// Goes on from the folder that is being opened, so that pressing twice goes up twice. Skips folders that are gone.
    @discardableResult
    public func goUp() -> Bool {
        let parent = destination.deletingLastPathComponent().standardizedFileURL
        guard parent != destination else { return false }
        // A server that does not answer must not stop the windows, so the disk is asked in the background.
        navigate(to: parent, climbs: true)
        return true
    }

    /// Goes back as many visits, all at once.
    public func goBack(_ count: Int = 1) { goFromCurrent(historyOffset(-count)) }

    public func goForward(_ count: Int = 1) { goFromCurrent(historyOffset(count)) }

    /// Menu choices refer to visits, not additional steps from a pending destination.
    public var historyIndex: Int { backStack.count }

    public func goToVisit(at index: Int, matching path: String) {
        let offset = index - historyIndex
        if offset == 0, !isNavigating || url.path != path { return }
        goFromCurrent(offset, matching: path)
    }

    /// Moves through the visits, on from where a move under way will end. Going back from a folder that is not open yet stays here.
    private func historyOffset(_ count: Int) -> Int {
        switch pending?.step {
        case .back(let more): count - more
        case .forward(let more): count + more
        case .visit where revision > 0: count < 0 ? count + 1 : count
        case .visit, .reload, nil: count
        }
    }

    private func goFromCurrent(_ sum: Int, matching path: String? = nil) {
        guard sum != 0 else { return start(Request(url: url, step: .reload)) }
        let (visits, count) = (sum < 0 ? backStack : forwardStack, abs(sum))
        guard visits.count >= count, let visit = visits.suffix(count).first else { return }
        if let path, visit.url.path != path { return }
        start(Request(url: visit.url, step: sum < 0 ? .back(count) : .forward(count), leaving: captureView?(), arriving: visit.view))
    }

    /// The closest folder above that still exists.
    public nonisolated static func nearestFolder(above url: URL) -> URL {
        var parent = url.deletingLastPathComponent().standardizedFileURL
        while parent.path != "/", !FileOps().isFolder(parent) { parent = parent.deletingLastPathComponent().standardizedFileURL }
        return parent
    }

    /// Re-sorts off the main thread without reading the folder again.
    public func setSort(_ sort: Sort) {
        guard sort != self.sort else { return }
        self.sort = sort
        guard revision > 0 else { return reload() }
        if let pending { start(pending) }
        sortAgain()
    }

    public func setSums(_ sums: [URL: Int64]) {
        guard sums != self.sums else { return }
        self.sums = sums
        if sort.column == .size, revision > 0 { sortAgain() }
    }

    private var order: @Sendable ([FileEntry]) -> [FileEntry] {
        { [sort, sums] entries in entries.sorted(by: sort, sums: sums) }
    }

    private func sortAgain() {
        sorting += 1
        // A request can fail. Only replacing or clearing the listing makes its new order obsolete.
        let (sorting, entries, order) = (sorting, entries, order)
        background({ order(entries) }, then: { [weak self] result in
            guard let self, sorting == self.sorting, case .success(let sorted) = result else { return }
            self.entries = sorted
            self.onChange?()
        })
    }

    /// What reading a folder found.
    private struct Listing: Sendable {
        let folder: URL
        let entries: [FileEntry]
        let isRemote: Bool
        let isSameAsBefore: Bool
        let id: FileID?
        /// Something was written so lately that more of it may follow. The system only says so when that ends.
        let isGrowing: Bool

        init(_ url: URL, _ ops: FileOps, includeHidden: Bool, before: [FileEntry], order: ([FileEntry]) -> [FileEntry]) throws {
            // A folder reached through a link is shown at its real path; Foundation does not list a link.
            folder = URL(fileURLWithPath: url.resolvingSymlinksInPath().path, isDirectory: true)
            entries = order(try ops.list(folder, includeHidden: includeHidden))
            FarNames.shared.read(folder)
            isRemote = (try? folder.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false
            isSameAsBefore = entries == before
            id = FileID(folder)
            let now = Date()
            isGrowing = entries.contains { !$0.isDirectory && (-1...5).contains(now.timeIntervalSince($0.modified)) }
        }
    }

    /// Why a folder could not be read.
    private struct Loss: Error {
        let message: String
        /// There is no such folder.
        let isGone: Bool
        /// Where the folder on screen is now, when it was moved.
        let moved: URL?

        init(_ error: Error, _ handle: FolderHandle?, _ ops: FileOps) {
            message = Problem(error).message
            let cause = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError ?? error as NSError
            isGone = (error as? CocoaError)?.code == .fileReadNoSuchFile || (cause.domain == NSPOSIXErrorDomain && cause.code == ENOTDIR)
            moved = isGone ? handle?.url.flatMap { !ops.isInTrash($0) && ops.isFolder($0) ? $0 : nil } : nil
        }
    }

    private func start(_ request: Request) {
        if request.step != .reload { restoring = nil; notice = nil; visits += 1 }
        ticket += 1
        pending = request
        // Why another folder could not be opened stays to be read while this one is read again.
        if request.step != .reload || !hasCurrentListing || !hasFailedElsewhere { load = .loading(request.url) }
        onChange?()
        let (ticket, ops, hidden, before, order, sums) = (ticket, ops, includeHidden, entries, order, sums)
        let (since, started) = (FSEventsGetCurrentEventId(), DispatchTime.now())
        let handle = request.step == .reload && request.url == url ? handle : nil
        background({
            let folder = request.climbs && !ops.isFolder(request.url) ? Self.nearestFolder(above: request.url) : request.url
            do { return try Listing(folder, ops, includeHidden: hidden, before: before, order: order) } catch { throw Loss(error, handle, ops) }
        }, then: { [weak self] result in
            guard let self, ticket == self.ticket else { return }
            self.pending = nil
            switch result {
            case .success(let listing): self.commit(request, listing, since: since)
            case .failure(let error): self.fail(request, error as? Loss ?? Loss(error, nil, ops))
            }
            // Reading and showing a folder that never stops changing takes a tenth of the time at most.
            self.rest = .now() + .nanoseconds(Int(min(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds, 300_000_000) * 10))
            // Folders were added up in the meantime.
            if sums != self.sums, self.sort.column == .size, !self.isLoading { self.sortAgain() }
            if self.changedWhileLoading { self.folderChanged() }
            if case .success(let listing) = result, listing.isGrowing { self.lookAgain(after: ticket) }
        })
    }

    /// Shows how far a download is, unless the folder is read again anyway before that.
    private func lookAgain(after ticket: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, ticket == self.ticket else { return }
            folderChanged()
        }
    }

    private func commit(_ request: Request, _ listing: Listing, since: FSEventStreamEventId) {
        refreshRequested = false
        sorting += 1
        let folder = listing.folder
        if let restoring, let failure = restoring.failure {
            notice = "이전 폴더 \(restoring.original.path)를 열 수 없습니다: \(failure). 대신 \(folder.path)를 열었습니다."
        }
        restoring = nil
        let left = (url: url, view: request.leaving)
        // A link can lead to where one is already. That only makes a difference when it ends a search.
        let (staysHere, endsSearch) = (request.step == .visit && folder == url, request.leaving?.lens.isSearch == true)
        switch request.step {
        case .reload: break
        case .visit where revision == 0 || (staysHere && !endsSearch): break
        case .visit: backStack.append(left); forwardStack.removeAll()
        case .back(let count): Self.move(count, from: &backStack, to: &forwardStack, leaving: left)
        case .forward(let count): Self.move(count, from: &forwardStack, to: &backStack, leaving: left)
        }
        if isWatching, observer == nil || url != folder {
            observer = DirectoryObserver(folder, since: since) { [weak self] in self?.folderChanged() }
        }
        // Another folder can have taken the place of the one that was here.
        if url != folder || listing.id != id { (handle, id) = (FolderHandle(folder), listing.id) }
        isSameAsBefore = listing.isSameAsBefore && url == folder && revision > 0
        if request.step != .reload || !hasFailedElsewhere { load = .idle }
        (url, entries, isRemote) = (folder, listing.entries, listing.isRemote)
        listingFailure = nil
        arrived = request.arriving ?? (staysHere && endsSearch ? View() : nil)
        revision += 1
        onChange?()
    }

    private var hasFailedElsewhere: Bool {
        if case .failed(let failed, _) = load { failed.path != url.path } else { false }
    }

    /// The reason why a visit failed has been seen. A folder that cannot be read itself keeps it.
    public func dismissFailure() {
        notice = nil
        if hasFailedElsewhere { load = listingFailure.map { .failed(url, $0) } ?? .idle }
    }

    /// The visits passed over change sides as well; the last of them is where the session goes.
    private static func move(_ count: Int, from: inout [(url: URL, view: View?)], to: inout [(url: URL, view: View?)], leaving: (url: URL, view: View?)) {
        to.append(leaving)
        to += from.suffix(count).dropFirst().reversed()
        from.removeLast(count)
    }

    private func fail(_ request: Request, _ loss: Loss) {
        let message = loss.message
        // A folder that cannot be read is not tried again and again. The one on screen may have changed during a visit elsewhere.
        if request.step == .reload {
            listingFailure = message
            (refreshRequested, changedWhileLoading) = (false, false)
        }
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
        // It can also have been moved to where nobody may read it.
        if request.step == .reload, revision > 0, loss.isGone || request.url != url {
            if let moved = loss.moved {
                notice = "열어 둔 폴더가 ‘\(moved.path)’(으)로 옮겨져 따라왔습니다."
                return start(Request(url: moved, step: .reload))
            }
            // What was here is gone with it. The folder is watched on, in case it is made again.
            sorting += 1
            (entries, notice) = ([], nil)
        }
        // The next step back or forward leads past a folder that is gone.
        switch request.step {
        case .back(let count) where loss.isGone: backStack.remove(at: backStack.count - count)
        case .forward(let count) where loss.isGone: forwardStack.remove(at: forwardStack.count - count)
        default: break
        }
        load = .failed(request.step == .reload && revision > 0 ? url : request.url, message)
        if refreshRequested { return reload() }
        onChange?()
    }

    private func folderChanged() {
        changedWhileLoading = isLoading
        guard isWatching, !isLoading, !isResting else { return }
        guard rest > .now() else { return reload() }
        isResting = true
        DispatchQueue.main.asyncAfter(deadline: rest) { [weak self] in
            self?.isResting = false
            self?.folderChanged()
        }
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
    /// Every event under the parent folder passes here, and only those that matter go on to the main thread.
    private static let queue = DispatchQueue(label: "study.ihatefinder.events", qos: .userInitiated)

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
            let report = box.onChange
            if relevant { DispatchQueue.main.async { report() } }
        }, &context, [(path as NSString).deletingLastPathComponent] as CFArray, since, 0.15, FSEventStreamCreateFlags(flags)) else {
            box.release()
            return nil
        }
        FSEventStreamSetDispatchQueue(stream, Self.queue)
        // The system watches only so many folders for one app. The next reading tries again.
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
