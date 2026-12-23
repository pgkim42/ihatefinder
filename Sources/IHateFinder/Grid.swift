import AppKit
import IHateFinderCore
import QuickLookThumbnailing

/// The same rows as the list, as pictures with names. The table keeps the selection for both views,
/// so every command works the same; the grid shows it and reports what the user picks.
final class FileGridView: NSCollectionView, NSMenuItemValidation {
    private weak var pane: FilePaneController?
    private var rangeAnchor = -1
    private var startedDrag = false

    func configure(pane: FilePaneController) {
        self.pane = pane
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 124, height: 142)
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 8
        layout.sectionInset = NSEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        collectionViewLayout = layout
        register(GridCell.self, forItemWithIdentifier: GridCell.identifier)
        backgroundColors = [Studio.card]
        isSelectable = true
        allowsMultipleSelection = true
        dataSource = pane
        delegate = pane
        registerForDraggedTypes([.fileURL])
        setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        setDraggingSourceOperationMask(.copy, forLocal: false)
    }

    func cell(at row: Int) -> GridCell? {
        item(at: IndexPath(item: row, section: 0)) as? GridCell
    }

    /// The row of a name field in the grid, or -1.
    func row(for view: NSView) -> Int {
        visibleItems().first { view.isDescendant(of: $0.view) }.flatMap(indexPath(for:))?.item ?? -1
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted, let pane { pane.browser?.focus(pane) }
        return accepted
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Mouse and keys

    private func row(under event: NSEvent) -> Int? {
        indexPathForItem(at: convert(event.locationInWindow, from: nil))?.item
    }

    /// The same clicks as in the list: Shift picks a range, Command or Control one more, a double click opens.
    override func mouseDown(with event: NSEvent) {
        guard let pane else { return }
        let flags = event.modifierFlags.intersection([.command, .control, .shift, .option])
        window?.makeFirstResponder(self)
        guard let row = row(under: event) else { return super.mouseDown(with: event) }
        if flags.contains(.shift) {
            let selected = pane.table.selectedRowIndexes
            if !selected.contains(rangeAnchor) { rangeAnchor = selected.first ?? 0 }
            let range = IndexSet(integersIn: min(rangeAnchor, row)...max(rangeAnchor, row))
            pane.table.selectRowIndexes(range, byExtendingSelection: !flags.isDisjoint(with: [.control, .command]))
            return
        }
        rangeAnchor = row
        if !flags.isDisjoint(with: [.command, .control]) {
            pane.table.selectRowIndexes(pane.table.selectedRowIndexes.symmetricDifference([row]), byExtendingSelection: false)
        } else if event.clickCount == 2, flags.isEmpty {
            pane.browser?.openSelection()
        } else {
            // Keep the whole selection until it is clear that the press was not the start of a drag.
            let collapse = pane.table.selectedRowIndexes.count > 1 && pane.table.selectedRowIndexes.contains(row) && flags.isEmpty
            startedDrag = false
            super.mouseDown(with: event)
            if collapse, !startedDrag { pane.table.selectRowIndexes([row], byExtendingSelection: false) }
        }
    }

    override func beginDraggingSession(with items: [NSDraggingItem], event: NSEvent, source: NSDraggingSource) -> NSDraggingSession {
        startedDrag = true
        return super.beginDraggingSession(with: items, event: event, source: source)
    }

    /// The list's menu, for the item under the pointer. Control-click picks items instead, as in the list.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let pane, event.type != .leftMouseDown || !event.modifierFlags.contains(.control) else { return nil }
        if let row = row(under: event), !pane.table.selectedRowIndexes.contains(row) { pane.table.selectRowIndexes([row], byExtendingSelection: false) }
        return pane.table.menu
    }

    override func keyDown(with event: NSEvent) {
        guard let pane, !pane.handleListKey(event) else { return }
        let typed = event.characters?.unicodeScalars.first.map { $0.properties.generalCategory != .control && $0.value < 0xF700 } == true
        if typed, event.modifierFlags.isDisjoint(with: [.command, .control, .option]) {
            pane.table.keyDown(with: event)
            pane.table.selectedRowIndexes.first.map(pane.showRow)
        } else {
            super.keyDown(with: event)
        }
    }

    // MARK: Undo

    @objc func undo(_ sender: Any?) { pane?.browser?.undoFileOperation() }
    @objc func redo(_ sender: Any?) {}

    /// While renaming, undo and redo belong to the text being edited.
    override func responds(to selector: Selector?) -> Bool {
        let editing = MainActor.assumeIsolated { pane?.isRenaming == true }
        return !(editing && [#selector(undo(_:)), #selector(redo(_:))].contains(selector)) && super.responds(to: selector)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        pane?.table.validateMenuItem(item) ?? false
    }
}

/// The surface of one file. It takes the clicks on its picture and name, so the first click counts even while
/// another app is in front, as in the list. A name being edited keeps its own.
final class GridTile: NSView {
    var isPicked = false { didSet { needsDisplay = true } }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSTextView || (hit as? NSTextField)?.currentEditor() != nil ? hit : self
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isPicked else { return }
        Studio.selection.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
    }
}

/// One file in the grid.
final class GridCell: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("file")
    /// The file shown now; a picture that arrives for another one is dropped.
    var represented: URL?
    private let surface = GridTile()
    private let badge = NSImageView()

    override var isSelected: Bool {
        didSet { surface.isPicked = isSelected }
    }

    override func loadView() {
        let picture = NSImageView()
        picture.imageScaling = .scaleProportionallyUpOrDown
        let name = NSTextField(wrappingLabelWithString: "")
        name.font = Studio.metaFont
        name.textColor = Studio.ink
        name.alignment = .center
        name.maximumNumberOfLines = 2
        name.lineBreakMode = .byCharWrapping
        name.cell?.truncatesLastVisibleLine = true
        name.isSelectable = false
        badge.contentTintColor = Studio.muted
        (imageView, textField, view) = (picture, name, surface)
        for part in [picture, name, badge] {
            part.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(part)
        }
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: surface.topAnchor, constant: 8), picture.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
            picture.widthAnchor.constraint(equalToConstant: 96), picture.heightAnchor.constraint(equalToConstant: 84),
            name.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 6),
            name.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 6),
            name.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -6),
            badge.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -8),
            badge.topAnchor.constraint(equalTo: surface.topAnchor, constant: 8),
        ])
    }

    func show(_ entry: FileEntry, isCut: Bool) {
        represented = entry.url
        textField?.stringValue = entry.name
        view.toolTip = entry.name
        view.alphaValue = isCut ? 0.45 : 1
        badge.show(entry.cloud)
    }
}

extension FilePaneController: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        isGrid ? rows.count : 0
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: GridCell.identifier, for: indexPath)
        guard let cell = item as? GridCell else { return item }
        let entry = rows[indexPath.item]
        _ = cell.view
        cell.textField?.delegate = self
        cell.show(entry, isCut: browser?.clipboard.isCut(entry.url) == true)
        showPicture(of: entry, in: cell)
        return cell
    }

    /// Pictures load in the background and are kept until the file changes. Items that are only in iCloud
    /// keep their icon, since drawing one would download it.
    private func showPicture(of entry: FileEntry, in cell: GridCell) {
        let key = "\(entry.modified.timeIntervalSince1970) \(entry.size ?? 0) \(entry.url.path)"
        let known = pictures.object(forKey: key as NSString)
        cell.imageView?.image = known ?? NSWorkspace.shared.icon(forFile: entry.url.path)
        guard known == nil, !entry.isDirectory, entry.cloud?.isAway != true else { return }
        let url = entry.url
        let request = QLThumbnailGenerator.Request(fileAt: url, size: NSSize(width: 96, height: 84), scale: view.window?.backingScaleFactor ?? 2,
                                                   representationTypes: .thumbnail)
        // Draws the page's edge, or a white page would vanish into the background.
        request.iconMode = true
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self, weak cell] thumbnail, _ in
            guard let image = thumbnail?.nsImage else { return }
            DispatchQueue.main.async {
                self?.pictures.setObject(image, forKey: key as NSString)
                if cell?.represented == url { cell?.imageView?.image = image }
            }
        }
    }

    // MARK: Selection

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { adoptGridSelection() }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { adoptGridSelection() }

    private func adoptGridSelection() {
        let picked = IndexSet(grid.selectionIndexPaths.map(\.item))
        if picked != table.selectedRowIndexes { table.selectRowIndexes(picked, byExtendingSelection: false) }
    }

    func showSelectionInGrid() {
        guard isGrid else { return }
        let paths = Set(table.selectedRowIndexes.map { IndexPath(item: $0, section: 0) })
        if paths != grid.selectionIndexPaths { grid.selectionIndexPaths = paths }
    }

    // MARK: Drag and drop

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
        rows[indexPath.item].url as NSURL
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop info: any NSDraggingInfo,
                        proposedIndexPath path: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        let row = path.pointee.item
        let onFolder = dropOperation.pointee == .on && rows.indices.contains(row) && rows[row].isDirectory
        if !onFolder {
            path.pointee = NSIndexPath(forItem: rows.count, inSection: 0)
            dropOperation.pointee = .before
        }
        return drop(info, row: onFolder ? row : -1)?.operation ?? []
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop info: any NSDraggingInfo, indexPath: IndexPath,
                        dropOperation: NSCollectionView.DropOperation) -> Bool {
        accept(info, row: dropOperation == .on ? indexPath.item : -1)
    }
}

extension NSImageView {
    /// A cloud symbol for an item that is not simply on this Mac.
    func show(_ status: CloudStatus?) {
        let look: (symbol: String, text: String)? = switch status {
        case .remote: ("icloud.and.arrow.down", "iCloud에만 있음")
        case .downloading: ("arrow.down.circle", "내려받는 중")
        case .uploading: ("icloud.and.arrow.up", "올리는 중")
        case .local, nil: nil
        }
        image = look.flatMap { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: $0.text) }
        toolTip = look?.text
        isHidden = look == nil
    }
}
