import AppKit
import IHateFinderCore

/// What a running operation can ask. It waits for the answer off the main thread, and the app goes on meanwhile.
struct Questions: Sendable {
    let resolve: Resolve
    let password: AskPassword
    /// Whether locked items may be unlocked.
    let unlock: @Sendable ([URL]) -> Bool

    /// The answer applies to the selection the question was about, not new files that have taken their names.
    func changing(_ urls: [URL], _ ops: FileOps, job: FileJob, into destination: TransferFolder? = nil, _ change: () -> [Outcome]) -> [Outcome] {
        let locked = ops.locked(urls)
        guard !locked.isEmpty else { return change() }
        let originals = urls.map(Mark.init)
        guard !job.isCancelled, unlock(locked), !job.isCancelled else { return [] }
        if let problem = destination?.problem {
            return urls.enumerated().map { $0 == 0 ? .failed($1, problem) : .unprocessed($1) }
        }
        if let index = originals.firstIndex(where: { !$0.isCurrent }) {
            let problem = Problem("잠금 해제를 확인하는 동안 항목이 바뀌어 작업을 시작하지 않았습니다.")
            return urls.enumerated().map { $0 == index ? .failed($1, problem) : .unprocessed($1) }
        }
        locked.forEach { ops.setLocked($0, false) }
        return change()
    }
}

extension Array where Element == Mark {
    /// A queued transfer can still act on the other files. A batch of new names, however, is one plan.
    func onOriginals(together: Bool = false, _ work: ([URL]) -> [Outcome]) -> [Outcome] {
        var current: [URL] = []
        var failed: [Outcome] = []
        for item in self {
            if item.isCurrent {
                current.append(item.url)
            } else {
                failed.append(.failed(item.url, Problem("선택한 항목이 없어졌거나 다른 항목으로 바뀌어 그대로 두었습니다.")))
            }
        }
        if together, !failed.isEmpty { return failed + current.map(Outcome.unprocessed) }
        return current.isEmpty ? failed : work(current) + failed
    }
}

/// One file operation of a tab, from the request until its result has been shown.
@MainActor
final class FileOperation {
    typealias Work = @Sendable (FileOps, FileJob, Questions) -> [Outcome]

    /// Where a pane was, and what it had selected, when an operation was asked for.
    struct Place {
        let pane: FilePaneController
        let folder: URL
        let selection: Set<URL>
        let choices: Int
        /// Takes over when the selected items go away.
        let next: URL?

        @MainActor
        init(_ pane: FilePaneController) {
            self.pane = pane
            (folder, selection, choices, next) = (pane.session.url, Set(pane.selectedURLs), pane.choices, pane.neighbor)
        }
    }

    private static var count = 0
    /// Later operations have higher numbers.
    let id: Int
    let title: String
    /// Its name in the undo menu; nil when it cannot be undone.
    let undo: String?
    let work: Work
    /// What it reads or changes, and the folder it fills.
    var items: [URL] = []
    var destination: URL?
    /// Copies into a different folder can replace an item there. Duplicates and archives always get a free name.
    var canReplace = false
    /// Moves, renames or deletes its items, so nothing else can count on finding them.
    var changesItems = false
    /// Runs at once instead of waiting for its turn.
    var isQuick = false
    /// Whether it turns out to be quick. That is up to the disks it is about, which are not asked on the main thread.
    var isFast: (@Sendable () -> Bool)?
    /// What is quick is over before anyone could cancel it, but a move can have folders to merge.
    var canCancel: Bool { !isQuick || destination != nil }
    var selectsResults = false
    /// A second button for the report of what went wrong.
    var offer: ([Outcome]) -> (title: String, action: () -> Void)? = { _ in nil }
    var finish: ([Outcome]) -> Void = { _ in }
    /// Called instead of `finish` when it is cancelled before its turn has come.
    var drop: () -> Void = {}
    /// Nil while it waits.
    private(set) var job: FileJob?
    private(set) var progress: FileJob.Progress?
    private(set) var pace = Pace()
    /// The answers for the remaining name clashes: one for folders that can be merged and one for everything else.
    var remembered: [Bool: Conflict] = [:]
    /// What it is waiting to hear, and where the answer goes.
    var question: (dialog: NSAlert, answer: (NSApplication.ModalResponse) -> Void)?
    /// When someone asked for it, or last answered a question of it.
    var asked = ProcessInfo.processInfo.systemUptime
    fileprivate var places: [Place] = []
    private var started = 0.0
    private var activity: NSObjectProtocol?

    init(_ title: String, undo: String?, work: @escaping Work) {
        Self.count += 1
        id = Self.count
        self.title = title
        self.undo = undo
        self.work = work
    }

    /// "‘a.txt’ 외 2개"
    static func name(_ urls: [URL]) -> String {
        guard let first = urls.first else { return "" }
        return "‘\(first.lastPathComponent)’" + (urls.count > 1 ? " 외 \(urls.count - 1)개" : "")
    }

    /// Keeps the Mac awake for the time it takes.
    fileprivate func begin(_ job: FileJob) {
        self.job = job
        started = ProcessInfo.processInfo.systemUptime
        if !isQuick { activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: title) }
    }

    fileprivate func end() {
        activity.map(ProcessInfo.processInfo.endActivity)
        activity = nil
    }

    fileprivate func advance(_ progress: FileJob.Progress) {
        self.progress = progress
        pace.add(progress.bytes, at: ProcessInfo.processInfo.systemUptime)
    }

    /// Long enough for someone to have turned to something else.
    fileprivate var tookLong: Bool { ProcessInfo.processInfo.systemUptime - started > 10 }

    /// The first item one of the two would take away from the other. `sideBySide`: `other` does not wait for this one to end.
    func clash(with other: FileOperation, sideBySide: Bool) -> URL? {
        if changesItems {
            let mine = Set(items.map(\.standardizedFileURL.path))
            let used = other.items + [other.destination].compactMap { $0 }
            if let taken = used.first(where: { Self.isInside($0, mine) }) { return taken }
        }
        guard other.isQuick || sideBySide, other.changesItems || other.canReplace else { return nil }
        let changing = (other.changesItems ? other.items : []) + other.transferTargets
        guard !changing.isEmpty else { return nil }
        let theirs = Set(changing.map(\.standardizedFileURL.path))
        // A folder with the name of a copied one can be the one it is merged with.
        let protected = items + transferTargets
        let paths = Set(protected.map(\.standardizedFileURL.path))
        return (protected + [destination].compactMap { $0 }).first { Self.isInside($0, theirs) }
            ?? changing.first { Self.isInside($0, paths) }
    }

    private var transferTargets: [URL] {
        guard let destination else { return [] }
        let folder = destination.resolvingSymlinksInPath()
        return items.compactMap { item in
            let target = folder.appendingPathComponent(item.lastPathComponent, isDirectory: false)
            // A copy in place gets a free name. Elsewhere, reserve the spelling of the existing directory entry.
            guard target.path != item.standardizedFileURL.path else { return nil }
            return Address.listed(target, in: folder)
        }
    }

    /// Whether `url` is one of the paths or lies below one.
    static func isInside(_ url: URL, _ paths: Set<String>) -> Bool {
        var path = url.standardizedFileURL.path
        while !paths.contains(path) {
            guard path != "/", !path.isEmpty else { return false }
            path = (path as NSString).deletingLastPathComponent
        }
        return true
    }
}

/// Runs a tab's operations off the main thread: quick ones at once, the others one at a time in the order asked for.
extension BrowserWindowController {
    var busy: Bool { !operations.isEmpty }

    /// False when another operation needs the same items; then nothing happens.
    @discardableResult
    func run(_ operation: FileOperation) -> Bool {
        if let taken = shared.clash(with: operation, of: self) {
            alert("‘\(taken.lastPathComponent)’은(는) 진행 중인 작업에서 쓰고 있습니다. 작업이 끝난 뒤 다시 시도하십시오.")
            reload()
            return false
        }
        operation.places = [left, right].map(FileOperation.Place.init)
        operations.append(operation)
        startNext()
        guard let isFast = operation.isFast else { return true }
        background({ isFast() }, then: { [weak self, weak operation] result in
            if let operation, case .success(true) = result { self?.hurry(operation) }
        })
        return true
    }

    /// Lets an operation overtake the others, unless it would get in the way of one of them.
    private func hurry(_ operation: FileOperation) {
        guard operations.contains(where: { $0 === operation }) else { return }
        operation.isQuick = true
        if shared.clash(with: operation, of: self) == nil { startNext() } else { operation.isQuick = false }
    }

    func cancel(_ operation: FileOperation) {
        if let job = operation.job {
            job.cancel()
            // The question may not have come up yet.
            if let question = operation.question {
                let sheet = question.dialog.window
                if let parent = sheet.sheetParent { parent.endSheet(sheet, returnCode: .cancel) } else { question.answer(.cancel) }
            }
        } else if operations.contains(where: { $0 === operation }) {
            operations.removeAll { $0 === operation }
            operation.drop()
            // The next one may only have waited for this one.
            startNext()
        }
        showOperations()
    }

    @objc func cancelCurrent() {
        if let current, current.canCancel { cancel(current) }
    }

    private func startNext() {
        let next = operations.filter(\.isQuick) + operations.filter { !$0.isQuick }.prefix(1).filter { !isHeldUp($0) }
        next.filter { $0.job == nil }.forEach(start)
        showOperations()
    }

    /// Whether a quick operation asked for earlier is still at work on the same items. Those run besides the one whose turn it is.
    private func isHeldUp(_ operation: FileOperation) -> Bool {
        operations.contains { $0.isQuick && $0.id < operation.id && $0.clash(with: operation, sideBySide: true) != nil }
    }

    private func start(_ operation: FileOperation) {
        let job = FileJob { [weak self, weak operation] progress in
            DispatchQueue.main.async {
                operation?.advance(progress)
                self?.showProgress()
            }
        }
        operation.begin(job)
        let (work, ops, questions) = (operation.work, focused.session.ops, questions(of: operation))
        background({ work(ops, job, questions) }, then: { [weak self] result in
            guard let self, case .success(let outcomes) = result else { return }
            finished(operation, outcomes)
        })
    }

    private func finished(_ operation: FileOperation, _ outcomes: [Outcome]) {
        operation.end()
        operations.removeAll { $0 === operation }
        lastOutcomes = outcomes
        let steps = outcomes.flatMap(\.undo)
        if let title = operation.undo, !steps.isEmpty { shared.history.record(.init(id: operation.id, title: title, steps: steps)) }
        [left, right].forEach { $0.follow(outcomes) }
        updateSelection(after: operation, outcomes)
        operation.finish(outcomes)
        tellTrashed(outcomes)
        reload(with: operation.changesItems || operation.selectsResults ? outcomes : [])
        tree.updateStorage()
        if let report = report(outcomes) {
            alert("파일 작업 결과 · \(report.summary)", details: report.details, since: operation.asked, offer: operation.offer(outcomes))
        }
        if operation.tookLong, !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        startNext()
        onSettled?()
    }

    /// Selects the results where the user still is, and the next item where the selected ones went away.
    /// A folder or selection chosen in the meantime stays, so the next command never acts on files the user did not pick.
    private func updateSelection(after operation: FileOperation, _ outcomes: [Outcome]) {
        let folder = { (url: URL) in url.deletingLastPathComponent().standardizedFileURL.path }
        let folders = Dictionary(grouping: operation.selectsResults ? outcomes.compactMap(\.destination) : [], by: folder)
        // What only has another name is still there. What was deleted for good has gone nowhere else.
        let left = outcomes.filter { outcome in outcome.destination.map { $0 == outcome.source || folder($0) != folder(outcome.source) } == true }
        let gone = Set(operation.changesItems ? left.map(\.source) : [])
        for place in operation.places where !place.pane.isSearching && place.pane.session.url == place.folder
            && place.pane.choices == place.choices && place.selection.isSuperset(of: place.pane.selectedURLs) {
            if let items = folders[place.folder.path] {
                place.pane.selectAfterReload(items)
            } else if let next = place.next, !place.selection.isDisjoint(with: gone) {
                place.pane.selectAfterReload([next])
            }
        }
    }

    private func tellTrashed(_ outcomes: [Outcome]) {
        let ops = focused.session.ops
        let trashed = Set(outcomes.filter { $0.destination.map(ops.isInTrash) == true }.map(\.source.standardizedFileURL.path))
        if !trashed.isEmpty { NotificationCenter.default.post(name: Shared.trashed, object: shared, userInfo: ["paths": trashed]) }
    }

    /// No pane stays in a folder that was just thrown away, in whichever window that was.
    @objc func leaveTrashed(_ notification: Notification) {
        guard let trashed = notification.userInfo?["paths"] as? Set<String> else { return }
        for pane in [left, right] where FileOperation.isInside(pane.session.url, trashed) {
            pane.navigate(to: BrowserSession.nearestFolder(above: pane.session.url))
        }
    }

    /// Reads both folders and the sidebar again. The results of a search only change by what was done to them.
    func reload(with outcomes: [Outcome] = []) {
        for pane in [left, right] {
            if pane.session.isWatching { pane.session.reload() }
            pane.updateResults(after: outcomes)
        }
        tree.refresh()
    }
}
