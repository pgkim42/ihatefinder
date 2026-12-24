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

    /// What the list shows: the folder, its items whose names match, or a search of its subfolders or the whole Mac.
    enum Lens: Equatable {
        case all
        case filter(String)
        case search(SearchQuery, Search)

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
    lazy var scope = NSSegmentedControl(labels: ["현재", "하위 포함", "내 Mac"], trackingMode: .selectOne, target: self, action: #selector(switchScope))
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
    let kinds = NSPopUpButton()
    let ages = NSPopUpButton()
    let depth = NSPopUpButton()
    /// The conditions of a search of the whole Mac.
    lazy var macBar: NSStackView = {
        kinds.addItems(withTitles: SpotlightQuery.Kind.allCases.map(\.title))
        ages.addItems(withTitles: SpotlightQuery.Age.allCases.map(\.title))
        depth.addItems(withTitles: ["이름과 내용", "이름만"])
        for (popup, label) in [(kinds, "종류"), (ages, "수정한 날짜"), (depth, "찾을 곳")] {
            (popup.controlSize, popup.font) = (.small, Studio.metaFont)
            (popup.target, popup.action) = (self, #selector(changeConditions))
            popup.setAccessibilityLabel(label)
            popup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let bar = Studio.row([kinds, ages, depth, NSView()], spacing: 6)
        bar.isHidden = true
        return bar
    }()
    let table = FileTableView()
    let completions = NSTableView()
    let status = StatusLine(labelWithString: "")
    let scroll = NSScrollView()
    let grid = FileGridView()
    let gridScroll = NSScrollView()
    let pictures = NSCache<NSString, NSImage>()
    private(set) var rows: [FileEntry] = []
    var lens = Lens.all
    var candidates: [URL] = []
    private(set) var isGrid = false
    private var pendingReveal: (urls: [URL], rename: Bool)?
    /// The rows are changing, and the selection with them. Nobody chose that.
    private(set) var isShowing = false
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

    init(session: BrowserSession, grid: Bool = false) {
        self.session = session
        isGrid = grid
        shown = (session.url, -1, [])
        super.init(nibName: nil, bundle: nil)
        session.onChange = { [weak self] in self?.sessionChanged() }
        session.captureView = { [weak self] in self?.leaving() ?? BrowserSession.View() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var folderName: String { session.ops.name(of: shown.url) }
    private var showsTrash: Bool { shown.url.path == session.ops.trashFolder.path }
    var isInTrash: Bool { session.ops.isInTrash(session.url) }
    /// Asks the list for its window: `view` would load itself again when this is asked while loading.
    var isRenaming: Bool { ((list.window?.firstResponder as? NSTextView)?.delegate as? NSView).map { row(of: $0) >= 0 } == true }
    /// The view that shows the rows now and takes the keyboard.
    var list: NSView { isGrid ? grid : table }
    private var listScroll: NSScrollView { isGrid ? gridScroll : scroll }
    var isSearching: Bool { lens.saved.isSearch }
    var selection: [FileEntry] { table.selectedRowIndexes.filter(rows.indices.contains).map { rows[$0] } }
    var selectedURLs: [URL] { selection.map(\.url) }

    override func loadView() {
        let root = StudioCanvas()
        configureCompletions()
        configureLists()
        configure(field: pathField, placeholder: "경로를 입력하거나 Command-L을 누르세요")
        configure(search: filterField, placeholder: "이 폴더에서 이름 거르기")
        configure(search: searchField, placeholder: "찾을 말")
        pathControl.isEditable = false
        pathControl.focusRingType = .none
        pathControl.setAccessibilityLabel("현재 폴더 경로")
        pathControl.target = self
        pathControl.action = #selector(openPathComponent)
        pathControl.setDraggingSourceOperationMask([], forLocal: true)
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

    private func configureCompletions() {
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
    }

    /// The list and the grid lie on top of each other; one of them shows.
    private func configureLists() {
        table.configure(pane: self)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = Studio.card
        grid.configure(pane: self)
        gridScroll.documentView = grid
        gridScroll.hasVerticalScroller = true
        gridScroll.autohidesScrollers = true
        gridScroll.isHidden = !isGrid
        scroll.isHidden = isGrid
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        table.fitColumns(to: scroll.contentSize.width)
    }

    private func listLayout() -> NSView {
        pathField.isHidden = true
        heading.lineBreakMode = .byTruncatingMiddle
        status.font = Studio.metaFont
        status.lineBreakMode = .byTruncatingMiddle
        status.maximumNumberOfLines = 1
        for field in [heading, pathControl, pathField, filterField, searchField] as [NSView] {
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        pathControl.setContentHuggingPriority(.defaultLow, for: .horizontal)
        create.target = browser
        create.toolTip = "새 폴더 (Command-Shift-N)"
        empty.target = browser
        empty.toolTip = "휴지통 비우기 (Command-Shift-Delete)"
        let title = WindowTitleArea(Studio.row([heading, count, NSView(), create, empty], spacing: 10, inset: 8))
        let lists = NSView()
        lists.pin(scroll)
        lists.pin(gridScroll)
        return Studio.column([title.size(height: 44), pathField.size(height: 32), completionScroll,
                              searchBar.size(height: 30), macBar.size(height: 26), lists, status], spacing: 6, inset: 12)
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

    private var offset: Double { Double(listScroll.contentView.bounds.origin.y) }

    func showRows(selecting selection: Set<URL>, scroll position: Scroll) {
        guard !isRenaming else { return }
        isShowing = true
        defer { isShowing = false }
        let previous = offset
        shown.entries = session.entries
        rows = switch lens {
        case .all: session.entries
        case .filter(let query): session.entries.filtered(query)
        case .search(_, .found(let entries, _)): entries
        case .search: []
        }
        reloadLists()
        table.selectRowIndexes(IndexSet(rows.indices.filter { selection.contains(rows[$0].url) }), byExtendingSelection: false)
        showSelectionInGrid()
        view.layoutSubtreeIfNeeded()
        switch position {
        case .keep: scrollTo(previous)
        case .top: if isGrid { scrollTo(0) } else { table.scrollRowToVisible(0) }
        case .offset(let y): scrollTo(y)
        }
        applyPendingReveal()
        updateStatus()
        onShow?()
    }

    private func scrollTo(_ y: Double) {
        let clip = listScroll.contentView
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: y), size: clip.bounds.size)).origin)
        listScroll.reflectScrolledClipView(clip)
    }

    private func reloadLists() {
        table.reloadData()
        if isGrid { grid.reloadData() }
    }

    func showRow(_ row: Int) {
        if isGrid { grid.scrollToItems(at: [IndexPath(item: row, section: 0)], scrollPosition: .nearestHorizontalEdge) } else { table.scrollRowToVisible(row) }
    }

    /// The row whose name field this is, or -1.
    func row(of field: NSView) -> Int { isGrid ? grid.row(for: field) : table.row(for: field) }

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
        let origin = session.destination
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
            reloadLists()
        }
        let indexes = IndexSet(rows.indices.filter { paths.contains(rows[$0].url.path) })
        guard let first = indexes.first else { return }
        pendingReveal = nil
        table.selectRowIndexes(indexes, byExtendingSelection: false)
        showRow(first)
        if pending.rename { DispatchQueue.main.async { [weak self] in self?.beginRename() } }
    }

    @objc private func openPathComponent() {
        if let url = pathControl.clickedPathItem?.url { navigatePathComponent(to: url) }
    }

    /// Going up selects the child that leads back to where the pane was.
    func navigatePathComponent(to url: URL) {
        browser?.focus(self)
        view.window?.makeFirstResponder(list)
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
        view.window?.makeFirstResponder(list)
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

    func setGrid(_ on: Bool) {
        guard on != isGrid else { return }
        let hadFocus = view.window?.firstResponder === list
        let selected = Set(selectedURLs)
        isGrid = on
        scroll.isHidden = on
        gridScroll.isHidden = !on
        view.layoutSubtreeIfNeeded()
        showRows(selecting: selected, scroll: .top)
        table.selectedRowIndexes.first.map(showRow)
        if hadFocus { view.window?.makeFirstResponder(list) }
    }

    /// Where the first selected item is, for a menu to point at; the visible part of the list when it is scrolled away.
    var selectionFrame: NSRect {
        let row = table.selectedRow
        let frame = isGrid ? grid.layoutAttributesForItem(at: IndexPath(item: max(0, row), section: 0))?.frame ?? .zero : table.rect(ofRow: max(0, row))
        return frame.intersects(list.visibleRect) ? frame.intersection(list.visibleRect) : list.visibleRect
    }

    /// Choosing the current column again turns the order around, like its header does.
    func sort(by column: SortColumn) {
        let ascending = session.sort.column != column || !session.sort.ascending
        table.sortDescriptors = [NSSortDescriptor(key: column.rawValue, ascending: ascending)]
    }

    func refreshCutAppearance() {
        table.refreshCutAppearance()
        for case let cell as GridCell in grid.visibleItems() {
            cell.view.alphaValue = cell.represented.map { browser?.clipboard.isCut($0) == true } == true ? 0.45 : 1
        }
    }
}

extension FilePaneController.Lens {
    var filterQuery: String? {
        if case .filter(let query) = self { query } else { nil }
    }
}
