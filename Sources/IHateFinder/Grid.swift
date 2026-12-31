import AppKit
import IHateFinderCore
import QuickLookThumbnailing

/// The same rows as the list, as pictures with names. The table keeps the selection for both views,
/// so every command works the same; the grid shows it and reports what the user picks.
final class FileGridView: NSCollectionView, NSMenuItemValidation, FileListView {
    private weak var pane: FilePaneController?
    private let layout = NSCollectionViewFlowLayout()
    private(set) var pictureSize = 96.0
    private var startedDrag = false

    func configure(pane: FilePaneController) {
        self.pane = pane
        show(pictureSize: pane.settings.current.pictureSize)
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
        registerForDraggedTypes(DragReader.types)
        setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        setDraggingSourceOperationMask(FileTableView.elsewhere, forLocal: false)
    }

    func show(pictureSize size: Double) {
        layout.itemSize = NSSize(width: max(size + 28, 96), height: (size * 0.875).rounded() + 58)
        guard size != pictureSize else { return }
        pictureSize = size
        guard numberOfSections > 0, pane?.isGrid == true else { return }
        if pane?.isRenaming == true { window?.makeFirstResponder(self) }
        reloadData()
        pane?.showSelectionInGrid()
        pane?.showSelection()
    }

    /// How many items fit next to each other.
    var itemsPerLine: Int {
        let first = layoutAttributesForItem(at: IndexPath(item: 0, section: 0))?.frame.minY
        let count = numberOfItems(inSection: 0)
        return (1..<max(1, count)).first { layoutAttributesForItem(at: IndexPath(item: $0, section: 0))?.frame.minY != first } ?? max(1, count)
    }

    var lineHeight: CGFloat { layout.itemSize.height + layout.minimumLineSpacing }

    /// A name in two lines at most. The middle goes, since the ends tell similar names apart.
    func shortened(_ name: String) -> String {
        // Lines break between letters, so nearly all of both can be filled.
        let room = 2 * (layout.itemSize.width - 16) - 14
        let width = { (text: String) in (text as NSString).size(withAttributes: [.font: Studio.metaFont]).width }
        guard width(name) > room else { return name }
        let end = "…" + name.suffix(10)
        var (fits, tooLong) = (0, name.count - 10)
        while tooLong - fits > 1 {
            let middle = (fits + tooLong) / 2
            if width(name.prefix(middle) + end) > room { tooLong = middle } else { fits = middle }
        }
        return name.prefix(fits) + end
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
        redrawSelection()
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        pane?.typing = TypeSelection()
        redrawSelection()
        return super.resignFirstResponder()
    }

    override func redrawSelection() {
        visibleItems().forEach { $0.view.needsDisplay = true }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Mouse and keys

    func row(under event: NSEvent) -> Int? {
        indexPathForItem(at: convert(event.locationInWindow, from: nil))?.item
    }

    /// A tile is all file; between the tiles AppKit draws the selection.
    func isBlank(_ event: NSEvent) -> Bool { false }

    /// A list follows the mouse until the button is up, but here AppKit returns at once and waits for what it is sent next.
    /// Sending it that from here makes both the same.
    private func track(_ event: NSEvent) -> NSPoint? {
        startedDrag = false
        super.mouseDown(with: event)
        var end: NSPoint?
        let kinds: NSEvent.EventTypeMask = [.leftMouseDragged, .leftMouseUp]
        while !startedDrag, let next = NSApp.nextEvent(matching: kinds, until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            guard next.type == .leftMouseDragged else {
                super.mouseUp(with: next)
                break
            }
            super.mouseDragged(with: next)
            end = convert(next.locationInWindow, from: nil)
        }
        return end
    }

    func lasso(_ event: NSEvent) {
        let start = convert(event.locationInWindow, from: nil)
        let adds = !event.modifierFlags.isDisjoint(with: [.command, .control, .shift])
        let kept = adds ? IndexSet(selectionIndexPaths.map(\.item)) : []
        guard let end = track(event) else {
            pane?.table.deselectAll(nil)
            return
        }
        let box = NSRect(x: min(start.x, end.x), y: min(start.y, end.y), width: max(1, abs(end.x - start.x)), height: max(1, abs(end.y - start.y)))
        let tiles = layout.layoutAttributesForElements(in: box).filter { $0.representedElementCategory == .item && $0.frame.intersects(box) }
        // The item nearest the press starts the next Shift range, whichever way the rectangle was drawn.
        let first = tiles.min {
            hypot($0.frame.midX - start.x, $0.frame.midY - start.y) < hypot($1.frame.midX - start.x, $1.frame.midY - start.y)
        }
        pane?.pick(IndexSet(tiles.compactMap { $0.indexPath?.item }), besides: kept, from: first?.indexPath?.item)
    }

    func follow(_ event: NSEvent) -> Bool {
        _ = track(event.withoutKeys)
        return startedDrag
    }

    override func mouseDown(with event: NSEvent) { pane?.press(event, in: self) }

    override func beginDraggingSession(with items: [NSDraggingItem], event: NSEvent, source: NSDraggingSource) -> NSDraggingSession {
        startedDrag = true
        return super.beginDraggingSession(with: items, event: event, source: source)
    }

    override func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    override func draggingUpdated(_ info: any NSDraggingInfo) -> NSDragOperation {
        pane?.drag.hasNews() == true ? super.draggingEntered(info) : super.draggingUpdated(info)
    }

    /// The list's menu, for the item under the pointer. Control-click picks items instead, as in the list.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let pane, !event.isControlClick else { return nil }
        pane.prepareMenu(at: row(under: event))
        return pane.table.menu
    }

    override func scrollWheel(with event: NSEvent) {
        if pane?.zoom(event) != true { super.scrollWheel(with: event) }
    }

    override func magnify(with event: NSEvent) { pane?.magnify(event) }

    override func keyDown(with event: NSEvent) {
        if pane?.handleListKey(event) != true { super.keyDown(with: event) }
    }

    // MARK: Undo

    @objc func undo(_ sender: Any?) { pane?.browser?.undoFileOperation() }
    @objc func redo(_ sender: Any?) { pane?.browser?.redoFileOperation() }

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
        // A long name reaches below the tile while it is edited.
        for case let field as NSTextField in subviews where field.currentEditor() != nil {
            if let hit = field.hitTest(convert(point, from: superview)) { return hit }
        }
        return super.hitTest(point) == nil ? nil : self
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isPicked else { return }
        (superview?.hasKeyboard == true ? Studio.selection : Studio.resting).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
    }
}

/// One file in the grid.
final class GridCell: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("file")
    /// The file shown now; a picture that arrives for another one is dropped.
    var represented: URL?
    /// The picture that is being drawn for it.
    private var request: QLThumbnailGenerator.Request?
    private let surface = GridTile()
    private let badge = NSImageView()
    /// All of the name shows while it is edited, over the tiles below.
    var isNaming = false {
        didSet {
            if isNaming { view.superview?.addSubview(view, positioned: .above, relativeTo: nil) }
            textField?.maximumNumberOfLines = isNaming ? 0 : 2
            textField?.cell?.truncatesLastVisibleLine = !isNaming
            fitName()
        }
    }

    private lazy var width = imageView?.widthAnchor.constraint(equalToConstant: 96)
    private lazy var height = imageView?.heightAnchor.constraint(equalToConstant: 84)
    private lazy var nameHeight = textField?.heightAnchor.constraint(equalToConstant: 30)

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
        NSLayoutConstraint.activate([width, height].compactMap { $0 } + [
            picture.topAnchor.constraint(equalTo: surface.topAnchor, constant: 8), picture.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
            name.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 6),
            name.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 6),
            name.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -6),
            badge.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -8),
            badge.topAnchor.constraint(equalTo: surface.topAnchor, constant: 8),
        ])
    }

    /// Pictures of what was only scrolled past would keep those on screen waiting.
    func load(_ next: QLThumbnailGenerator.Request?) {
        if let request { QLThumbnailGenerator.shared.cancel(request) }
        request = next
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        load(nil)
    }

    /// As high as the name needs. A field does not grow by itself while someone types.
    func fitName() {
        guard let name = textField else { return }
        nameHeight?.isActive = isNaming
        let bounds = NSRect(x: 0, y: 0, width: name.bounds.width, height: .greatestFiniteMagnitude)
        nameHeight?.constant = name.cell?.cellSize(forBounds: bounds).height ?? 0
    }

    func show(_ entry: FileEntry, name: String, size: Double, strength: CGFloat) {
        represented = entry.url
        isNaming = false
        textField?.stringValue = name
        view.toolTip = entry.title
        view.alphaValue = strength
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.cell)
        view.setAccessibilityLabel(entry.title + ", " + entry.kind)
        width?.constant = size
        height?.constant = (size * 0.875).rounded()
        badge.show(entry.cloud)
    }
}

extension FilePaneController: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        isGrid ? rows.count : 0
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: GridCell.identifier, for: indexPath)
        guard let cell = item as? GridCell, rows.indices.contains(indexPath.item) else { return item }
        let entry = rows[indexPath.item]
        _ = cell.view
        cell.textField?.delegate = self
        cell.show(entry, name: grid.shortened(entry.title), size: grid.pictureSize, strength: strength(of: entry))
        showPicture(of: entry, in: cell)
        return cell
    }

    /// Pictures load in the background and are kept until the file changes. Items that are only in iCloud
    /// keep their icon, since drawing one would download it.
    private func showPicture(of entry: FileEntry, in cell: GridCell) {
        let edge = grid.pictureSize
        let key = "\(edge) \(entry.modified.timeIntervalSince1970) \(entry.size ?? 0) \(entry.url.path)"
        let (url, known) = (entry.url, pictures.object(forKey: key as NSString))
        cell.load(nil)
        cell.imageView?.image = known ?? icon(of: entry) { [weak self, weak cell] icon in
            if cell?.represented == url, self?.pictures.object(forKey: key as NSString) == nil { cell?.imageView?.image = icon }
        }
        guard known == nil, !entry.isDirectory, entry.cloud?.isAway != true else { return }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: NSSize(width: edge, height: edge * 0.875), scale: view.window?.backingScaleFactor ?? 2,
                                                   representationTypes: .thumbnail)
        // Draws the page's edge, or a white page would vanish into the background.
        request.iconMode = true
        cell.load(request)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self, weak cell] thumbnail, _ in
            guard let image = thumbnail?.nsImage else { return }
            DispatchQueue.main.async {
                self?.pictures.setObject(image, forKey: key as NSString)
                if cell?.represented == url { cell?.imageView?.image = image }
            }
        }
    }

    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
        (item as? GridCell)?.load(nil)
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
        // As in the list, an edge may be proposed as a gap even when the pointer is on an item.
        let point = collectionView.convert(info.draggingLocation, from: nil)
        let row = dropOperation.pointee == .on ? path.pointee.item : collectionView.indexPathForItem(at: point)?.item ?? -1
        let drop = drop(info, row: row)
        let inside = drop?.isInside == true
        path.pointee = NSIndexPath(forItem: inside ? row : rows.count, inSection: 0)
        dropOperation.pointee = inside ? .on : .before
        return drop?.operation ?? []
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession, endedAt point: NSPoint,
                        dragOperation operation: NSDragOperation) {
        dragEnded(session, operation)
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
