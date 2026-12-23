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

    let outline = NSOutlineView()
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
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked)
        outline.registerForDraggedTypes([.fileURL, Self.favoriteType])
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

    func updateStorage() {
        let root = URL(fileURLWithPath: "/")
        let values = try? root.resourceValues(forKeys: [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        guard let total = values?.volumeTotalCapacity, let free = values?.volumeAvailableCapacity, total > 0 else {
            usage.isHidden = true
            capacity.stringValue = "저장 공간을 확인할 수 없습니다"
            return
        }
        disk.stringValue = values?.volumeName ?? root.path
        usage.isHidden = false
        usage.maxValue = Double(total)
        usage.doubleValue = Double(total - free)
        let bytes = ByteCountFormatter()
        capacity.stringValue = "\(bytes.string(fromByteCount: Int64(free))) 여유"
        capacity.toolTip = "\(bytes.string(fromByteCount: Int64(total))) 중 \(capacity.stringValue)"
    }

    /// Replaces the roots, keeping expansion by section and path.
    func setSections(_ groups: [(title: String, roots: [(title: String, url: URL, symbol: String, role: TreeNode.Role)])]) {
        _ = view
        sections = groups.map { group in
            TreeNode(group.title, .section, key: group.title, children: .read(group.roots.map { root in
                TreeNode(root.title, .folder(root.url, symbol: root.symbol, role: root.role, expandable: !ops.isInTrash(root.url)),
                         key: group.title + "\u{0}" + root.url.path)
            }))
        }
        outline.reloadData()
        sections.forEach { outline.expandItem($0) }
        sections.forEach(restoreExpansion)
    }

    /// Rereads expanded roots now; collapsed ones are read on their next expansion.
    func refresh() {
        for root in sections.flatMap(\.shown) {
            root.children = .unread
            root.token += 1
            if outline.isItemExpanded(root) { load(root) } else { outline.reloadItem(root, reloadChildren: true) }
        }
    }

    /// Highlights a visible row for `url` without expanding or navigating.
    func highlight(_ url: URL) {
        let rows = (0..<outline.numberOfRows).filter { (outline.item(atRow: $0) as? TreeNode)?.url == url.standardizedFileURL }
        let row = rows.contains(outline.selectedRow) ? outline.selectedRow : rows.first
        if let row { outline.selectRowIndexes([row], byExtendingSelection: false) } else { outline.deselectAll(nil) }
    }

    /// The folder under the clicked row, if it has `role` when one is given, for the sidebar menu.
    func clickedFolder(_ role: TreeNode.Role? = nil) -> URL? {
        let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
        guard case .folder(let url, _, let found, _)? = (outline.item(atRow: row) as? TreeNode)?.kind else { return nil }
        return role == nil || role == found ? url : nil
    }

    @objc private func ejectClicked(_ sender: NSButton) {
        if let url = (outline.item(atRow: outline.row(for: sender)) as? TreeNode)?.url { onEject?(url) }
    }

    @objc private func clicked() {
        if let url = (outline.item(atRow: outline.clickedRow) as? TreeNode)?.url { onNavigate?(url) }
    }

    private func load(_ node: TreeNode) {
        guard let url = node.url else { return }
        node.token += 1
        let (token, hidden, loader) = (node.token, includeHidden, loader)
        background({ try loader(url, hidden) }, then: { [weak self] result in
            guard let self, node.token == token, hidden == self.includeHidden else { return }
            node.children = switch result {
            case .success(let folders): .read(folders.map { folder in
                TreeNode(folder.url.lastPathComponent, .folder(folder.url, symbol: "folder", role: .folder, expandable: folder.expandable),
                         key: node.key + "\u{0}" + folder.url.path)
            })
            case .failure(let error): .read([TreeNode("\(url.path): \(error.localizedDescription)", .note(error: true), key: node.key + "\u{0}error")])
            }
            self.outline.reloadItem(node, reloadChildren: true)
            self.restoreExpansion(node)
        })
    }

    private func restoreExpansion(_ node: TreeNode) {
        node.shown.filter { $0.url != nil && expanded.contains($0.key) }.forEach { outline.expandItem($0) }
    }

    /// Immediate subfolders in natural order, without packages. Linked folders are leaves, so links never loop.
    nonisolated static func subfolders(_ url: URL, includeHidden: Bool) throws -> [(url: URL, expandable: Bool)] {
        try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                                    options: includeHidden ? [] : [.skipsHiddenFiles])
            .filter { item in
                let values = try? item.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                return values?.isDirectory == true && values?.isPackage != true
            }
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
