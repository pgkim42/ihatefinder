import AppKit
import IHateFinderCore

/// A sidebar row: a group title, a folder, or a status or error note under a folder.
final class TreeNode {
    /// What a folder row offers beyond opening it.
    enum Role { case folder, favorite, ejectable }

    enum Kind: Equatable {
        case section
        case folder(URL, symbol: String, role: Role, expandable: Bool)
        case note(error: Bool)
    }

    let title: String
    let kind: Kind
    /// Section, root and own path; survives replacing the roots.
    let key: String
    /// A folder's subfolders are read on expansion and read again after a refresh or collapse.
    enum Children { case unread, read([TreeNode]) }

    var children: Children
    var token = 0

    init(_ title: String, _ kind: Kind, key: String, children: Children = .unread) {
        self.title = title
        self.kind = kind
        self.key = key
        self.children = children
    }

    var url: URL? {
        if case .folder(let url, _, _, _) = kind { url } else { nil }
    }

    var expandable: Bool {
        switch kind {
        case .section: true
        case .folder(_, _, _, let expandable): expandable
        case .note: false
        }
    }

    var shown: [TreeNode] {
        guard case .read(let nodes) = children else { return [TreeNode("불러오는 중…", .note(error: false), key: key + "\u{0}loading")] }
        return nodes
    }
}

/// Lazy, folders-only sidebar. Expanding reads one level in the background and never navigates;
/// only a click on a folder row calls `onNavigate`.
@MainActor
final class FolderTreeController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    typealias Loader = @Sendable (URL, Bool) throws -> [(url: URL, expandable: Bool)]

    let outline = SidebarView()
    private let disk = Studio.label("", font: .systemFont(ofSize: 12, weight: .semibold), color: Studio.ink)
    private let capacity = Studio.label("")
    private let usage = NSProgressIndicator()
    let drag = DragReader()
    /// Decides how files dropped on a folder travel, and which folder is the Trash.
    var ops = FileOps()
    var onNavigate: ((URL) -> Void)?
    var onEject: ((URL) -> Void)?
    var onDrop: ((SidebarDrop) -> Void)?
    var includeHidden = false { didSet { if includeHidden != oldValue { refresh() } } }
    private(set) var sections: [TreeNode] = []
    /// The branch being read for a reveal, or nil while the roots themselves are still coming.
    private var reveal: (url: URL, node: TreeNode?)?
    private var currentFolder: URL?
    private var expanded = Set<String>()
    private let loader: Loader

    init(loader: @escaping Loader = FolderTreeController.subfolders) {
        self.loader = loader
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let column = NSTableColumn(identifier: .init("folder"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.rowHeight = 32
        outline.indentationPerLevel = 14
        outline.selectionHighlightStyle = .none
        outline.backgroundColor = Studio.rail
        outline.style = .plain
        outline.floatsGroupRows = false
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked)
        outline.onOpen = { [weak self] in
            guard let self else { return }
            openFolder(at: outline.selectedRow)
        }
        outline.hasNews = { [weak self] in self?.drag.hasNews() == true }
        outline.registerForDraggedTypes(DragReader.types + [Self.favoriteType])
        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = Studio.rail
        usage.style = .bar
        usage.isIndeterminate = false
        usage.controlSize = .small
        for label in [disk, capacity] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let storage = Studio.column([StudioCanvas(Studio.hairline).size(height: 1), disk, usage, capacity], spacing: 7, inset: 16)
        let rail = StudioCanvas(Studio.rail)
        rail.pin(Studio.column([scroll, storage], spacing: 0))
        view = rail
    }

    /// Changing the focused pane also changes which folder the sidebar follows.
    func showCurrent(_ folder: URL, following: Bool) {
        guard folder != currentFolder else { return highlight(folder) }
        currentFolder = folder
        reveal = nil
        updateStorage()
        if following { show(folder) } else { highlight(folder) }
    }

    /// A disk that sleeps or a server that is gone can take long to answer.
    func updateStorage() {
        guard let folder = currentFolder else { return }
        background(on: .global(qos: .utility), { DiskSpace(of: folder) }, then: { [weak self] result in
            guard let self, folder == currentFolder, case .success(let space) = result else { return }
            show(space)
        })
    }

    private func show(_ space: DiskSpace?) {
        usage.isHidden = space == nil
        disk.stringValue = space?.name ?? ""
        guard let space else { return capacity.stringValue = "저장 공간을 확인할 수 없습니다" }
        (usage.maxValue, usage.doubleValue) = (Double(space.total), Double(space.total - space.free))
        let text = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        capacity.stringValue = "\(text(space.free)) 여유"
        capacity.toolTip = "\(text(space.total)) 중 \(capacity.stringValue)"
    }

    /// Replaces the roots. Those that were there before stay as they are, with what is open in them.
    func setSections(_ groups: [(title: String, roots: [(title: String, url: URL, symbol: String, role: TreeNode.Role)])]) {
        _ = view
        let old = sections.flatMap(\.shown)
        let next = groups.map { group in
            TreeNode(group.title, .section, key: group.title, children: .read(group.roots.map { root in
                let kind = TreeNode.Kind.folder(root.url, symbol: root.symbol, role: root.role, expandable: !ops.isInTrash(root.url))
                let node = TreeNode(root.title, kind, key: group.title + "\u{0}" + root.url.path)
                return old.first { $0.key == node.key && $0.kind == node.kind && $0.title == node.title } ?? node
            }))
        }
        guard next.map(\.key) != sections.map(\.key) || !next.flatMap(\.shown).elementsEqual(old, by: ===) else { return }
        reloadPreservingContext {
            sections = next
            outline.reloadData()
            sections.forEach { outline.expandItem($0) }
            sections.forEach(restoreExpansion)
        }
    }

    /// Keep the selected folder, not its old row number, and reroute an interrupted reveal.
    private func reloadPreservingContext(_ reload: () -> Void) {
        let selected = outline.item(atRow: outline.selectedRow)
        reload()
        if let selected {
            let row = outline.row(forItem: selected)
            if row < 0 { outline.deselectAll(nil) } else { outline.selectRowIndexes([row], byExtendingSelection: false) }
        }
        if let reveal, reveal.node == nil || outline.row(forItem: reveal.node) < 0 { show(reveal.url) }
    }

    /// Rereads open folders now, and closed ones when they are opened the next time.
    func refresh() { sections.flatMap(\.shown).forEach(reread) }

    private func reread(_ node: TreeNode) {
        guard !outline.isItemExpanded(node) else { return load(node) }
        node.children = .unread
        node.token += 1
    }

    /// With a row to start from.
    func takeKeyboard() -> Bool {
        guard outline.window?.makeFirstResponder(outline) == true else { return false }
        let first = (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? TreeNode)?.url != nil }
        if outline.selectedRow < 0, let first { outline.selectRowIndexes([first], byExtendingSelection: false) }
        return true
    }

    /// Highlights a visible row for `url` without expanding or navigating. Leaves someone alone who is on the way through the sidebar.
    func highlight(_ url: URL) {
        guard outline.window == nil || outline.window?.firstResponder !== outline || outline.selectedRow < 0 else { return }
        let rows = (0..<outline.numberOfRows).filter { (outline.item(atRow: $0) as? TreeNode)?.url == url.standardizedFileURL }
        let row = rows.contains(outline.selectedRow) ? outline.selectedRow : rows.first
        if let row { outline.selectRowIndexes([row], byExtendingSelection: false) } else { outline.deselectAll(nil) }
    }

    /// The folder that a menu of the sidebar is for: the one under the pointer, or else the selected one.
    var clickedPlace: (url: URL, role: TreeNode.Role)? {
        let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
        guard case let .folder(url, _, role, _)? = (outline.item(atRow: row) as? TreeNode)?.kind else { return nil }
        return (url, role)
    }

    func folder(under event: NSEvent) -> URL? {
        (outline.item(atRow: outline.row(at: outline.convert(event.locationInWindow, from: nil))) as? TreeNode)?.url
    }

    /// Opens the tree down to a folder, from the place nearest to it, and brings it into view.
    func show(_ url: URL) {
        reveal = nil
        let target = url.standardizedFileURL
        let isAbove = { (node: TreeNode) in node.url.map { Self.contains($0, target) } == true }
        guard let start = sections.flatMap(\.shown).filter(isAbove).max(by: { ($0.url?.path.count ?? 0) < ($1.url?.path.count ?? 0) }) else {
            reveal = (target, nil)
            return
        }
        approach(target, from: start)
    }

    /// Goes on from a folder whose subfolders have been read. The next ones may have to be read first.
    private func approach(_ target: URL, from node: TreeNode) {
        if node.url?.path != target.path {
            outline.expandItem(node)
            guard case .read(let folders) = node.children else {
                reveal = (target, node)
                return
            }
            if let next = folders.first(where: { $0.url.map { Self.contains($0, target) } == true }) { return approach(target, from: next) }
        }
        reveal = nil
        let row = outline.row(forItem: node)
        guard row >= 0 else { return }
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
    }

    private static func contains(_ folder: URL, _ url: URL) -> Bool {
        url.path == folder.path || url.path.pathBelow(folder.path) != nil
    }

    private func openFolder(at row: Int) {
        guard let url = (outline.item(atRow: row) as? TreeNode)?.url else { return }
        reveal = nil
        onNavigate?(url)
    }

    @objc private func ejectClicked(_ sender: NSButton) {
        if let url = (outline.item(atRow: outline.row(for: sender)) as? TreeNode)?.url { onEject?(url) }
    }

    @objc private func clicked() { openFolder(at: outline.clickedRow) }

    private func load(_ node: TreeNode) {
        guard let url = node.url else { return }
        node.token += 1
        let (token, hidden, loader) = (node.token, includeHidden, loader)
        background({ try loader(url, hidden) }, then: { [weak self] result in
            guard let self, node.token == token, hidden == self.includeHidden, outline.row(forItem: node) >= 0 else { return }
            switch result {
            case .success(let folders): show(folders, in: node)
            case .failure(let error):
                reloadPreservingContext {
                    node.children = .read([TreeNode("\(url.path): \(error.localizedDescription)", .note(error: true), key: node.key + "\u{0}error")])
                    outline.reloadItem(node, reloadChildren: true)
                }
            }
            if let reveal {
                if reveal.node === node { approach(reveal.url, from: node) }
            } else if let currentFolder { highlight(currentFolder) }
        })
    }

    /// Folders that were there before keep their rows and what is open in them, which is read again in turn.
    private func show(_ folders: [(url: URL, expandable: Bool)], in node: TreeNode) {
        let before: [TreeNode] = if case .read(let nodes) = node.children { nodes } else { [] }
        let known = Dictionary(before.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let after = folders.map { folder in
            let key = node.key + "\u{0}" + folder.url.path
            if let child = known[key], child.expandable == folder.expandable { return child }
            return TreeNode(folder.url.lastPathComponent, .folder(folder.url, symbol: "folder", role: .folder, expandable: folder.expandable), key: key)
        }
        let isSame = !before.isEmpty && after.elementsEqual(before, by: ===)
        if !isSame {
            reloadPreservingContext {
                node.children = .read(after)
                outline.reloadItem(node, reloadChildren: true)
                restoreExpansion(node)
            }
        }
        after.filter { known[$0.key] === $0 }.forEach(reread)
    }

    private func restoreExpansion(_ node: TreeNode) {
        for child in node.shown where child.url != nil && expanded.contains(child.key) {
            outline.expandItem(child)
            if case .read = child.children { restoreExpansion(child) }
        }
    }

    /// Immediate subfolders in natural order, without packages. Linked folders are leaves, so links never loop.
    nonisolated static func subfolders(_ url: URL, includeHidden: Bool) throws -> [(url: URL, expandable: Bool)] {
        try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                                    options: includeHidden ? [] : [.skipsHiddenFiles])
            .filter(leadsToFolder)
            .map { ($0.standardizedFileURL, (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true) }
            .sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
    }

    // MARK: Outline data source and delegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? TreeNode)?.shown.count ?? sections.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? TreeNode)?.shown[index] ?? sections[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? TreeNode)?.expandable == true
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? TreeNode, node.url != nil else { return }
        expanded.insert(node.key)
        if case .unread = node.children { load(node) }
    }

    /// A later expansion reads the folder again, including after an error.
    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? TreeNode, node.url != nil else { return }
        expanded.remove(node.key)
        node.children = .unread
        node.token += 1
    }

    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
        (item as? TreeNode)?.kind != .section
    }

    /// Sections are always open, so they have nothing to turn.
    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool {
        (item as? TreeNode)?.kind != .section
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? TreeNode)?.url != nil
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? TreeNode)?.kind == .section
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let row = StudioRowView()
        row.surface = Studio.rail
        row.tintsSelection = true
        return row
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? TreeNode else { return nil }
        let (symbol, tint, font): (String?, NSColor, NSFont) = switch node.kind {
        case .section: (nil, Studio.muted, .systemFont(ofSize: 11, weight: .medium))
        case let .folder(_, symbol, _, _):
            (symbol, Studio.muted, .systemFont(ofSize: 13.5))
        case .note(let error): (error ? "exclamationmark.triangle" : "ellipsis", error ? Studio.accent : Studio.muted, .systemFont(ofSize: 12))
        }
        let label = Studio.label(node.title, font: font, color: node.url == nil ? tint : Studio.ink)
        label.lineBreakMode = .byTruncatingMiddle
        let image = symbol.map { NSImageView(image: NSImage(systemSymbolName: $0, accessibilityDescription: nil) ?? NSImage()) }
        image?.contentTintColor = tint
        let cell = NSTableCellView()
        cell.toolTip = node.url?.path ?? node.title
        let row = Studio.row([image?.size(width: 16, height: 16), label].compactMap { $0 }, spacing: 6)
        if case .folder(_, _, .ejectable, _) = node.kind {
            let eject = StudioButton("꺼내기", symbol: "eject", action: #selector(ejectClicked(_:)))
            eject.target = self
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            row.distribution = .fill
            row.addArrangedSubview(eject)
            row.setCustomSpacing(0, after: label)
        }
        cell.pin(row)
        return cell
    }
}
