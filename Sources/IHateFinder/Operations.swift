import AppKit
import IHateFinderCore

/// What a running operation can ask. It waits for the answer off the main thread, and the app goes on meanwhile.
struct Questions: Sendable {
    let resolve: Resolve
    /// Whether locked items may be unlocked.
    let unlock: @Sendable ([URL]) -> Bool

    /// Takes the locks off items that are about to change. False when the user would rather keep them.
    func mayChange(_ urls: [URL], _ ops: FileOps) -> Bool {
        let locked = ops.locked(urls)
        guard !locked.isEmpty else { return true }
        guard unlock(locked) else { return false }
        locked.forEach { ops.setLocked($0, false) }
        return true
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
        /// Takes over when the selected items go away.
        let next: URL?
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
    fileprivate(set) var progress: FileJob.Progress?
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

    /// Long enough for someone to have turned to something else.
    fileprivate var tookLong: Bool { ProcessInfo.processInfo.systemUptime - started > 10 }

    var status: String {
        guard let job else { return "대기 중" }
        guard !job.isCancelled else { return "취소하는 중… 완료된 항목은 유지합니다." }
        guard question == nil else { return "대답을 기다리는 중" }
        guard let progress else { return "진행 중" }
        let text = "완료 \(progress.item)/\(progress.total) · \(progress.file.lastPathComponent)"
        guard case let .copying(bytes, total?) = progress.phase, total > 0 else { return text }
        let format = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        return text + " · \(format(bytes)) / \(format(total))"
    }

    /// How much of the current file is copied, when that is known.
    var fraction: Double? {
        guard case let .copying(bytes, total?) = progress?.phase, total > 0 else { return nil }
        return Double(bytes) / Double(total)
    }

    /// The first item one of the two would take away from the other. `sideBySide`: `other` does not wait for this one to end.
    func clash(with other: FileOperation, sideBySide: Bool) -> URL? {
        let overtakes = other.changesItems && (other.isQuick || sideBySide)
        if changesItems || overtakes {
            let mine = Set(items.map(\.standardizedFileURL.path))
            let used = other.items + [(sideBySide || other.isQuick) && changesItems ? other.destination : nil].compactMap { $0 }
            if let taken = used.first(where: { Self.isInside($0, mine) }) { return taken }
        }
        guard overtakes else { return nil }
        let theirs = Set(other.items.map(\.standardizedFileURL.path))
        // A folder with the name of a copied one can be the one it is merged with.
        let places = destination.map { folder in items.map { folder.appendingPathComponent($0.lastPathComponent) } } ?? []
        return (items + [destination].compactMap { $0 } + places).first { Self.isInside($0, theirs) }
            ?? other.items.first { Self.isInside($0, Set(places.map(\.standardizedFileURL.path))) }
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
        operation.places = [left, right].map { .init(pane: $0, folder: $0.session.url, selection: Set($0.selectedURLs), next: $0.neighbor) }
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
                operation?.progress = progress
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
            && place.selection.isSuperset(of: place.pane.selectedURLs) {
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

    // MARK: Showing operations

    /// The one the status bar follows: whose turn it is, or a quick one when nothing else runs.
    var current: FileOperation? { operations.first { !$0.isQuick && $0.job != nil } ?? operations.first }

    /// Called when an operation starts, ends, asks something or is cancelled.
    func showOperations() {
        progress.isHidden = current == nil
        cancelButton.isHidden = current?.canCancel != true
        cancelButton.isEnabled = current?.job?.isCancelled == false
        operationsButton.isHidden = operations.count < 2
        operationsButton.title = "작업 \(operations.count)개"
        if operations.count < 2 { operationsPopover.close() }
        showProgress()
        paneChanged(focused)
    }

    /// Called for every file, so it only touches the text and the bar.
    private func showProgress() {
        operationList.show(operations)
        guard let current else { return }
        progress.isIndeterminate = current.fraction == nil
        progress.doubleValue = current.fraction ?? 0
        if current.fraction == nil { progress.startAnimation(nil) }
        footer.stringValue = current.progress == nil && current.question == nil && current.job?.isCancelled == false ? current.title : current.status
        footer.textColor = Studio.muted
        footer.toolTip = current.title
    }

    @objc func showOperationList(_ sender: NSButton) {
        operationsPopover.contentViewController = operationList
        operationsPopover.behavior = .transient
        operationsPopover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }
}

/// The popover that lists a tab's operations, each with its own way out.
@MainActor
final class OperationListController: NSViewController {
    private let onCancel: (FileOperation) -> Void
    private let rows = Studio.column([], spacing: 10, inset: 14)
    private var shown: [FileOperation] = []
    private var statuses: [NSTextField] = []
    private(set) var cancelButtons: [NSButton] = []

    init(onCancel: @escaping (FileOperation) -> Void) {
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = rows.size(width: 360)
    }

    /// Keeps the rows while the operations stay the same, so progress never replaces a button being pressed.
    func show(_ operations: [FileOperation]) {
        if shown.map(\.id) != operations.map(\.id) {
            shown = operations
            statuses = operations.map { _ in Studio.label("") }
            cancelButtons = operations.map { operation in
                let cancel = StudioButton("작업 취소", symbol: "xmark", action: #selector(cancelRow(_:)))
                (cancel.target, cancel.tag) = (self, operation.id)
                return cancel
            }
            rows.setViews(operations.indices.map(row), in: .top)
        }
        for (index, operation) in operations.enumerated() {
            statuses[index].stringValue = operation.status
            cancelButtons[index].isEnabled = operation.canCancel && operation.job?.isCancelled != true
        }
    }

    private func row(_ index: Int) -> NSView {
        let title = Studio.label(shown[index].title, font: Studio.nameFont, color: Studio.ink)
        for label in [title, statuses[index]] {
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let row = Studio.row([Studio.column([title, statuses[index]], spacing: 2), cancelButtons[index]]).size(width: 332)
        row.distribution = .fill
        return row
    }

    @objc private func cancelRow(_ sender: NSButton) {
        shown.first { $0.id == sender.tag }.map(onCancel)
    }
}
