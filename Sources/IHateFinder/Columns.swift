import AppKit
import IHateFinderCore

/// The list's columns.
extension FileTableView {
    /// Results of a search also say where they are.
    func showColumns(searching: Bool) {
        // The titles would slide to their places, and stand over the wrong columns meanwhile.
        NSAnimationContext.beginGrouping()
        defer { NSAnimationContext.endGrouping() }
        NSAnimationContext.current.duration = 0
        let wanted = [SortColumn.name.rawValue] + (searching ? [Self.location] : []) + [SortColumn.modified, .kind, .size].map(\.rawValue)
        for column in tableColumns where !wanted.contains(column.identifier.rawValue) { removeTableColumn(column) }
        for (index, key) in wanted.enumerated() {
            let title = SortColumn(rawValue: key)?.title ?? "원래 위치"
            let current = column(withIdentifier: .init(key))
            if current < 0 { addTableColumn(makeColumn(key)) }
            let column = tableColumns[current < 0 ? numberOfColumns - 1 : current]
            column.headerCell.stringValue = title
            moveColumn(current < 0 ? numberOfColumns - 1 : self.column(withIdentifier: .init(key)), toColumn: index)
        }
        fitColumns(to: enclosingScrollView?.contentSize.width ?? 0)
        sizeToFit()
    }

    static let location = "location"
    private static let widths: [String: Double] = [
        SortColumn.name.rawValue: 220, SortColumn.modified.rawValue: 146, SortColumn.kind.rawValue: 140, SortColumn.size.rawValue: 88, location: 154,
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
        column.sortDescriptorPrototype = SortColumn(rawValue: key).map { _ in NSSortDescriptor(key: key, ascending: true) }
        return column
    }

    /// Narrow panes keep the name, where a search found it, and the size, then whatever else has room.
    func fitColumns(to width: CGFloat) {
        guard width > 0, let name = tableColumn(withIdentifier: .init(SortColumn.name.rawValue)) else { return }
        var room = width - name.minWidth - (tableColumn(withIdentifier: .init(Self.location))?.width ?? 0)
        var changed = false
        for key in [SortColumn.size, .modified, .kind] {
            guard let column = tableColumn(withIdentifier: .init(key.rawValue)) else { continue }
            let hides = key != .size && room < column.width
            if !hides { room -= column.width }
            changed = changed || column.isHidden != hides
            column.isHidden = hides
        }
        if changed { sizeToFit() }
    }
}

extension FilePaneController {
    /// What a cell of the list says.
    func text(_ entry: FileEntry, in column: NSTableColumn) -> String {
        switch SortColumn(rawValue: column.identifier.rawValue) {
        case .name: entry.title
        case .modified: Studio.modifiedDate(entry.modified)
        case .kind: entry.kind
        case .size: entry.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—"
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

    func showColumns() {
        table.showColumns(searching: isSearching)
        // A column that goes away takes the arrow along.
        if table.sortDescriptors.isEmpty { sort(by: session.sort.column, ascending: session.sort.ascending) }
    }

    /// Another folder is on screen.
    func folderChanged() {
        settings.keep { $0.visit(session.url) }
    }

    /// Dates of today and yesterday are written as such.
    func redrawDates() {
        guard isViewLoaded, !isRenaming else { return }
        table.enumerateAvailableRowViews { [self] row, number in
            guard rows.indices.contains(number) else { return }
            for (index, column) in table.tableColumns.enumerated() where index < row.numberOfColumns {
                let isDate = SortColumn(rawValue: column.identifier.rawValue) == .modified
                if isDate { (row.view(atColumn: index) as? NameCell)?.textField?.stringValue = text(rows[number], in: column) }
            }
        }
    }
}
