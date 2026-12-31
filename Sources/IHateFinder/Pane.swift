import AppKit
import IHateFinderCore

/// One session's list, address bar, filter and subfolder search.
@MainActor
final class FilePaneController: NSViewController, NSTextFieldDelegate, NSSearchFieldDelegate {
    enum Search: Equatable {
        /// With what was found so far.
        case running([FileEntry])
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
    let settings: Settings
    weak var browser: BrowserWindowController?
    let pathField = NSTextField()
    let pathControl = PathBar()
    let filterField = NSSearchField()
    let searchField = NSSearchField()
    lazy var scope = NSSegmentedControl(labels: ["현재", "하위 포함", "내 Mac"], trackingMode: .selectOne, target: self, action: #selector(switchScope))
    lazy var searchBar = makeSearchBar()
    let reach = NSPopUpButton()
    let kinds = NSPopUpButton()
    let ages = NSPopUpButton()
    let depth = NSPopUpButton()
    /// Where Spotlight looks, and for what.
    lazy var macBar = makeMacBar()
    let table = FileTableView()
    let completions = NSTableView()
    let status = StatusLine(labelWithString: "")
    let scroll = SwipeScrollView()
    let grid = FileGridView()
    let gridScroll = SwipeScrollView()
    /// Pictures of files, and on a server their icons.
    let pictures = NSCache<NSString, NSImage>()
    private(set) var rows: [FileEntry] = []
    var lens = Lens.all
    var candidates: [URL] = []
    /// The folder whose subfolders are among them.
    var completionFolder: URL?
    private(set) var isGrid = false
    var pendingReveal: Reveal?
    /// New and renamed items, which a filter does not hide until its words change.
    var spared = Set<String>()
    /// Where a range of selected items starts and where the keyboard is.
    var (anchor, lead): (Spot?, Spot?)
    var typing = TypeSelection()
    /// What was selected before a filter hid it.
    var selectedBeforeFilter = Set<URL>()
    /// The row a context menu is for.
    var menuRow: Int?
    /// While a key of the preview is carried out: the item on screen there, when several are selected.
    var previewed: URL?
    /// What the preview was given to show. It does not notice when rows change places.
    var offered: [URL] = []
    /// How far the wheel has turned toward the next size.
    var zoomed = 0.0
    /// The name being edited, and what the edit has come to.
    var renaming: Renaming?
    /// The order from before the Trash was opened, which shows what was deleted last.
    var orderOutsideTrash: Sort?
    /// Called after the list is redrawn.
    var onShow: (() -> Void)?
    let drag = DragReader()
    let hint = Hint()
    let completionScroll = NSScrollView()
    let heading = Studio.label("", font: .systemFont(ofSize: 22, weight: .bold), color: Studio.ink)
    let count = Studio.label("")
    let emptyMessage = EmptyMessage(labelWithString: "")
    let create = StudioButton("새 폴더", action: #selector(BrowserWindowController.newFolder(_:)))
    let empty = StudioButton("비우기", action: #selector(BrowserWindowController.emptyTrash))
    private var shown: (url: URL, revision: Int, entries: [FileEntry])
    /// Someone asked to see everything anew, even what looks the same.
    var redraws = false
    /// The mouse is down on the list. Rows stay where they are until it is up, as they do while a name is edited.
    var isPressed = false
    var isHeld: Bool { isRenaming || isPressed }
    /// A command may be about to follow, for what is selected now.
    private(set) var isMenuOpen = false
    /// Where items went since the folder was read. They stay selected under their new names, even while a menu is open and nothing else may be.
    private var moves = Moves()
    /// Results came that could not be shown yet.
    private var isBehind = false
    /// The rows are changing, and the selection with them. Nobody chose that.
    private(set) var isShowing = false
    var searchJob: FileJob?
    /// File operations that ended while a search was running.
    var outcomesMeanwhile: [Outcome] = []
    /// How many changes to the results are still being worked out.
    var updates = 0
    /// How often the results have been asked for in another order.
    var sorting = 0
    /// Where changes to the results are worked out.
    var resultsQueue = DispatchQueue.global(qos: .userInitiated)
    /// How often someone has chosen other items.
    private(set) var choices = 0
    /// What folders add up to, when the list shows that.
    lazy var sizes = FolderSizes { [weak self] in self?.sizesChanged() }
    var completionTicket = 0
    var way = Way()
    var waitingView: BrowserSession.View?
    lazy var completionHeight = completionScroll.heightAnchor.constraint(equalToConstant: 0)

    init(session: BrowserSession, settings: Settings, grid: Bool = false) {
        self.session = session
        self.settings = settings
        isGrid = grid
        shown = (session.url, -1, [])
        pictures.countLimit = 1_000
        super.init(nibName: nil, bundle: nil)
        session.onChange = { [weak self] in self?.sessionChanged() }
        session.captureView = { [weak self] in self?.leaving() ?? BrowserSession.View() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var folderName: String { session.ops.name(of: shown.url) }
    private var showsTrash: Bool { shown.url.path == session.ops.trashFolder.path }
    var isInTrash: Bool { session.ops.isInTrash(session.url) }
    /// Showing the Trash and not a folder inside it. Only what lies there directly can be put back or deleted.
    var isTrashItself: Bool { showsTrash && !isSearching }
    /// Asks the list for its window: `view` would load itself again when this is asked while loading.
    var isRenaming: Bool { ((list.window?.firstResponder as? NSTextView)?.delegate as? NSView).map { row(of: $0) >= 0 } == true }
    /// The view that shows the rows now and takes the keyboard.
    var list: NSView { isGrid ? grid : table }
    var listScroll: NSScrollView { isGrid ? gridScroll : scroll }
    var isSearching: Bool { lens.saved.isSearch }
    /// What a command is about: everything selected, or for a key of the preview the item on screen there.
    var selection: [FileEntry] { previewed.map { url in chosen.filter { $0.url == url } } ?? chosen }
    var chosen: [FileEntry] { table.selectedRowIndexes.filter(rows.indices.contains).map { rows[$0] } }
    var selectedURLs: [URL] { selection.map(\.url) }
    /// The item that takes over when the selected ones go away: the one after them, else the one before.
    var neighbor: URL? {
        let selected = table.selectedRowIndexes
        guard let last = selected.last else { return nil }
        let row = last + 1 < rows.count ? last + 1 : rows.indices.last { !selected.contains($0) }
        return row.map { rows[$0].url }
    }

    override func loadView() {
        view = makeView()
        // The choice may have changed since the window was made.
        var order = session.sort
        order.foldersFirst = settings.current.foldersFirst
        session.setSort(order)
        folderChanged()
        sessionChanged()
        session.reload()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(menuOpened), name: NSMenu.didBeginTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(menuClosed), name: NSMenu.didEndTrackingNotification, object: nil)
    }

    @objc private func menuOpened() { isMenuOpen = true }

    /// AppKit sends the chosen command right after this.
    @objc private func menuClosed() {
        DispatchQueue.main.async { [weak self] in
            self?.isMenuOpen = false
            self?.previewed = nil
            self?.catchUp()
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        table.fitColumns(to: scroll.contentSize.width)
    }

    // MARK: Showing the session

    func sessionChanged() {
        guard isViewLoaded else { return }
        // While the folder is read again, a listing held back by a rename is out of date and would show the old name once more.
        let isHeldBack = isHeld || (session.isLoading && shown.revision != session.revision)
        if !isHeldBack, shown.revision != session.revision {
            adoptListing()
        } else if !isHeldBack, !isSearching, shown.entries != session.entries {
            showRows(selecting: Set(selectedURLs), scroll: .keep)
            showSelection()
        }
        stayHere()
        if pathField.currentEditor() == nil { pathField.stringValue = shown.url.path }
        heading.stringValue = folderName
        heading.toolTip = shown.url.path
        pathControl.url = shown.url
        pathControl.toolTip = shown.url.path
        updateStatus()
    }

    /// Shows what came in while it could not be shown. After a new name the folder is read again anyway, and until then the old one must not come back.
    func catchUp() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            sessionChanged()
            if isBehind, isSearching || !redraws { showRows(selecting: Set(selectedURLs), scroll: .keep) }
            applyPendingReveal()
        }
    }

    /// Someone chose something. That goes before what was about to be selected, unless it was chosen on the way to another folder.
    func selectionChosen() {
        choices += 1
        session.dismissFailure()
        selectedBeforeFilter = []
        if !session.isNavigating { pendingReveal = nil }
    }

    /// A new listing: a back/forward/visit restores its view, a new folder starts fresh, a refresh keeps the view.
    private func adoptListing() {
        // From now on everything has the name it is listed under.
        defer { moves = Moves() }
        let newFolder = session.url != shown.url
        let isNews = !session.isSameAsBefore || shown.revision + 1 != session.revision || session.arrived != nil || redraws || pendingReveal != nil
        guard newFolder || isNews else {
            (shown.revision, shown.entries) = (session.revision, session.entries)
            onShow?()
            return
        }
        followSelection(moves)
        redraws = false
        var view = session.arrived ?? (newFolder ? BrowserSession.View() : currentView)
        let isAhead = (newFolder || session.arrived != nil) && way.arrive(at: view)
        if isAhead { (view.lens, pendingReveal) = (lens.saved, nil) }
        if newFolder, pendingReveal?.urls.first?.deletingLastPathComponent().standardizedFileURL.path != session.url.path { pendingReveal = nil }
        shown = (session.url, session.revision, session.entries)
        if newFolder {
            dismissCompletions()
            typing = TypeSelection()
            (anchor, lead, spared, selectedBeforeFilter) = (nil, nil, [], [])
            folderChanged()
        }
        switch view.lens {
        case .all: setLens(.all)
        case .filter(let query): setLens(.filter(query))
        // A change in the folder leaves its search alone; a busy folder would otherwise restart it forever.
        case .search where !newFolder && session.arrived == nil: break
        case .search(let query): return runSearch(query, restoring: isAhead ? nil : view)
        }
        showRows(selecting: view.selection, scroll: view.scroll.map(Scroll.offset) ?? .top)
        endReveal()
    }

    /// Everything has been read, so what is not there now will not come, and must not be selected when it turns up much later.
    func endReveal() {
        guard let pending = pendingReveal, !isHeld, !isMenuOpen, !session.isNavigating, searchJob == nil, updates == 0 else { return }
        pendingReveal = nil
        guard pending.isAskedFor, !session.includeHidden, pending.urls.contains(where: isHiddenHere) else { return }
        pendingReveal = Reveal(urls: pending.urls, act: pending.act)
        browser?.toggleHidden()
    }

    private func isHiddenHere(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL.path == session.url.path && (try? url.resourceValues(forKeys: [.isHiddenKey]))?.isHidden == true
    }

    /// What this visit looks like now; a search still running keeps the view it is about to restore.
    var currentView: BrowserSession.View {
        waitingView ?? BrowserSession.View(selection: Set(selectedURLs), scroll: offset, lens: lens.saved)
    }

    private func leaving() -> BrowserSession.View {
        // Going elsewhere is about everything here, and so are other commands that show the list anew.
        previewed = nil
        dismissCompletions()
        return way.leave() ?? currentView
    }

    /// Reads the folder again and, unlike a change in the folder, repeats its search.
    func refresh() {
        (redraws, previewed) = (true, nil)
        sizes.clear()
        session.reload()
        guard case .search(let query) = lens.saved else { return }
        session.dismissFailure()
        runSearch(query, restoring: currentView)
    }

    private func filtered(_ query: String) -> [FileEntry] {
        let matches = session.entries.filtered(query)
        guard !spared.isEmpty else { return matches }
        let paths = Set(matches.map(\.url.path)).union(spared)
        return session.entries.filter { paths.contains($0.url.path) }
    }

    private var offset: Double { Double(listScroll.contentView.bounds.origin.y) }

    func showRows(selecting selection: Set<URL>, scroll position: Scroll) {
        guard !isHeld else { return isBehind = true }
        (isBehind, isShowing) = (false, true)
        defer { isShowing = false }
        let previous = offset
        shown.entries = session.entries
        rows = switch lens {
        case .all: session.entries
        case .filter(let query): filtered(query)
        case .search(_, .found(let entries, _)), .search(_, .running(let entries)): entries
        case .search(_, .failed): []
        }
        reloadLists()
        table.selectRowIndexes(indexes(of: selection), byExtendingSelection: false)
        discardMissingSpots()
        showSelectionInGrid()
        view.layoutSubtreeIfNeeded()
        switch position {
        case .keep: scrollTo(previous)
        case .top: if isGrid { scrollTo(0) } else { table.scrollRowToVisible(0) }
        case .offset(let y): scrollTo(y)
        }
        applyPendingReveal()
        updatePreview()
        countFolders()
        updateStatus()
        onShow?()
    }

    private func scrollTo(_ y: Double) {
        let clip = listScroll.contentView
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: y), size: clip.bounds.size)).origin)
        listScroll.reflectScrolledClipView(clip)
    }

    /// Fills the rows on screen again. `reloadData` would build the views of each of them anew.
    private func reloadLists() {
        // AppKit lets new rows fade in, which only keeps people waiting.
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        table.noteNumberOfRowsChanged()
        var ready = IndexSet()
        table.enumerateAvailableRowViews { [rows] _, row in if rows.indices.contains(row) { ready.insert(row) } }
        table.reloadData(forRowIndexes: ready, columnIndexes: IndexSet(table.tableColumns.indices))
        NSAnimationContext.endGrouping()
        if isGrid { grid.reloadData() }
    }

    /// Brings the selection into view, after the order has changed.
    func showSelection() {
        table.selectedRowIndexes.first.map(showRow)
    }

    func showRow(_ row: Int) {
        if isGrid { grid.scrollToItems(at: [IndexPath(item: row, section: 0)], scrollPosition: .nearestHorizontalEdge) } else { table.scrollRowToVisible(row) }
    }

    /// The row whose name field this is, or -1.
    func row(of field: NSView) -> Int { isGrid ? grid.row(for: field) : table.row(for: field) }

    func updateStatus() {
        let (text, color) = summary()
        let emptyState = rows.isEmpty ? emptyDescription : nil
        count.stringValue = emptyState?.confirmed == false ? "" : "\(rows.count)개 항목"
        emptyMessage.isHidden = emptyState == nil
        if let emptyState { emptyMessage.stringValue = emptyState.message }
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
    /// Whether the last listing is on screen.
    var isUpToDate: Bool { shown.revision == session.revision }

    /// Remembers what became of the items, until the folder has been read again.
    func follow(_ outcomes: [Outcome]) {
        moves.add(outcomes)
        guard lens.filterQuery != nil else { return }
        // Those that only have another name stay, whether it matches or not.
        let isHere = { (url: URL) in url.deletingLastPathComponent().path == self.session.url.path }
        let renamed = outcomes.filter { outcome in isHere(outcome.source) && outcome.undo.contains { $0.origin == outcome.source } }
        spared.formUnion(renamed.compactMap(\.destination).filter(isHere).map(\.path))
    }

    /// The rows of these items, under whatever name they have now. Results of a search are brought up to date in another way.
    private func indexes(of selection: Set<URL>) -> IndexSet {
        guard !moves.isEmpty, !isSearching else { return IndexSet(rows.indices.filter { selection.contains(rows[$0].url) }) }
        let shown = Set(rows.map(\.url.path))
        let paths = Set(selection.map { url in moves.place(of: url).flatMap { shown.contains($0.path) ? $0.path : nil } ?? url.path })
        return IndexSet(rows.indices.filter { paths.contains(rows[$0].url.path) })
    }

    func applyPendingReveal() {
        guard let pending = pendingReveal, !isHeld, !isMenuOpen, !session.isNavigating else { return }
        isShowing = true
        defer { isShowing = false }
        let paths = Set(pending.urls.map { $0.standardizedFileURL.path })
        if case .filter(let query) = lens, !paths.isSubset(of: rows.map({ $0.url.path })), session.entries.contains(where: { paths.contains($0.url.path) }) {
            spared.formUnion(paths)
            rows = filtered(query)
            reloadLists()
        }
        let indexes = IndexSet(rows.indices.filter { paths.contains(rows[$0].url.path) })
        guard let first = indexes.first else { return }
        if !pending.isAskedFor || indexes.count == paths.count { pendingReveal = nil }
        (anchor, lead, selectedBeforeFilter) = (nil, nil, [])
        table.selectRowIndexes(indexes, byExtendingSelection: false)
        // The table says nothing when it had just these rows selected, but the grid may have forgotten them.
        showSelectionInGrid()
        updatePreview()
        // As many of them as fit, and the first in any case.
        indexes.last.map(showRow)
        showRow(first)
        if let act = pending.act { DispatchQueue.main.async { act() } }
    }

    func setGrid(_ on: Bool) {
        guard on != isGrid else { return }
        previewed = nil
        // The name being edited is taken while its field can still be found.
        if isRenaming { view.window?.makeFirstResponder(list) }
        let hadFocus = view.window?.firstResponder === list
        let selected = Set(selectedURLs)
        isGrid = on
        // The grid still counts the files it showed last.
        grid.reloadData()
        scroll.isHidden = on
        gridScroll.isHidden = !on
        view.layoutSubtreeIfNeeded()
        showRows(selecting: selected, scroll: .top)
        showSelection()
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
        sort(by: column, ascending: session.sort.column == column && !sortsByFolder ? !session.sort.ascending : column.startsAscending)
    }

    /// Results can also be in the order of their places.
    func sort(ascending: Bool) {
        guard sortsByFolder else { return sort(by: session.sort.column, ascending: ascending) }
        table.sortDescriptors = [NSSortDescriptor(key: FileTableView.location, ascending: ascending)]
    }

    var isAscending: Bool { sortsByFolder ? table.sortDescriptors.first?.ascending == true : session.sort.ascending }

    func sort(by column: SortColumn, ascending: Bool) {
        table.sortDescriptors = [NSSortDescriptor(key: column.rawValue, ascending: ascending)]
        table.fitColumns(to: table.enclosingScrollView?.contentSize.width ?? 0)
    }

    func refreshCutAppearance() {
        table.refreshCutAppearance()
        for case let cell as GridCell in grid.visibleItems() {
            guard let row = grid.indexPath(for: cell)?.item, rows.indices.contains(row) else { continue }
            cell.view.alphaValue = strength(of: rows[row])
        }
    }

    /// Items about to be moved, and hidden ones, are paler than the rest.
    func strength(of entry: FileEntry) -> CGFloat {
        browser?.clipboard.isCut(entry.url) == true ? 0.45 : entry.isHidden ? 0.6 : 1
    }

    /// The window is gone.
    func stop() {
        searchJob?.cancel()
        sizes.stop()
        session.isWatching = false
    }
}

extension FilePaneController.Lens {
    var filterQuery: String? {
        if case .filter(let query) = self { query } else { nil }
    }

    /// What was typed.
    var words: String {
        switch self {
        case .all: ""
        case .filter(let query): query
        case .search(let query, _): query.text
        }
    }
}
