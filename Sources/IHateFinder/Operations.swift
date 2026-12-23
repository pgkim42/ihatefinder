import AppKit
import IHateFinderCore

/// One file operation of a tab, from the request until its result has been shown.
@MainActor
final class FileOperation {
    typealias Work = @Sendable (FileOps, FileJob, @escaping Resolve) -> [Outcome]

    private static var count = 0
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
    /// Runs at once instead of waiting for its turn, and is over too soon to cancel.
    var isQuick = false
    var selectsResults = false
    var finish: ([Outcome]) -> Void = { _ in }
    /// Nil while it waits.
    fileprivate(set) var job: FileJob?
    fileprivate(set) var progress: FileJob.Progress?
    /// The answer for the remaining name clashes.
    var remembered: Conflict?
    /// Where each pane was, and what it had selected, when this was asked for.
    fileprivate var views: [(pane: FilePaneController, folder: URL, selection: Set<URL>)] = []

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

    var status: String {
        guard let job else { return "대기 중" }
        guard !job.isCancelled else { return "취소하는 중… 완료된 항목은 유지합니다." }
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

    /// The first of `other`'s items this one is in the way of: either would lose a file the other works with.
    func clash(with other: FileOperation) -> URL? {
        let overtakes = other.isQuick && other.changesItems
        if changesItems || overtakes {
            let mine = Set(items.map(\.standardizedFileURL.path))
            if let taken = other.items.first(where: { Self.isInside($0, mine) }) { return taken }
        }
        guard overtakes else { return nil }
        let theirs = Set(other.items.map(\.standardizedFileURL.path))
        return (items + [destination].compactMap { $0 }).first { Self.isInside($0, theirs) }
    }

    /// Whether `url` is one of the paths or lies below one.
    private static func isInside(_ url: URL, _ paths: Set<String>) -> Bool {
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

    func run(_ operation: FileOperation) {
        if let taken = operations.lazy.compactMap({ $0.clash(with: operation) }).first {
            alert("‘\(taken.lastPathComponent)’은(는) 진행 중인 작업에서 쓰고 있습니다. 작업이 끝난 뒤 다시 시도하십시오.")
            return reload()
        }
        operation.views = [left, right].map { ($0, $0.session.url, Set($0.selectedURLs)) }
        operations.append(operation)
        startNext()
    }

    func cancel(_ operation: FileOperation) {
        if let job = operation.job { job.cancel() } else { operations.removeAll { $0 === operation } }
        showOperations()
    }

    @objc func cancelCurrent() {
        operations.first { !$0.isQuick }.map(cancel)
    }

    private func startNext() {
        let next = operations.filter(\.isQuick) + operations.filter { !$0.isQuick }.prefix(1)
        next.filter { $0.job == nil }.forEach(start)
        showOperations()
    }

    private func start(_ operation: FileOperation) {
        let job = FileJob { [weak self, weak operation] progress in
            DispatchQueue.main.async {
                operation?.progress = progress
                self?.showProgress()
            }
        }
        let resolve: Resolve = { [weak self] source, existing in
            DispatchQueue.main.sync { self?.resolve(source, existing, in: operation) ?? .skip }
        }
        operation.job = job
        let (work, ops) = (operation.work, focused.session.ops)
        background({ work(ops, job, resolve) }, then: { [weak self] result in
            guard let self, case .success(let outcomes) = result else { return }
            finished(operation, outcomes)
        })
    }

    private func finished(_ operation: FileOperation, _ outcomes: [Outcome]) {
        operations.removeAll { $0 === operation }
        lastOutcomes = outcomes
        let steps = outcomes.flatMap(\.undo)
        if let title = operation.undo, !steps.isEmpty { undoStack.append(UndoEntry(title: title, steps: steps)) }
        if operation.selectsResults { select(outcomes.compactMap(\.destination), of: operation) }
        operation.finish(outcomes)
        reload()
        if let report = report(outcomes) { alert("파일 작업 결과 · \(report.summary)", details: report.details) }
        startNext()
        onSettled?()
    }

    /// Selects the results where the user still is. A folder or selection chosen in the meantime stays,
    /// so the next command never acts on files the user did not pick.
    private func select(_ destinations: [URL], of operation: FileOperation) {
        let folders = Dictionary(grouping: destinations) { $0.deletingLastPathComponent().standardizedFileURL.path }
        for (pane, folder, selection) in operation.views where !pane.isSearching && pane.session.url == folder {
            guard let items = folders[folder.path], selection.isSuperset(of: pane.selectedURLs) else { continue }
            pane.selectAfterReload(items)
        }
    }

    func reload() {
        left.refresh()
        right.refresh()
        tree.refresh()
    }

    // MARK: Showing operations

    /// The one the status bar follows: whose turn it is, or a quick one when nothing else runs.
    private var current: FileOperation? { operations.first { !$0.isQuick } ?? operations.first }

    /// Called when an operation starts, ends or is cancelled.
    private func showOperations() {
        progress.isHidden = current == nil
        cancelButton.isHidden = current?.isQuick != false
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
        footer.stringValue = current.progress == nil && current.job?.isCancelled == false ? current.title : current.status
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
            cancelButtons[index].isEnabled = !operation.isQuick && operation.job?.isCancelled != true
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
