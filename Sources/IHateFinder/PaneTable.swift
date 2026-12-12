import AppKit
import IHateFinderCore
import Quartz
import QuickLookThumbnailing

extension FilePaneController: NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate,
    @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === table ? rows.count : candidates.count
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        tableView === table ? StudioRowView() : nil
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard tableView === table else {
            let url = candidates[row]
            let label = Studio.label(url.lastPathComponent + "/", color: Studio.ink)
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = url.path
            return label
        }
        guard let column else { return nil }
        let entry = rows[row]
        let cell = tableView.makeView(withIdentifier: column.identifier, owner: self) as? NameCell ?? NameCell(column.identifier, delegate: self)
        let sortColumn = SortColumn(rawValue: column.identifier.rawValue)
        cell.textField?.stringValue = switch sortColumn {
        case .name: entry.name
        case .modified: Studio.modifiedDate(entry.modified)
        case .kind: entry.kind
        case .size: entry.isDirectory ? "—" : ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)
        case nil: location(of: entry.url)
        }
        cell.textField?.alignment = sortColumn == .size ? .right : .left
        cell.toolTip = sortColumn == nil ? entry.url.path : cell.textField?.stringValue
        cell.alphaValue = browser?.clipboard.isCut(entry.url) == true ? 0.45 : 1
        if sortColumn == .name { showIcon(entry, in: cell) }
        return cell
    }

    private func location(of url: URL) -> String {
        let parent = url.deletingLastPathComponent().path
        let base = session.url.path
        if parent == base { return "현재 폴더" }
        let prefix = base == "/" ? base : base + "/"
        return parent.hasPrefix(prefix) ? String(parent.dropFirst(prefix.count)) : parent
    }

    /// Thumbnails load asynchronously and are dropped when the cell has moved on to another item.
    private func showIcon(_ entry: FileEntry, in cell: NameCell) {
        let side: CGFloat = thumbnails ? 72 : 18
        cell.represented = entry.url
        cell.imageSize.forEach { $0.constant = side }
        cell.imageView?.image = thumbnailCache.object(forKey: entry.url as NSURL) ?? NSWorkspace.shared.icon(forFile: entry.url.path)
        guard thumbnails, !entry.isDirectory, thumbnailCache.object(forKey: entry.url as NSURL) == nil else { return }
        let request = QLThumbnailGenerator.Request(fileAt: entry.url, size: NSSize(width: 96, height: 96),
                                                   scale: view.window?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        let url = entry.url
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self, weak cell] thumbnail, _ in
            guard let image = thumbnail?.nsImage else { return }
            DispatchQueue.main.async {
                guard let self, self.thumbnails, cell?.represented == url else { return }
                self.thumbnailCache.setObject(image, forKey: url as NSURL)
                cell?.imageView?.image = image
            }
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard notification.object as? NSTableView === table else { return }
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().dataSource === self { QLPreviewPanel.shared().reloadData() }
        updateStatus()
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor column: NSTableColumn?, row: Int) -> String? {
        tableView === table ? rows[row].name : nil
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
        guard let descriptor = tableView.sortDescriptors.first, let column = SortColumn(rawValue: descriptor.key ?? "") else { return }
        sortChanged(Sort(column, ascending: descriptor.ascending))
    }

    // MARK: Drag and drop

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        tableView === table ? rows[row].url as NSURL : nil
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        let onFolder = rows.indices.contains(row) && rows[row].isDirectory
        tableView.setDropRow(onFolder ? row : -1, dropOperation: onFolder ? .on : .above)
        return drop(info, row: onFolder ? row : -1)?.operation ?? []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let drop = drop(info, row: dropOperation == .on ? row : -1) else { return false }
        browser?.transfer(drop.urls, to: drop.folder, move: drop.operation == .move)
        return true
    }

    /// One decision for the cursor and the action. The volume check is cached per drag and destination.
    private func drop(_ info: NSDraggingInfo, row: Int) -> (urls: [URL], folder: URL, operation: NSDragOperation)? {
        guard let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL], !urls.isEmpty else { return nil }
        let folder = rows.indices.contains(row) && rows[row].isDirectory ? rows[row].url : session.url
        if dropCache?.sequence != info.draggingSequenceNumber || dropCache?.folder != folder {
            dropCache = (info.draggingSequenceNumber, folder, urls.allSatisfy { session.ops.sameVolume($0, folder) })
        }
        let operation = Self.dropOperation(info.draggingSourceOperationMask, local: dropCache?.local == true)
        return operation.isEmpty ? nil : (urls, folder, operation)
    }

    /// No modifier: move within a volume, else copy. Option (copy only): copy. Command (generic): move.
    static func dropOperation(_ mask: NSDragOperation, local: Bool) -> NSDragOperation {
        let canMove = !mask.isDisjoint(with: [.move, .generic])
        switch (mask.contains(.copy), canMove) {
        case (true, true): return local ? .move : .copy
        case (true, false): return .copy
        case (false, true): return .move
        case (false, false): return []
        }
    }

    // MARK: Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        browser?.focus(self)
        let row = table.clickedRow
        if row >= 0, !table.selectedRowIndexes.contains(row) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        menu.items.first { $0.action == #selector(BrowserWindowController.revealOriginal) }?.isHidden = !isSearching
        guard let openWith = menu.items.first(where: { $0.submenu != nil })?.submenu else { return }
        openWith.removeAllItems()
        let urls = selectedURLs
        let defaults = urls.map { NSWorkspace.shared.urlForApplication(toOpen: $0)?.path }
        var apps = urls.first.map { NSWorkspace.shared.urlsForApplications(toOpen: $0) } ?? []
        for url in urls.dropFirst() {
            let allowed = Set(NSWorkspace.shared.urlsForApplications(toOpen: url).map(\.path))
            apps.removeAll { !allowed.contains($0.path) }
        }
        // The default app leads, and is marked, only when every item shares it.
        let shared = Set(defaults).count == 1 ? defaults.first.flatMap { $0 } : nil
        apps = apps.filter { $0.path == shared } + apps.filter { $0.path != shared }
        for app in apps {
            let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
            let item = NSMenuItem(title: app.path == shared ? "\(name) (기본)" : name, action: #selector(BrowserWindowController.openWith(_:)), keyEquivalent: "")
            item.representedObject = app
            item.image = NSWorkspace.shared.icon(forFile: app.path)
            item.image?.size = NSSize(width: 16, height: 16)
            openWith.addItem(item)
        }
        if apps.isEmpty { openWith.addItem(withTitle: "없음", action: nil, keyEquivalent: "").isEnabled = false }
    }

    // MARK: Quick Look

    func toggleQuickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible { return panel.orderOut(nil) }
        guard !selection.isEmpty else { return }
        browser?.focus(self)
        panel.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel?) -> Int {
        selectedURLs.count
    }

    func previewPanel(_ panel: QLPreviewPanel?, previewItemAt index: Int) -> (any QLPreviewItem)? {
        selectedURLs[index] as NSURL
    }

    /// Every key but Esc goes to the list, so Space closes the preview and arrows move the selection.
    func previewPanel(_ panel: QLPreviewPanel?, handle event: NSEvent?) -> Bool {
        guard let event, event.type == .keyDown, event.keyCode != 53 else { return false }
        table.keyDown(with: event)
        return true
    }
}

/// A list cell: text, and for names an icon or thumbnail and an editable field.
final class NameCell: NSTableCellView {
    var represented: URL?
    var imageSize: [NSLayoutConstraint] = []

    convenience init(_ identifier: NSUserInterfaceItemIdentifier, delegate: NSTextFieldDelegate) {
        self.init(frame: .zero)
        self.identifier = identifier
        let isName = identifier.rawValue == SortColumn.name.rawValue
        let text = NSTextField(labelWithString: "")
        text.font = isName ? Studio.nameFont : Studio.metaFont
        text.textColor = isName ? Studio.ink : Studio.muted
        text.lineBreakMode = .byTruncatingMiddle
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        text.delegate = delegate
        textField = text
        let views: [NSView] = isName ? [NSImageView(), text] : [text]
        imageView = views.first as? NSImageView
        imageSize = imageView.map { [$0.widthAnchor.constraint(equalToConstant: 18), $0.heightAnchor.constraint(equalToConstant: 18)] } ?? []
        NSLayoutConstraint.activate(imageSize)
        let stack = Studio.row(views, inset: isName ? 14 : 7)
        stack.distribution = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     stack.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
}

/// Ctrl-click toggles selection without opening the context menu.
final class FileTableView: NSTableView, NSMenuItemValidation {
    private weak var pane: FilePaneController?
    private var rangeAnchor = -1
    private var startedDrag = false

    override func beginDraggingSession(with items: [NSDraggingItem], event: NSEvent, source: NSDraggingSource) -> NSDraggingSession {
        startedDrag = true
        return super.beginDraggingSession(with: items, event: event, source: source)
    }

    func configure(pane: FilePaneController) {
        self.pane = pane
        dataSource = pane
        delegate = pane
        headerView = NSTableHeaderView()
        selectionHighlightStyle = .none
        focusRingType = .none
        backgroundColor = Studio.card
        allowsMultipleSelection = true
        rowHeight = 32
        intercellSpacing = .zero
        columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        registerForDraggedTypes([.fileURL])
        setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        setDraggingSourceOperationMask(.copy, forLocal: false)
        menu = BrowserWindowController.contextMenu(delegate: pane)
        for (column, title, width) in [(SortColumn.name, "이름", 220.0), (.modified, "수정한 날짜", 114), (.kind, "종류", 140), (.size, "크기", 88)] {
            let tableColumn = NSTableColumn(identifier: .init(column.rawValue))
            tableColumn.headerCell = StudioHeaderCell(textCell: title)
            tableColumn.width = width
            tableColumn.minWidth = column == .name ? 148 : 64
            tableColumn.resizingMask = column == .name ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: true)
            addTableColumn(tableColumn)
        }
        sortDescriptors = [NSSortDescriptor(key: pane.session.sort.column.rawValue, ascending: pane.session.sort.ascending)]
    }

    /// Prioritize the filename, search location and size when panes share the window.
    func fitColumns(to width: CGFloat) {
        guard width > 0, let name = tableColumn(withIdentifier: .init(SortColumn.name.rawValue)) else { return }
        let location = tableColumn(withIdentifier: .init("location"))
        let required = name.minWidth + (location?.width ?? 0) + 88
        let compact = width < required + 114 + 140
        let narrow = width < required + 114
        let kind = tableColumn(withIdentifier: .init(SortColumn.kind.rawValue))
        let modified = tableColumn(withIdentifier: .init(SortColumn.modified.rawValue))
        guard kind?.isHidden != compact || modified?.isHidden != narrow else { return }
        kind?.isHidden = compact
        modified?.isHidden = narrow
        sizeToFit()
    }

    func refreshCutAppearance() {
        guard let pane else { return }
        let contents = pane.browser?.clipboard.read()
        let cut = Set(contents?.isCut == true ? contents?.urls ?? [] : [])
        enumerateAvailableRowViews { row, index in
            guard pane.rows.indices.contains(index) else { return }
            let alpha: CGFloat = cut.contains(pane.rows[index].url.standardizedFileURL) ? 0.45 : 1
            for column in 0..<row.numberOfColumns { (row.view(atColumn: column) as? NameCell)?.alphaValue = alpha }
        }
    }

    func showLocationColumn(_ show: Bool) {
        if let column = tableColumn(withIdentifier: .init("location")) { removeTableColumn(column) }
        guard show else { sizeToFit(); return }
        let column = NSTableColumn(identifier: .init("location"))
        column.headerCell = StudioHeaderCell(textCell: "원래 위치")
        column.width = 154
        column.resizingMask = .userResizingMask
        addTableColumn(column)
        moveColumn(numberOfColumns - 1, toColumn: 1)
        sizeToFit()
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted, let pane { pane.browser?.focus(pane) }
        return accepted
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if isEditingName { return hit }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func isControlClick(_ event: NSEvent) -> Bool {
        event.type == .leftMouseDown && event.modifierFlags.intersection([.control, .command]) == .control
    }

    /// Ctrl-click selects instead of opening the menu; secondary clicks still open it.
    override func menu(for event: NSEvent) -> NSMenu? {
        isControlClick(event) ? nil : super.menu(for: event)
    }

    override func mouseDown(with event: NSEvent) {
        let row = row(at: convert(event.locationInWindow, from: nil))
        let flags = event.modifierFlags.intersection([.command, .control, .shift, .option])
        window?.makeFirstResponder(self)
        guard row >= 0 else {
            if flags.isEmpty { deselectAll(nil) }
            return super.mouseDown(with: event)
        }
        if flags.contains(.shift) {
            if !selectedRowIndexes.contains(rangeAnchor) { rangeAnchor = max(selectedRow, 0) }
            let range = min(rangeAnchor, row)...max(rangeAnchor, row)
            selectRowIndexes(IndexSet(integersIn: range), byExtendingSelection: !flags.isDisjoint(with: [.control, .command]))
            return
        }
        rangeAnchor = row
        if !flags.isDisjoint(with: [.command, .control]) {
            toggleSelection(at: row)
            return
        }
        if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        if event.clickCount == 2, flags.isEmpty {
            pane?.browser?.openSelection()
            return
        }
        // Keep the whole selection available to AppKit until it knows whether the press became a drag.
        let collapse = selectedRowIndexes.count > 1 && flags.isEmpty
        startedDrag = false
        super.mouseDown(with: event)
        if collapse, !startedDrag { selectRowIndexes([row], byExtendingSelection: false) }
    }

    private func toggleSelection(at row: Int) {
        if selectedRowIndexes.contains(row) { deselectRow(row) } else { selectRowIndexes([row], byExtendingSelection: true) }
    }

    @objc func undo(_ sender: Any?) {
        pane?.browser?.undoFileOperation()
    }

    @objc func redo(_ sender: Any?) {}

    /// View-based tables report no `editedRow`; editing shows as the field editor working for one of our cells.
    var isEditingName: Bool {
        ((window?.firstResponder as? NSTextView)?.delegate as? NSView).map { row(for: $0) >= 0 } == true
    }

    /// While renaming, undo and redo belong to the text being edited.
    override func responds(to selector: Selector?) -> Bool {
        let editing = MainActor.assumeIsolated { isEditingName }
        return !(editing && [#selector(undo(_:)), #selector(redo(_:))].contains(selector)) && super.responds(to: selector)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            item.title = ["실행 취소", pane?.browser?.undoTitle].compactMap { $0 }.joined(separator: " ")
            return pane?.browser?.canPerform(#selector(BrowserWindowController.undoFileOperation)) == true
        case #selector(redo(_:)): return false
        default: return true
        }
    }

    /// Tab switches lists, but belongs to the editor while typing.
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .shift, .option])
        if event.keyCode == 48, modifiers.isSubset(of: .shift), let browser = pane?.browser, browser.dual {
            window?.makeFirstResponder(browser.other.table)
            return
        }
        let plain = modifiers.isEmpty
        if event.keyCode == 49, plain, !isEditingName {
            pane?.toggleQuickLook()
            return
        }
        if event.keyCode == 53, pane?.clearLens() == true || pane?.browser?.clipboard.cancelCut() == true { return }
        super.keyDown(with: event)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel?) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel?) {
        MainActor.assumeIsolated {
            panel?.dataSource = pane
            panel?.delegate = pane
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel?) {
        MainActor.assumeIsolated {
            panel?.dataSource = nil
            panel?.delegate = nil
        }
    }
}
