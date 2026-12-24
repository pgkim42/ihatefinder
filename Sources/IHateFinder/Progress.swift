import AppKit
import IHateFinderCore

/// What an operation says about itself while it runs.
extension FileOperation {
    /// The most telling part comes first, since the status bar cuts off the end.
    var status: String {
        guard let job else { return "대기 중" }
        guard !job.isCancelled else { return "취소하는 중… 완료된 항목은 유지합니다." }
        guard question == nil else { return "대답을 기다리는 중" }
        guard let progress else { return "진행 중" }
        let place = isNamed ? "완료 \(progress.item)/\(progress.total) · \(progress.file.lastPathComponent)" : nil
        guard let amount else { return place ?? "진행 중" }
        let text = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        let speed = pace.perSecond.map { "\(text(Int64($0)))/초" }
        let rest = pace.seconds(for: amount.total - amount.bytes).map(timeLeftText)
        return ["\(text(amount.bytes)) / \(text(amount.total))", speed, rest, place].compactMap { $0 }.joined(separator: " · ")
    }

    /// What the status bar says. The title tells what it is about where no file does.
    var line: String {
        guard job?.isCancelled == false, question == nil, !isNamed else { return status }
        return amount == nil ? title : "\(status) · \(title)"
    }

    /// Whether it says which file it is at. Zipping does not.
    private var isNamed: Bool { progress.map { $0.file.path != "/" } == true }

    /// The share of the bytes that are copied, when their number is known.
    var fraction: Double? { amount.map { Double($0.bytes) / Double($0.total) } }

    /// The bytes of the whole operation when it could add them up, else those of the current file.
    var amount: (bytes: Int64, total: Int64)? {
        guard let progress else { return nil }
        if let expected = progress.expected, expected > 0 { return (min(progress.bytes, expected), expected) }
        guard case let .copying(bytes, total?) = progress.phase, total > 0 else { return nil }
        return (bytes, total)
    }
}

extension BrowserWindowController {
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

    /// Called for every file, so it only touches the text and the bars.
    func showProgress() {
        operationList.show(operations)
        DockBar.show(shared.allOperations)
        guard let current else { return }
        progress.isIndeterminate = current.fraction == nil
        progress.doubleValue = current.fraction ?? 0
        if current.fraction == nil { progress.startAnimation(nil) }
        footer.stringValue = current.line
        footer.textColor = Studio.muted
        footer.toolTip = current.title
    }

    @objc func showOperationList(_ sender: NSButton) {
        operationsPopover.contentViewController = operationList
        operationsPopover.behavior = .transient
        operationsPopover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }
}

/// A bar on the app's icon in the Dock, for work that goes on while another app is in front.
final class DockBar: NSView {
    private static let bar = DockBar(frame: NSRect(x: 0, y: 0, width: 128, height: 128))
    private static var shown: Double?
    private var fraction = 0.0

    static func show(_ operations: [FileOperation]) {
        let amounts = operations.filter { !$0.isQuick }.compactMap(\.amount)
        let total = amounts.map(\.total).reduce(0, +)
        // Only what a glance can tell apart is worth drawing.
        let fraction = total > 0 ? (Double(amounts.map(\.bytes).reduce(0, +)) / Double(total) * 50).rounded() / 50 : nil
        guard fraction != shown else { return }
        shown = fraction
        bar.fraction = fraction ?? 0
        NSApp.dockTile.contentView = fraction == nil ? nil : bar
        NSApp.dockTile.display()
    }

    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage?.draw(in: bounds)
        let track = NSRect(x: 12, y: 10, width: bounds.width - 24, height: 14)
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: track, xRadius: 7, yRadius: 7).fill()
        NSColor.white.setFill()
        let done = NSRect(x: track.minX + 2, y: track.minY + 2, width: max(10, (track.width - 4) * fraction), height: 10)
        NSBezierPath(roundedRect: done, xRadius: 5, yRadius: 5).fill()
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
        view = rows.size(width: 460)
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
        let row = Studio.row([Studio.column([title, statuses[index]], spacing: 2), cancelButtons[index]]).size(width: 432)
        row.distribution = .fill
        return row
    }

    @objc private func cancelRow(_ sender: NSButton) {
        shown.first { $0.id == sender.tag }.map(onCancel)
    }
}
