import AppKit
import IHateFinderCore

/// One session's list, address bar, filter and subfolder search.
@MainActor
final class FilePaneController: NSViewController, NSTextFieldDelegate, NSSearchFieldDelegate {
    enum Search: Equatable {
        case running
        case found([FileEntry], issues: [String])
        case failed(String)
    }

    /// What the list shows: the folder, its items whose names match, or a subfolder search.
    enum Lens: Equatable {
        case all
        case filter(String)
        case search(String, Search)

        var saved: BrowserSession.Lens {
            switch self {
            case .all: .all
            case .filter(let query): .filter(query)
            case .search(let query, _): .search(query)
            }
        }
    }

    enum Scroll { case keep, top, offset(Double) }

    let session: BrowserSession
    weak var browser: BrowserWindowController?
    let pathField = NSTextField()
    let pathControl = NSPathControl()
    let filterField = NSSearchField()
    let searchField = NSSearchField()
    lazy var scope = NSSegmentedControl(labels: ["현재", "하위 포함"], trackingMode: .selectOne, target: self, action: #selector(switchScope))
    lazy var searchBar: NSStackView = {
        scope.controlSize = .small
        scope.setAccessibilityLabel("검색 범위")
        let close = StudioButton("검색 닫기", symbol: "xmark", action: #selector(endSearch), hint: "Esc")
        close.target = self
        let bar = Studio.row([filterField, searchField, scope, close], spacing: 4)
        bar.distribution = .fill
        bar.isHidden = true
        return bar
    }()
    let table = FileTableView()
    let completions = NSTableView()
    let status = Studio.label("")
    let scroll = NSScrollView()
    let thumbnailCache = NSCache<NSURL, NSImage>()
    private(set) var rows: [FileEntry] = []
    var lens = Lens.all
    var candidates: [URL] = []
    private(set) var thumbnails = false
    private var pendingReveal: (urls: [URL], rename: Bool)?
    /// Called after the list is redrawn.
    var onShow: (() -> Void)?
    let drag = DragReader()
    let completionScroll = NSScrollView()
    let heading = Studio.label("", font: .systemFont(ofSize: 22, weight: .bold), color: Studio.ink)
    private let count = Studio.label("")
    let emptyMessage = Studio.label("", font: Studio.nameFont)
    let create = StudioButton("새 폴더", action: #selector(BrowserWindowController.newFolder))
    let empty = StudioButton("비우기", action: #selector(BrowserWindowController.emptyTrash))
    private var shown: (url: URL, revision: Int, entries: [FileEntry])
    var searchJob: FileJob?
    var completionTicket = 0
    var waitingView: BrowserSession.View?
    lazy var completionHeight = completionScroll.heightAnchor.constraint(equalToConstant: 0)

    init(session: BrowserSession) {
        self.session = session
        shown = (session.url, -1, [])
        super.init(nibName: nil, bundle: nil)
        session.onChange = { [weak self] in self?.sessionChanged() }
        session.captureView = { [weak self] in self?.leaving() ?? BrowserSession.View() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The Trash by its name, since its folder is called .Trash.
    var folderName: String { showsTrash ? "휴지통" : shown.url.lastPathComponent }
    private var showsTrash: Bool { shown.url.path == session.ops.trashFolder.path }
    var isInTrash: Bool { session.ops.isInTrash(session.url) }
    var isRenaming: Bool { table.isEditingName }
    var isSearching: Bool { lens.saved.isSearch }
    var selection: [FileEntry] { table.selectedRowIndexes.filter(rows.indices.contains).map { rows[$0] } }
    var selectedURLs: [URL] { selection.map(\.url) }

    override func loadView() {
        let root = StudioCanvas()
        table.configure(pane: self)
        let completion = NSTableColumn(identifier: .init("completion"))
        completion.resizingMask = .autoresizingMask
        completions.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        completions.addTableColumn(completion)
        completions.headerView = nil
        completions.rowHeight = 24
        completions.dataSource = self
        completions.delegate = self
        completions.target = self
        completions.doubleAction = #selector(commitCompletion)
        completionScroll.documentView = completions
        completionScroll.isHidden = true
        configure(field: pathField, placeholder: "경로를 입력하거나 Command-L을 누르세요")
        configure(search: filterField, placeholder: "이 폴더에서 이름 거르기")
        configure(search: searchField, placeholder: "이 폴더와 하위 폴더에서 이름 검색")
        pathControl.isEditable = false
        pathControl.focusRingType = .none
        pathControl.setAccessibilityLabel("현재 폴더 경로")
        pathControl.target = self
        pathControl.action = #selector(openPathComponent)
        pathControl.setDraggingSourceOperationMask([], forLocal: true)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = Studio.card
        root.pin(listLayout())
        emptyMessage.translatesAutoresizingMaskIntoConstraints = false
        emptyMessage.lineBreakMode = .byTruncatingTail
        root.addSubview(emptyMessage)
        NSLayoutConstraint.activate([
            emptyMessage.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyMessage.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            emptyMessage.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -12),
        ])
        view = root
        sessionChanged()
        session.reload()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        table.fitColumns(to: scroll.contentSize.width)
    }

    private func listLayout() -> NSView {
        pathField.isHidden = true
        heading.lineBreakMode = .byTruncatingMiddle
        status.lineBreakMode = .byTruncatingMiddle
        status.maximumNumberOfLines = 1
        for field in [heading, status, pathControl, pathField, filterField, searchField] as [NSView] {
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        pathControl.setContentHuggingPriority(.defaultLow, for: .horizontal)
        create.target = browser
        create.toolTip = "새 폴더 (Command-Shift-N)"
        empty.target = browser
        empty.toolTip = "휴지통 비우기 (Command-Shift-Delete)"
        let title = WindowTitleArea(Studio.row([heading, count, NSView(), create, empty], spacing: 10, inset: 8))
        return Studio.column([title.size(height: 44), pathField.size(height: 32), completionScroll,
                              searchBar.size(height: 30), scroll, status], spacing: 6, inset: 12)
    }

    private func configure(field: NSTextField, placeholder: String) {
        let cell = StudioFieldCell(textCell: "")
        cell.isEditable = true
        cell.usesSingleLineMode = true
        cell.lineBreakMode = .byTruncatingMiddle
        cell.placeholderString = placeholder
        field.cell = cell
        field.font = Studio.pathFont
        field.textColor = Studio.ink
        field.focusRingType = .none
        field.delegate = self
        field.target = self
        field.action = #selector(commitPath)
    }

    private func configure(search field: NSSearchField, placeholder: String) {
        field.placeholderString = placeholder
        field.font = Studio.metaFont
        field.focusRingType = .none
        field.sendsSearchStringImmediately = true
        field.delegate = self
        field.isHidden = true
    }

    // MARK: Showing the session

    func sessionChanged() {
        guard isViewLoaded else { return }
        if !isRenaming, shown.revision != session.revision {
            adoptListing()
        } else if !isRenaming, !isSearching, shown.entries != session.entries {
            showRows(selecting: Set(selectedURLs), scroll: .keep)
        }
        if pathField.currentEditor() == nil { pathField.stringValue = shown.url.path }
        heading.stringValue = folderName
        heading.toolTip = shown.url.path
        pathControl.url = shown.url
        pathControl.toolTip = shown.url.path
        updateStatus()
    }

    /// A new listing: a back/forward/visit restores its view, a new folder starts fresh, a refresh keeps the view.
    private func adoptListing() {
        let newFolder = session.url != shown.url
        let view = session.arrived ?? (newFolder ? BrowserSession.View() : currentView)
        if newFolder, pendingReveal?.urls.first?.deletingLastPathComponent().standardizedFileURL != session.url { pendingReveal = nil }
        thumbnailCache.removeAllObjects()
        shown = (session.url, session.revision, session.entries)
        if newFolder { dismissCompletions() }
        switch view.lens {
        case .all: setLens(.all)
        case .filter(let query): setLens(.filter(query))
        // A change in the folder leaves its search alone; a busy folder would otherwise restart it forever.
        case .search where !newFolder && session.arrived == nil: break
        case .search(let query): return runSearch(query, restoring: view)
        }
        showRows(selecting: view.selection, scroll: view.scroll.map(Scroll.offset) ?? .top)
    }

    /// What this visit looks like now; a search still running keeps the view it is about to restore.
    private var currentView: BrowserSession.View {
        waitingView ?? BrowserSession.View(selection: Set(selectedURLs), scroll: offset, lens: lens.saved)
    }

    private func leaving() -> BrowserSession.View {
        dismissCompletions()
        return currentView
    }

    /// Reads the folder again and, unlike a change in the folder, repeats its search.
    func refresh() {
        session.reload()
        if case .search(let query) = lens.saved { runSearch(query, restoring: currentView) }
    }

    private var offset: Double { Double(scroll.contentView.bounds.origin.y) }

    func showRows(selecting selection: Set<URL>, scroll position: Scroll) {
        guard !isRenaming else { return }
        let previous = offset
        shown.entries = session.entries
        rows = switch lens {
        case .all: session.entries
        case .filter(let query): session.entries.filtered(query)
        case .search(_, .found(let entries, _)): entries
        case .search: []
        }
        table.reloadData()
        table.selectRowIndexes(IndexSet(rows.indices.filter { selection.contains(rows[$0].url) }), byExtendingSelection: false)
        view.layoutSubtreeIfNeeded()
        switch position {
        case .keep: scrollTo(previous)
        case .top: table.scrollRowToVisible(0)
        case .offset(let y): scrollTo(y)
        }
        applyPendingReveal()
        updateStatus()
        onShow?()
    }

    private func scrollTo(_ y: Double) {
        let clip = scroll.contentView
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: y), size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
    }

    func updateStatus() {
        let (text, color) = summary()
        count.stringValue = "\(rows.count)개 항목"
        emptyMessage.isHidden = !rows.isEmpty
        if rows.isEmpty { emptyMessage.stringValue = emptyDescription }
        status.stringValue = text
        status.textColor = color
        status.toolTip = text
        browser?.paneChanged(self)
    }

    private var emptyDescription: String {
        switch (session.load, lens) {
        case (.loading, _): "폴더를 읽는 중…"
        case (.failed, _): "폴더를 열 수 없습니다"
        case (_, .search(_, .running)): "하위 폴더 검색 중…"
        case (_, .search(_, .failed)): "검색하지 못했습니다"
        case (_, .search(let query, _)) where query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty: "검색할 이름을 입력하세요"
        case (_, .search(_, .found(_, let issues))) where !issues.isEmpty: "일부 폴더를 검색하지 못했습니다"
        case (_, .filter("")), (_, .all): "이 폴더는 비어 있습니다"
        default: "일치하는 항목이 없습니다"
        }
    }

    func summary() -> (String, NSColor) {
        switch (session.load, lens) {
        case (.loading(let url), _): ("불러오는 중… \(url.path)", Studio.muted)
        case let (.failed(url, message), _): ("\(url.path): \(message)", .systemRed)
        case _ where session.notice != nil: (session.notice ?? "", Studio.muted)
        case (_, .search(_, .running)): ("하위 폴더 검색 중… \(session.url.path)", Studio.muted)
        case (_, .search(_, .failed(let message))): ("검색하지 못했습니다: \(message)", .systemRed)
        case let (_, .search(_, .found(entries, issues))) where !issues.isEmpty:
            ("부분 검색 · 확인된 결과 \(entries.count)개 · 선택 \(selection.count)개 · 검색하지 못한 경로 \(issues.count)개\n"
                + issues.joined(separator: "\n"), .systemOrange)
        case (_, .search(_, .found(let entries, _))): ("하위 폴더 검색 \(entries.count)개 · 선택 \(selection.count)개 · \(session.url.path)", Studio.muted)
        default: (folderSummary(), Studio.muted)
        }
    }

    private func folderSummary() -> String {
        let count = rows.count < session.entries.count ? "\(session.entries.count)개 중 \(rows.count)개 표시" : "\(rows.count)개 항목"
        let selected = selection
        guard !selected.isEmpty else { return count }
        guard selected.contains(where: { !$0.isDirectory }) else { return "\(count), 폴더 \(selected.count)개 선택" }
        let size = selected.fileBytes.map { ", " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
        return "\(count) · 선택 \(selected.count)개\(size)"
    }

    func setFocusedLook(_ focused: Bool) {
        heading.textColor = focused ? Studio.accent : Studio.ink
        // The status bar shows a running operation, so a folder that cannot be opened is explained here.
        let hiddenFailure = if case .failed = session.load { browser?.busy == true } else { false }
        status.isHidden = browser?.dual != true && !hiddenFailure
        create.isHidden = browser?.dual == true || showsTrash
        empty.isHidden = !showsTrash
    }

}

// MARK: Navigation and selection

extension FilePaneController {

    func navigate(to url: URL) {
        session.navigate(to: url)
    }

    func goUp() {
        let origin = session.url
        if session.goUp() { pendingReveal = ([origin], false) }
    }

    func reveal(_ url: URL, rename: Bool) {
        pendingReveal = ([url], rename)
        applyPendingReveal()
    }

    /// Resolve the finished destinations against the post-operation listing, not the old rows.
    func selectAfterReload(_ urls: [URL]) {
        pendingReveal = (urls, false)
    }

    private func applyPendingReveal() {
        guard let pending = pendingReveal, !isRenaming else { return }
        let paths = Set(pending.urls.map { $0.standardizedFileURL.path })
        if case .filter = lens, !paths.isSubset(of: rows.map({ $0.url.path })), session.entries.contains(where: { paths.contains($0.url.path) }) {
            setLens(.all)
            rows = session.entries
            table.reloadData()
        }
        let indexes = IndexSet(rows.indices.filter { paths.contains(rows[$0].url.path) })
        guard let first = indexes.first else { return }
        pendingReveal = nil
        table.selectRowIndexes(indexes, byExtendingSelection: false)
        table.scrollRowToVisible(first)
        if pending.rename { DispatchQueue.main.async { [weak self] in self?.beginRename() } }
    }

    @objc private func openPathComponent() {
        if let url = pathControl.clickedPathItem?.url { navigatePathComponent(to: url) }
    }

    /// Going up selects the child that leads back to where the pane was.
    func navigatePathComponent(to url: URL) {
        browser?.focus(self)
        view.window?.makeFirstResponder(table)
        let target = url.standardizedFileURL
        var child = session.url
        guard target != child else { return }
        while child.deletingLastPathComponent() != child, child.deletingLastPathComponent() != target {
            child = child.deletingLastPathComponent()
        }
        navigate(to: target)
        if child.deletingLastPathComponent() == target { pendingReveal = ([child], false) }
    }

    @objc func commitPath() {
        let typed = (pathField.stringValue as NSString).expandingTildeInPath
        dismissCompletions()
        navigate(to: typed.hasPrefix("/") ? URL(fileURLWithPath: typed) : session.url.appendingPathComponent(typed))
        view.window?.makeFirstResponder(table)
    }

    func focusPath() {
        if pathField.currentEditor() == nil { pathField.stringValue = session.url.path }
        pathField.isHidden = false
        view.layoutSubtreeIfNeeded()
        view.window?.makeFirstResponder(pathField)
        pathField.currentEditor()?.selectAll(nil)
    }

    /// Shows a search result's folder with the result selected.
    func revealOriginal() {
        guard let url = selectedURLs.first else { return }
        navigate(to: url.deletingLastPathComponent())
        pendingReveal = ([url], false)
    }

    func toggleThumbnails() {
        let selected = Set(selectedURLs)
        thumbnails.toggle()
        thumbnailCache.removeAllObjects()
        table.rowHeight = thumbnails ? 88 : 32
        table.tableColumns.first?.minWidth = thumbnails ? 220 : 148
        table.fitColumns(to: scroll.contentSize.width)
        showRows(selecting: selected, scroll: .keep)
        if let row = table.selectedRowIndexes.first { table.scrollRowToVisible(row) }
    }
}

extension FilePaneController.Lens {
    var filterQuery: String? {
        if case .filter(let query) = self { query } else { nil }
    }
}
