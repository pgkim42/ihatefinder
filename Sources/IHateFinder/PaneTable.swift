import AppKit
import IHateFinderCore
import Quartz
import QuickLookThumbnailing
import UniformTypeIdentifiers

extension FilePaneController: NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate,
    @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === table ? rows.count : candidates.count
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard tableView === table else { return nil }
        if let row = tableView.makeView(withIdentifier: StudioRowView.reused, owner: nil) as? StudioRowView { return row }
        let row = StudioRowView()
        row.identifier = StudioRowView.reused
        return row
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard tableView === table else { return completionLabel(candidates[row]) }
        guard let column else { return nil }
        let entry = rows[row]
        let cell = tableView.makeView(withIdentifier: column.identifier, owner: self) as? NameCell ?? NameCell(column.identifier, delegate: self)
        let sortColumn = SortColumn(rawValue: column.identifier.rawValue)
        cell.textField?.stringValue = text(entry, in: column)
        cell.textField?.alignment = sortColumn == .size ? .right : .left
        cell.toolTip = sortColumn == nil ? entry.url.path : cell.textField?.stringValue
        cell.alphaValue = strength(of: entry)
        if sortColumn == .name {
            cell.represented = entry.url
            cell.imageView?.image = icon(of: entry) { [weak cell] in if cell?.represented == entry.url { cell?.imageView?.image = $0 } }
            cell.badge.show(entry.cloud)
        }
        return cell
    }

    private static let icons = DispatchQueue(label: "study.ihatefinder.icons", qos: .userInitiated, attributes: .concurrent)

    /// On a server every icon is a trip of its own, so the one of its type stands in until the server has answered.
    func icon(of entry: FileEntry, then show: @escaping @MainActor @Sendable (NSImage) -> Void) -> NSImage {
        guard session.isRemote else { return NSWorkspace.shared.icon(forFile: entry.url.path) }
        let (path, key) = (entry.url.path, "icon \(entry.modified.timeIntervalSince1970) \(entry.url.path)")
        if let known = pictures.object(forKey: key as NSString) { return known }
        background(on: Self.icons, { NSWorkspace.shared.icon(forFile: path) }, then: { [weak self] result in
            guard case .success(let icon) = result else { return }
            self?.pictures.setObject(icon, forKey: key as NSString)
            show(icon)
        })
        return NSWorkspace.shared.icon(for: entry.isDirectory ? .folder : UTType(filenameExtension: entry.url.pathExtension) ?? .data)
    }

    /// Folders of the one being typed go by their name; others need the whole way, and servers their address.
    private func completionLabel(_ url: URL) -> NSView {
        let isNear = url.deletingLastPathComponent().path == completionFolder?.path
        let place = isNear ? url.lastPathComponent + "/" : (url.path as NSString).abbreviatingWithTildeInPath
        let address = url.absoluteString.removingPercentEncoding ?? url.absoluteString
        let label = Studio.label(url.isFileURL ? place : address, color: Studio.ink)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let cell = NSTableCellView()
        cell.textField = label
        cell.toolTip = url.isFileURL ? url.path : address
        cell.pin(Studio.row([label], inset: 2))
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard notification.object as? NSTableView === table else { return }
        // A key of the preview that chooses something else is not about the item on screen there any more.
        previewed = nil
        showSelectionInGrid()
        if !isShowing {
            if table.numberOfSelectedRows == 0 { (anchor, lead) = (nil, nil) }
            updatePreview()
            selectionChosen()
        }
        updateStatus()
    }

    /// Typing finds names in its own way, which knows Hangul.
    func tableView(_ tableView: NSTableView, shouldTypeSelectFor event: NSEvent, withCurrentSearch text: String?) -> Bool { false }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
        guard let descriptor = tableView.sortDescriptors.first else { return }
        guard let column = SortColumn(rawValue: descriptor.key ?? "") else { return sortResults() }
        sortChanged(Sort(column, ascending: descriptor.ascending, foldersFirst: session.sort.foldersFirst))
    }

    // MARK: Drag and drop

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        tableView === table ? rows[row].url as NSURL : nil
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        // Near the edge of a row AppKit means the place between two, which a folder does not have.
        let row = operation == .on ? row : tableView.row(at: tableView.convert(info.draggingLocation, from: nil))
        let drop = drop(info, row: row)
        tableView.setDropRow(drop?.isInside == true ? row : -1, dropOperation: drop?.isInside == true ? .on : .above)
        return drop?.operation ?? []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        accept(info, row: dropOperation == .on ? row : -1)
    }

    /// The Trash in the Dock leaves it to this app to throw away what was dropped there.
    func dragEnded(_ session: NSDraggingSession, _ operation: NSDragOperation) {
        guard operation == .delete else { return }
        let urls = session.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let ops = self.session.ops
        if !urls.isEmpty, !urls.contains(where: ops.isInTrash) { browser?.moveToTrash(urls) }
    }

    func accept(_ info: NSDraggingInfo, row: Int) -> Bool {
        guard let drop = drop(info, row: row) else { return false }
        browser?.receive(info, drag, into: drop.folder, move: drop.operation == .move)
        return true
    }

    /// Where files go that are let go on a row, or on empty space, and how. One decision for the pointer and the action.
    func drop(_ info: NSDraggingInfo, row: Int) -> (folder: URL, isInside: Bool, operation: NSDragOperation)? {
        let entry = rows.indices.contains(row) ? rows[row] : nil
        // Letting go on one of the dragged items takes the drag back.
        if let entry, drag.carries(entry.url, info) { return nil }
        let landing = entry.map { drag.landing(on: $0, info) } ?? .beside
        let folder: URL? = switch landing {
        case .inside(let folder): folder
        // Results of a search are not all in one folder.
        case .beside: isSearching || !session.hasCurrentListing ? nil : session.url
        case .unknown: nil
        }
        guard let folder else { return nil }
        let operation = drag.operation(info, onto: folder, ops: session.ops)
        return operation.isEmpty ? nil : (folder, landing != .beside, operation)
    }

    // MARK: Context menu

    /// The list's own menu is put together for what was clicked; the others belong to it or to the header.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let browser else { return }
        if menu === table.headerView?.menu { return BrowserWindowController.fill(menu, BrowserWindowController.columnItems) }
        guard menu === table.menu else { return browser.fillOpenWith(menu) }
        // The keyboard follows the pointer, or the next key would still act on the other pane.
        view.window?.makeFirstResponder(list)
        browser.focus(self)
        BrowserWindowController.fill(menu, browser.listMenu(onItems: menuRow != nil))
    }

    /// Selects what a menu is about to open on: the row under the pointer, unless it is one of those selected.
    func prepareMenu(at row: Int?) {
        // The keyboard follows the pointer, or the next key would still act on the other pane. A name being edited is taken first.
        view.window?.makeFirstResponder(list)
        typing = TypeSelection()
        menuRow = row
        guard let row else { return table.deselectAll(nil) }
        if !table.selectedRowIndexes.contains(row) { pick(row) }
    }

    /// The menu of the selection, for the keyboard.
    func showMenu() {
        guard let menu = table.menu else { return }
        menuRow = table.selectedRowIndexes.first
        let frame = selectionFrame
        menu.popUp(positioning: nil, at: NSPoint(x: frame.minX + 24, y: frame.maxY), in: list)
    }

    // MARK: Quick Look

    func toggleQuickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible { return panel.orderOut(nil) }
        guard !selection.isEmpty else { return }
        browser?.focus(self)
        panel.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel?) -> Int { offered.count }

    func previewPanel(_ panel: QLPreviewPanel?, previewItemAt index: Int) -> (any QLPreviewItem)? {
        offered.indices.contains(index) ? offered[index] as NSURL : nil
    }

    /// Lets a preview show what is selected: all of it, even while a key is about one of the items. One that does so already stays with that item.
    func offer(to panel: QLPreviewPanel?) {
        let urls = chosen.map(\.url)
        guard urls != offered || panel?.dataSource !== self else { return }
        offered = urls
        panel?.dataSource = self
        panel?.delegate = self
        panel?.reloadData()
    }

    /// The list stays usable behind the preview: arrows, Space, deleting, renaming and opening all work. Only Esc is the panel's own.
    func previewPanel(_ panel: QLPreviewPanel?, handle event: NSEvent?) -> Bool {
        guard let event, event.type == .keyDown, event.keyCode != 53 else { return false }
        return aboutItemOnScreen(of: panel) {
            if browser?.perform(event, inText: false, inList: true) != true { list.keyDown(with: event) }
            return true
        }
    }

    /// The menus take keys with Command, and the panel never hears of them.
    func previewCommand(_ event: NSEvent, in panel: QLPreviewPanel) -> Bool {
        guard event.modifierFlags.contains(.command) else { return false }
        if event.isARepeat, KeyBinding.happensOnce(event, inText: false) { return true }
        return aboutItemOnScreen(of: panel) { panel.performKeyEquivalent(with: event) || NSApp.mainMenu?.performKeyEquivalent(with: event) == true }
    }

    /// Of several items a key is about the one on screen, and the others stay selected.
    func aboutItemOnScreen(of panel: QLPreviewPanel?, _ act: () -> Bool) -> Bool {
        let index = panel?.currentPreviewItemIndex ?? 0
        previewed = offered.count > 1 && offered.indices.contains(index) ? offered[index] : nil
        // A menu sends its command after it has closed.
        defer { if !isMenuOpen { previewed = nil } }
        return act()
    }

    /// The preview would keep the keys that are meant for a field of the window.
    func takeKeysFromPreview() {
        if isPreviewing, QLPreviewPanel.shared().isKeyWindow { view.window?.makeKey() }
    }

    /// Stays with the item on screen, or at its place among the selected ones when it goes away.
    func updatePreview() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.dataSource === self else { return }
        let (urls, index) = (selectedURLs, panel.currentPreviewItemIndex)
        guard urls != offered else { return }
        let place = offered.indices.contains(index) ? urls.firstIndex(of: offered[index]) : nil
        offered = urls
        panel.reloadData()
        if urls.count > 1, index != NSNotFound { panel.currentPreviewItemIndex = place ?? min(index, urls.count - 1) }
    }

    var isPreviewing: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }
}

/// A list cell: text, and for names an icon, an editable field and the item's state in iCloud.
final class NameCell: NSTableCellView {
    let badge = NSImageView()
    /// The file shown now; an icon that arrives for another one is dropped.
    var represented: URL?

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
        let icon = NSImageView().size(width: 18, height: 18)
        imageView = isName ? icon : nil
        badge.contentTintColor = Studio.muted
        badge.isHidden = true
        let views: [NSView] = isName ? [icon, text, badge] : [text]
        let stack = Studio.row(views, inset: isName ? 14 : 7)
        stack.distribution = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     stack.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
}

/// The list. Clicks, keys and drags follow Explorer, so this table leaves little of them to AppKit.
final class FileTableView: NSTableView, NSMenuItemValidation, FileListView {
    private(set) weak var pane: FilePaneController?
    private var startedDrag = false

    func configure(pane: FilePaneController) {
        self.pane = pane
        dataSource = pane
        delegate = pane
        headerView = FileHeaderView()
        headerView?.menu = NSMenu()
        headerView?.menu?.delegate = pane
        selectionHighlightStyle = .none
        focusRingType = .none
        backgroundColor = Studio.card
        allowsMultipleSelection = true
        allowsTypeSelect = false
        rowHeight = 32
        intercellSpacing = .zero
        columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        registerForDraggedTypes(DragReader.types)
        setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        setDraggingSourceOperationMask(Self.elsewhere, forLocal: false)
        menu = NSMenu()
        menu?.delegate = pane
        showColumns(pane.settings.current, inTrash: false, searching: false)
        sortDescriptors = [NSSortDescriptor(key: pane.session.sort.column.rawValue, ascending: pane.session.sort.ascending)]
    }

    func refreshCutAppearance() {
        guard let pane else { return }
        enumerateAvailableRowViews { row, index in
            guard pane.rows.indices.contains(index) else { return }
            let strength = pane.strength(of: pane.rows[index])
            for column in 0..<row.numberOfColumns { (row.view(atColumn: column) as? NameCell)?.alphaValue = strength }
        }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted, let pane { pane.browser?.focus(pane) }
        redrawSelection()
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        pane?.typing = TypeSelection()
        redrawSelection()
        return super.resignFirstResponder()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        // Only the name being edited has clicks of its own. The picture of another file would swallow one.
        guard isEditingName, let field = (window?.firstResponder as? NSTextView)?.delegate as? NSView, hit.isDescendant(of: field) else { return self }
        return hit
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Mouse

    func row(under event: NSEvent) -> Int? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        return row >= 0 ? row : nil
    }

    /// Right of the name, where a file is not under the pointer.
    func isBlank(_ event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        let (row, column) = (row(at: point), column(at: point))
        guard row >= 0, tableColumns.indices.contains(column) else { return true }
        guard tableColumns[column].identifier.rawValue == SortColumn.name.rawValue else { return true }
        guard let text = (view(atColumn: column, row: row, makeIfNecessary: false) as? NameCell)?.textField else { return false }
        return convert(point, to: text).x > min(text.bounds.width, text.attributedStringValue.size().width) + 10
    }

    /// Without its keys, which AppKit would take for selecting: they say later whether the drag copies or moves.
    func follow(_ event: NSEvent) -> Bool {
        startedDrag = false
        super.mouseDown(with: event.withoutKeys)
        return startedDrag
    }

    override func mouseDown(with event: NSEvent) {
        // A press outside the name being edited ends the edit first.
        if isEditingName { window?.makeFirstResponder(self) }
        pane?.press(event, in: self)
    }

    func lasso(_ event: NSEvent) {
        let start = convert(event.locationInWindow, from: nil)
        let keeps = !event.modifierFlags.isDisjoint(with: [.command, .control, .shift])
        let (kept, first) = (keeps ? selectedRowIndexes : [], row(under: event))
        var dragged = false
        trackDrag(from: event.locationInWindow) { [weak self] point in
            guard let self else { return }
            dragged = true
            let passed = rows(in: NSRect(x: 0, y: min(start.y, point.y), width: bounds.width, height: max(1, abs(start.y - point.y))))
            let picked = IndexSet(integersIn: passed.location..<(passed.location + passed.length))
            pane?.pick(picked, besides: kept, from: first ?? picked.last)
        }
        guard !dragged else { return }
        if let first { pane?.choose(first, event.modifierFlags) } else { deselectAll(nil) }
    }

    /// Ctrl-click selects instead of opening the menu; secondary clicks still open it.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard !event.isControlClick else { return nil }
        pane?.prepareMenu(at: row(under: event))
        return menu
    }

    override func beginDraggingSession(with items: [NSDraggingItem], event: NSEvent, source: NSDraggingSource) -> NSDraggingSession {
        startedDrag = true
        return super.beginDraggingSession(with: items, event: event, source: source)
    }

    /// Which keys copy and which move is decided where the files are dropped.
    override func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    /// What other apps may do with files from here: copy them, and the Dock throw them away. They do not see the keys, so Finder would move
    /// a file that someone wants to copy.
    static let elsewhere: NSDragOperation = [.copy, .delete]

    override func draggingUpdated(_ info: any NSDraggingInfo) -> NSDragOperation {
        pane?.drag.hasNews() == true ? super.draggingEntered(info) : super.draggingUpdated(info)
    }

    override func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        super.draggingSession(session, endedAt: point, operation: operation)
        pane?.dragEnded(session, operation)
    }

    override func scrollWheel(with event: NSEvent) {
        if pane?.zoom(event) != true { super.scrollWheel(with: event) }
    }

    override func magnify(with event: NSEvent) { pane?.magnify(event) }

    // MARK: Undo and keys

    @objc func undo(_ sender: Any?) { pane?.browser?.undoFileOperation() }
    @objc func redo(_ sender: Any?) { pane?.browser?.redoFileOperation() }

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
        guard let browser = pane?.browser else { return false }
        switch item.action {
        case #selector(undo(_:)):
            item.title = ["실행 취소", browser.undoTitle].compactMap { $0 }.joined(separator: " ")
            return browser.canPerform(#selector(BrowserWindowController.undoFileOperation))
        case #selector(redo(_:)):
            item.title = ["다시 실행", browser.redoTitle].compactMap { $0 }.joined(separator: " ")
            return browser.canPerform(#selector(BrowserWindowController.redoFileOperation))
        default: return true
        }
    }

    override func keyDown(with event: NSEvent) {
        if isEditingName || pane?.handleListKey(event) != true { super.keyDown(with: event) }
    }
}

extension NSEvent {
    var isControlClick: Bool { type == .leftMouseDown && modifierFlags.intersection([.control, .command]) == .control }

    var withoutKeys: NSEvent {
        NSEvent.mouseEvent(with: type, location: locationInWindow, modifierFlags: [], timestamp: timestamp, windowNumber: windowNumber,
                           context: nil, eventNumber: eventNumber, clickCount: clickCount, pressure: pressure) ?? self
    }
}

extension NSView {
    /// Follows the pressed pointer, scrolling at the edges, and calls back with every place it reaches once it has really moved.
    func trackDrag(from start: NSPoint, _ moved: (NSPoint) -> Void) {
        guard let window else { return }
        var last: NSEvent?
        NSEvent.startPeriodicEvents(afterDelay: 0.2, withPeriod: 0.05)
        defer { NSEvent.stopPeriodicEvents() }
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic]), event.type != .leftMouseUp {
            if event.type == .leftMouseDragged { last = event }
            guard let last else { continue }
            guard hypot(last.locationInWindow.x - start.x, last.locationInWindow.y - start.y) > 2 || event.type == .periodic else { continue }
            autoscroll(with: last)
            moved(convert(last.locationInWindow, from: nil))
        }
    }
}
