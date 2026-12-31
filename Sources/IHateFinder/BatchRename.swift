import AppKit
import IHateFinderCore

/// Gives several items new names at once. Shows every new name before anything changes.
@MainActor
final class BatchRenameController: NSViewController, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private enum Mode: Int, CaseIterable {
        case number, replace, add

        var title: String {
            switch self {
            case .number: "번호 붙이기"
            case .replace: "글자 바꾸기"
            case .add: "앞뒤에 붙이기"
            }
        }

        var labels: (String, String) {
            switch self {
            case .number: ("이름", "시작 번호")
            case .replace: ("찾을 글자", "바꿀 글자")
            case .add: ("앞에", "뒤에")
            }
        }
    }

    private let entries: [FileEntry]
    /// Names on disk, including those not shown in the list or search.
    private typealias Contents = [URL: (names: [String], exact: Bool)]
    private var contents: Result<Contents, Error>?
    private lazy var rowsByFolder = Dictionary(grouping: entries.indices) { entries[$0].url.deletingLastPathComponent() }
    private let done: ([String]) -> Void
    let modes = NSSegmentedControl(labels: Mode.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    let first = NSTextField()
    let second = NSTextField()
    let digits = NSPopUpButton()
    let accept = NSButton(title: "이름 바꾸기", target: nil, action: nil)
    let message = Studio.label("")
    private let labels = (Studio.label("", color: Studio.ink), Studio.label("", color: Studio.ink))
    private let table = NSTableView()
    /// What was typed in each mode.
    private var typed: [Mode: (String, String)] = [:]
    private var mode = Mode.number
    private(set) lazy var names = entries.map(\.name)
    private var problems: [Int: String] = [:]

    /// Calls back with the new names in the order of the items, or without any when someone changed their mind.
    init(_ entries: [FileEntry], ops: FileOps, done: @escaping ([String]) -> Void) {
        (self.entries, self.done) = (entries, done)
        super.init(nibName: nil, bundle: nil)
        let folders = Array(rowsByFolder.keys)
        background({
            try Dictionary(uniqueKeysWithValues: folders.map { ($0, try ops.namesForRenaming(in: $0)) })
        }, then: { [weak self] result in
            self?.contents = result
            self?.update()
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let stem = entries.first.map { ($0.name as NSString).substring(with: $0.renameRange) } ?? ""
        typed = [.number: (stem, "1"), .replace: ("", ""), .add: ("", "")]
        (modes.target, modes.action, modes.selectedSegment) = (self, #selector(switchMode), 0)
        digits.addItems(withTitles: ["1, 2, 3", "01, 02, 03", "001, 002, 003", "0001, 0002, 0003"])
        (digits.target, digits.action) = (self, #selector(update))
        digits.setAccessibilityLabel("번호 모양")
        for field in [first, second] {
            field.delegate = self
            // A long name goes on to the side and not below.
            field.usesSingleLineMode = true
            field.cell?.isScrollable = true
        }
        let cancel = NSButton(title: "취소", target: self, action: #selector(cancelled))
        cancel.keyEquivalent = "\u{1b}"
        (accept.target, accept.action, accept.keyEquivalent) = (self, #selector(accepted), "\r")
        message.lineBreakMode = .byTruncatingTail
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let title = Studio.label("항목 \(entries.count)개의 이름 바꾸기", font: .systemFont(ofSize: 14, weight: .semibold), color: Studio.ink)
        let form = Studio.row([labels.0, first.size(width: 190), labels.1, second.size(width: 150), digits, NSView()], spacing: 8)
        view = Studio.column([title, modes, form, preview().size(height: 260), Studio.row([message, NSView(), cancel, accept])], spacing: 14, inset: 20)
            .size(width: 660)
        showMode()
    }

    private func preview() -> NSScrollView {
        for (key, title) in [("old", "지금 이름"), ("new", "새 이름")] {
            let column = NSTableColumn(identifier: .init(key))
            (column.title, column.width) = (title, 300)
            table.addTableColumn(column)
        }
        // A new style makes a table ask for its rows, and there are no names yet.
        (table.style, table.rowHeight) = (.fullWidth, 22)
        (table.dataSource, table.delegate) = (self, self)
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        return scroll
    }

    // MARK: Rules

    @objc private func switchMode() {
        typed[mode] = (first.stringValue, second.stringValue)
        mode = Mode(rawValue: modes.selectedSegment) ?? .number
        showMode()
        view.window?.makeFirstResponder(first)
    }

    private func showMode() {
        (labels.0.stringValue, labels.1.stringValue) = mode.labels
        (first.stringValue, second.stringValue) = typed[mode] ?? ("", "")
        first.setAccessibilityLabel(mode.labels.0)
        second.setAccessibilityLabel(mode.labels.1)
        digits.isHidden = mode != .number
        update()
    }

    private var rule: BatchName? {
        switch mode {
        case .number:
            Int(second.stringValue.trimmingCharacters(in: .whitespaces)).map {
                .number(first.stringValue, start: $0, digits: digits.indexOfSelectedItem + 1)
            }
        case .replace: .replace(first.stringValue, with: second.stringValue)
        case .add: .add(before: first.stringValue, after: second.stringValue)
        }
    }

    func controlTextDidChange(_ notification: Notification) { update() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        LineKeys.shared.control(control, textView: textView, doCommandBy: command)
    }

    @objc func update() {
        defer { table.reloadData() }
        accept.isEnabled = false
        problems = [:]
        guard let rule else {
            names = entries.map(\.name)
            message.stringValue = "시작 번호를 정수로 입력하십시오."
            message.textColor = .systemRed
            return
        }
        names = rule.names(for: entries)
        switch contents {
        case nil:
            message.stringValue = "기존 이름을 확인하는 중…"
            message.textColor = Studio.muted
        case .failure(let error):
            message.stringValue = "폴더를 읽지 못했습니다. \(error.localizedDescription)"
            message.textColor = Studio.ink
            message.toolTip = message.stringValue
        case .success(let folders):
            checkNames(in: folders)
        }
    }

    private func checkNames(in folders: Contents) {
        for (folder, contents) in folders {
            let rows = rowsByFolder[folder, default: []]
            let issues = BatchName.problems(rows.map { names[$0] }, for: rows.map { entries[$0] }, others: contents.names, exact: contents.exact)
            for (index, issue) in issues { problems[rows[index]] = issue }
        }
        let changes = zip(names, entries).filter { $0 != $1.name }.count
        let problem = problems.min { $0.key < $1.key }
        message.stringValue = problem.map { "‘\(names[$0.key])’: \($0.value)" } ?? (changes == 0 ? "바뀌는 이름이 없습니다." : "이름 \(changes)개가 바뀝니다.")
        message.textColor = problem == nil ? Studio.muted : .systemRed
        accept.isEnabled = problem == nil && changes > 0
    }

    @objc private func cancelled() { done([]) }
    @objc private func accepted() { done(names) }

    // MARK: Preview

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let isNew = column?.identifier.rawValue == "new"
        let text = isNew ? names[row] : entries[row].name
        let label = Studio.label(text, color: isNew && problems[row] != nil ? .systemRed : text == entries[row].name ? Studio.muted : Studio.ink)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let cell = NSTableCellView()
        cell.toolTip = isNew ? problems[row] ?? text : text
        cell.pin(Studio.row([label], inset: 4))
        return cell
    }
}

extension BrowserWindowController {
    func showBatchRename() {
        let entries = focused.selection
        guard entries.count > 1, let window, window.attachedSheet == nil else { return }
        let items = entries.map { Mark($0.url) }
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        sheet.contentViewController = BatchRenameController(entries, ops: focused.session.ops) { [weak self, weak sheet] names in
            if let sheet { window.endSheet(sheet) }
            // An unchanged item must not be unlocked just because it was in the preview.
            let changes = zip(items, names).filter { $0.url.lastPathComponent != $1 }
            if !changes.isEmpty { self?.rename(changes.map(\.0), to: changes.map(\.1)) }
        }
        window.beginSheet(sheet)
    }

    private func rename(_ items: [Mark], to names: [String]) {
        let urls = items.map(\.url)
        let operation = FileOperation("\(FileOperation.name(urls)) 이름 바꾸기", undo: "이름 바꾸기") { ops, job, questions in
            items.onOriginals(together: true) { current in
                questions.changing(current, ops, job: job) { ops.rename(current, to: names, job: job) }
            }
        }
        (operation.items, operation.changesItems, operation.isQuick, operation.selectsResults) = (urls, true, true, true)
        run(operation)
    }
}
