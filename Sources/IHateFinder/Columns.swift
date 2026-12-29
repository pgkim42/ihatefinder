import AppKit
import IHateFinderCore

/// The list's columns: the name, then those chosen in the menu of the header. Their order and widths are kept for all windows.
extension FileTableView {
    static func title(_ column: SortColumn, inTrash: Bool) -> String { inTrash && column == .added ? "삭제한 날짜" : column.title }

    /// Shows the chosen columns. The Trash leads with when things were deleted.
    func showColumns(_ settings: Preferences, inTrash: Bool, searching: Bool) {
        // The titles would slide to their places, and stand over the wrong columns meanwhile.
        NSAnimationContext.beginGrouping()
        defer { NSAnimationContext.endGrouping() }
        NSAnimationContext.current.duration = 0
        let chosen = settings.columns.filter { $0 != .name && !(inTrash && $0 == .added) }
        let wanted = [SortColumn.name.rawValue] + (searching ? [Self.location] : []) + (inTrash ? [SortColumn.added.rawValue] : []) + chosen.map(\.rawValue)
        for column in tableColumns where !wanted.contains(column.identifier.rawValue) { removeTableColumn(column) }
        for (index, key) in wanted.enumerated() {
            let title = SortColumn(rawValue: key).map { Self.title($0, inTrash: inTrash) } ?? "원래 위치"
            let current = column(withIdentifier: .init(key))
            if current < 0 { addTableColumn(makeColumn(key)) }
            let column = tableColumns[current < 0 ? numberOfColumns - 1 : current]
            column.headerCell.stringValue = title
            let width = settings.widths[key] ?? Self.widths[key] ?? 120
            if key != SortColumn.name.rawValue, key != Self.location, column.width != width { column.width = width }
            moveColumn(current < 0 ? numberOfColumns - 1 : self.column(withIdentifier: .init(key)), toColumn: index)
        }
        fitColumns(to: enclosingScrollView?.contentSize.width ?? 0)
        sizeToFit()
    }

    static let location = "location"
    private static let widths: [String: Double] = [
        SortColumn.name.rawValue: 220, SortColumn.modified.rawValue: 146, SortColumn.created.rawValue: 146, SortColumn.added.rawValue: 146,
        SortColumn.kind.rawValue: 140, SortColumn.size.rawValue: 88, location: 154,
    ]

    private func makeColumn(_ key: String) -> NSTableColumn {
        let column = NSTableColumn(identifier: .init(key))
        let isName = key == SortColumn.name.rawValue
        let header = StudioHeaderCell(textCell: "")
        header.alignment = key == SortColumn.size.rawValue ? .right : .left
        // Names begin with an icon.
        if isName { header.inset = 14 }
        column.headerCell = header
        column.width = Self.widths[key] ?? 120
        column.minWidth = isName ? 148 : 56
        column.resizingMask = isName ? [.autoresizingMask, .userResizingMask] : .userResizingMask
        column.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: SortColumn(rawValue: key)?.startsAscending ?? true)
        return column
    }

    /// Narrow panes keep the name, where a search found it, and the size, then what the list is sorted by, then whatever else has room.
    func fitColumns(to width: CGFloat) {
        guard width > 0, let name = tableColumn(withIdentifier: .init(SortColumn.name.rawValue)) else { return }
        var room = width - name.minWidth - (tableColumn(withIdentifier: .init(Self.location))?.width ?? 0)
        var changed = false
        let sorted = sortDescriptors.first?.key.flatMap(SortColumn.init)
        let others = [SortColumn.modified, .kind, .created, .added]
        for key in [.size] + others.filter({ $0 == sorted }) + others.filter({ $0 != sorted }) {
            guard let column = tableColumn(withIdentifier: .init(key.rawValue)) else { continue }
            let hides = key != .size && room < column.width
            if !hides { room -= column.width }
            changed = changed || column.isHidden != hides
            column.isHidden = hides
        }
        if changed { sizeToFit() }
    }

    /// Keeps what someone did to the header with the mouse.
    fileprivate func rememberColumns() {
        guard let pane, !pane.isSearching else { return }
        let shown = tableColumns.compactMap { SortColumn(rawValue: $0.identifier.rawValue) }.filter { $0 != .name && !(pane.isInTrash && $0 == .added) }
        pane.settings.change { settings in
            // A column hidden for want of room keeps its place too.
            // The Trash shows this one by itself, so whether it was chosen is kept.
            let added = pane.isInTrash ? settings.columns.firstIndex(of: .added) : nil
            settings.columns = shown
            if let added { settings.columns.insert(.added, at: min(added, shown.count)) }
            for column in tableColumns where !column.isHidden && column.identifier.rawValue != SortColumn.name.rawValue {
                settings.widths[column.identifier.rawValue] = Double(column.width)
            }
        }
    }

    /// Gives every column the width its text needs.
    func fitToText() {
        for (index, column) in tableColumns.enumerated() where !column.isHidden && index > 0 { column.width = fittingWidth(ofColumn: index) }
        sizeToFit()
        rememberColumns()
    }

    /// The width that shows a column's longest text, for a double click on its edge.
    func fittingWidth(ofColumn index: Int) -> CGFloat {
        guard let pane, let column = tableColumns.indices.contains(index) ? tableColumns[index] : nil else { return 100 }
        let isName = column.identifier.rawValue == SortColumn.name.rawValue
        let font = isName ? Studio.nameFont : Studio.metaFont
        // Enough to tell, without measuring a hundred thousand names.
        let widest = pane.rows.prefix(5_000).map { (pane.text($0, in: column) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return min(max(widest + (isName ? 62 : 22), column.headerCell.cellSize.width + 30, column.minWidth), 900)
    }
}

/// Tells its table when a column was dragged to another place or width.
final class FileHeaderView: NSTableHeaderView {
    override func mouseDown(with event: NSEvent) {
        let before = tableView?.tableColumns.map { "\($0.identifier.rawValue) \($0.width)" }
        super.mouseDown(with: event)
        guard let table = tableView as? FileTableView, table.tableColumns.map({ "\($0.identifier.rawValue) \($0.width)" }) != before else { return }
        table.rememberColumns()
    }
}

extension FilePaneController {
    /// What a cell of the list says.
    func text(_ entry: FileEntry, in column: NSTableColumn) -> String {
        switch SortColumn(rawValue: column.identifier.rawValue) {
        case .name: entry.title
        case .modified: Studio.modifiedDate(entry.modified)
        case .created: Studio.modifiedDate(entry.created)
        case .added: Studio.modifiedDate(entry.added)
        case .kind: entry.kind
        case .size: (entry.size ?? sizes[entry.url]).map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—"
        case nil: location(of: entry.url)
        }
    }

    func location(of url: URL) -> String {
        let parent = url.deletingLastPathComponent().path
        let base = session.url.path
        if parent == base { return "현재 폴더" }
        if case .search(.mac, _) = lens { return (parent as NSString).abbreviatingWithTildeInPath }
        let prefix = base == "/" ? base : base + "/"
        return parent.hasPrefix(prefix) ? String(parent.dropFirst(prefix.count)) : parent
    }

    func tableView(_ tableView: NSTableView, sizeToFitWidthOfColumn column: Int) -> CGFloat {
        (tableView as? FileTableView)?.fittingWidth(ofColumn: column) ?? 100
    }

    /// The name stays in front, and where a search found something next to it.
    func tableView(_ tableView: NSTableView, shouldReorderColumn column: Int, toColumn target: Int) -> Bool {
        let fixed = isSearching ? 1 : 0
        return column > fixed && (target == -1 || target > fixed)
    }

    func showColumns() {
        table.showColumns(settings.current, inTrash: isInTrash, searching: isSearching)
        // A column that goes away takes the arrow along.
        if table.sortDescriptors.isEmpty || (!isSearching && sortsByFolder) { sort(by: session.sort.column, ascending: session.sort.ascending) }
    }

    /// Another folder is on screen. The Trash shows what was deleted last, and leaves the order of other folders alone.
    func folderChanged() {
        settings.keep { $0.visit(session.url) }
        if settings.current.sidebarFollows, browser?.focused === self { browser?.tree.show(session.url) }
        let showsTrash = session.url.path == session.ops.trashFolder.path
        if showsTrash, orderOutsideTrash == nil {
            orderOutsideTrash = session.sort
            sort(by: .added, ascending: false)
        } else if !isInTrash, let order = orderOutsideTrash {
            orderOutsideTrash = nil
            sort(by: order.column, ascending: order.ascending)
        }
        showColumns()
        sizes.clear()
    }

    /// Follows preferences that another window may have changed.
    func settingsChanged() {
        guard isViewLoaded else { return }
        showColumns()
        grid.show(pictureSize: settings.current.pictureSize)
        if session.sort.foldersFirst != settings.current.foldersFirst {
            var order = session.sort
            order.foldersFirst = settings.current.foldersFirst
            sortChanged(order)
        }
        countFolders()
        showSizes()
    }

    /// Dates of today and yesterday are written as such.
    func redrawDates() {
        guard isViewLoaded, !isRenaming else { return }
        table.enumerateAvailableRowViews { [self] row, number in
            guard rows.indices.contains(number) else { return }
            for (index, column) in table.tableColumns.enumerated() where index < row.numberOfColumns {
                let isDate = [.modified, .created, .added].contains(SortColumn(rawValue: column.identifier.rawValue))
                if isDate { (row.view(atColumn: index) as? NameCell)?.textField?.stringValue = text(rows[number], in: column) }
            }
        }
    }

    // MARK: What folders add up to

    /// Starts adding up the folders on screen when the list is meant to show that, and the packages whose size macOS does not know.
    func countFolders() {
        guard settings.current.showsFolderSizes else {
            sizes.clear()
            return sizesChanged()
        }
        let folders = rows.filter { $0.size == nil && !$0.isLink && ($0.isDirectory || $0.isPackage) }
        sizes.count(folders, in: isSearching ? session.entries + rows : session.entries)
    }

    func sizesChanged() {
        showSizes()
        // Folders change places once, when all of them are known, and not under someone's hands with every sum.
        guard sizes.isDone else { return }
        let sums = sizes.sums
        guard sums != session.sums else { return }
        session.setSums(sums)
        if isSearching, session.sort.column == .size, !sortsByFolder { sortResults() }
        updateStatus()
    }

    private func showSizes() {
        guard let column = table.tableColumn(withIdentifier: .init(SortColumn.size.rawValue)) else { return }
        let index = table.column(withIdentifier: column.identifier)
        table.enumerateAvailableRowViews { [self] row, number in
            guard rows.indices.contains(number), rows[number].size == nil, index < row.numberOfColumns else { return }
            (row.view(atColumn: index) as? NameCell)?.textField?.stringValue = text(rows[number], in: column)
        }
    }
}

/// Adds up folders one after the other in the background and keeps the sums while their folder is on screen.
@MainActor
final class FolderSizes {
    private let onChange: () -> Void
    private var measured: [URL: (entry: FileEntry, bytes: Int64)] = [:]
    private var waiting: [FileEntry] = []
    private var active: (entry: FileEntry, job: FileJob)?

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    subscript(url: URL) -> Int64? { measured[url]?.bytes }
    var sums: [URL: Int64] { measured.mapValues(\.bytes) }
    var isDone: Bool { active == nil && waiting.isEmpty }

    func clear() {
        stop()
        measured = [:]
    }

    func stop() {
        active?.job.cancel()
        (active, waiting) = (nil, [])
    }

    func count(_ folders: [FileEntry], in entries: [FileEntry]) {
        // A filter only changes what to count, not which measurements are still current.
        var current: [URL: FileEntry] = [:]
        for entry in entries where measured[entry.url] != nil || active?.entry.url == entry.url { current[entry.url] = entry }
        measured = measured.filter { current[$0.key] == $0.value.entry }
        if let active, folders.isEmpty || current[active.entry.url] != active.entry { stop() }
        waiting = folders.filter { measured[$0.url] == nil && $0.url != active?.entry.url }
        if active == nil { next() }
    }

    private func next() {
        guard let folder = waiting.first else { return onChange() }
        waiting.removeFirst()
        let job = FileJob()
        active = (folder, job)
        background(on: .global(qos: .utility), { try measure([folder.url], job: job).bytes }, then: { [weak self] result in
            guard let self, self.active?.job === job else { return }
            self.active = nil
            if case .success(let bytes) = result { measured[folder.url] = (folder, bytes) }
            onChange()
            next()
        })
    }
}
