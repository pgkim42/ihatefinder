import AppKit
import IHateFinderCore
import Quartz

/// One window: a sidebar and one or two panes. Every command acts on the focused pane.
@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    /// Outside programs this window asks to open files, apps or Terminal.
    enum Launch: Equatable {
        case files([URL])
        case app(URL, [URL])
        case terminal(URL)
        case fullDiskAccess
        case share([URL])
        case airDrop([URL])
    }

    struct UndoEntry {
        let title: String
        let steps: [UndoStep]
    }

    let left: FilePaneController
    let right: FilePaneController
    let tree = FolderTreeController()
    let clipboard: FileClipboard
    private(set) var focused: FilePaneController
    private(set) var dual: Bool
    private(set) var favorites: [URL]
    /// The last 50 file operations of this window, newest last.
    var undoStack: [UndoEntry] = [] { didSet { undoStack = Array(undoStack.suffix(50)) } }
    var lastOutcomes: [Outcome] = []
    /// Running and waiting file operations, in the order they were asked for.
    var operations: [FileOperation] = []
    /// Test seams: conflicts (nil cancels the batch), confirmations, launches, and the end of each operation.
    var decideConflict: ((URL, URL) -> Conflict?)?
    var confirm: (Confirmation) -> Bool = { $0.dialog().runModal() == .alertFirstButtonReturn }
    lazy var launch: (Launch) -> Void = { [unowned self] in self.systemLaunch($0) }
    /// Unmounts a disk and reports why it could not.
    var unmount: @MainActor (URL, @escaping @MainActor @Sendable (String?) -> Void) -> Void = BrowserWindowController.systemUnmount
    var ejecting: Set<URL> = []
    /// Where panes go when their disk is gone.
    var home = FileManager.default.homeDirectoryForCurrentUser
    /// The share menu lives only as long as someone holds it.
    var sharing: NSSharingServicePicker?
    var onSettled: (() -> Void)?
    var onClose: (() -> Void)?
    /// Something that is restored at the next launch may have changed.
    var onChange: (() -> Void)?
    var onNewTab: ((Workspace) -> Void)?
    let footer = Studio.label("")
    let shortcutHint = Studio.label("미리보기  Space")
    lazy var copyAcross = button("F5 복사", nil, #selector(copyToOther))
    lazy var moveAcross = button("F6 이동", nil, #selector(moveToOther))
    let progress = NSProgressIndicator()
    let cancelButton = StudioButton("취소", action: #selector(cancelCurrent))
    let operationsButton = StudioButton("작업 10개", action: #selector(showOperationList(_:)))
    let operationsPopover = NSPopover()
    lazy var operationList = OperationListController { [weak self] in self?.cancel($0) }
    private let store: Store?
    private var buttons: [NSButton] = []
    private let panes = NSSplitViewController()
    private let outer = NSSplitViewController()
    private let content = NSViewController()
    lazy var inspector = FileInspector { [weak self] in self?.toggleInspector() }
    var wantsInspector = true
    lazy var inspectorButton = button("미리보기 패널", "sidebar.right", #selector(toggleInspector))
    lazy var dualButton = button("양쪽 창", "rectangle.split.2x1", #selector(toggleDual))
    private var keyMonitor: Any?
    /// What this tab opened with, for a pane whose folder has not been read yet.
    private let opened: Workspace

    init(clipboard: FileClipboard, store: Store?, ops: FileOps, workspace: Workspace) {
        let start = { (state: PaneState) in
            let fallbacks = [FileManager.default.homeDirectoryForCurrentUser, FileManager.default.temporaryDirectory]
            return FilePaneController(session: BrowserSession(state, ops: ops, fallbacks: fallbacks), grid: state.grid)
        }
        left = start(workspace.left)
        right = start(workspace.right)
        focused = left
        dual = workspace.dual
        opened = workspace
        self.clipboard = clipboard
        self.store = store
        favorites = store?.favorites ?? []
        let window = BrowserWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 880, height: 540)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Studio.canvas
        window.tabbingIdentifier = "study.ihatefinder.browser"
        window.center()
        super.init(window: window)
        window.delegate = self
        let closeButton = window.standardWindowButton(.closeButton)
        closeButton?.target = self
        closeButton?.action = #selector(closeWindow(_:))
        left.browser = self
        right.browser = self
        layout()
        observe()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var other: FilePaneController { focused === left ? right : left }
    var undoTitle: String? { undoStack.last?.title }

    // MARK: Layout

    private func header() -> NSStackView {
        buttons.append(left.create)
        let paths = Studio.row([left.pathControl, right.pathControl], spacing: 0)
        paths.setHuggingPriority(.defaultLow, for: .horizontal)
        return Studio.row([
            button("뒤로", "chevron.left", #selector(goBack)), button("앞으로", "chevron.right", #selector(goForward)),
            button("위", "chevron.up", #selector(goUp)), StudioCanvas(Studio.hairline).size(width: 1, height: 16), paths,
            button("경로 편집", "pencil", #selector(focusPath), hint: "Command-L"),
            button("이 폴더에서 이름 거르기", "magnifyingglass", #selector(find), hint: "Command-F"),
            button("격자 보기", "square.grid.2x2", #selector(toggleGrid)),
            button("추가 작업", "ellipsis.circle", #selector(showActions(_:))),
            StudioCanvas(Studio.hairline).size(width: 1, height: 16), dualButton, inspectorButton,
        ], spacing: 5, inset: 16)
    }

    private func layout() {
        layoutSplits()
        let content = StudioCanvas()
        content.pin(Studio.column([outer.view, StudioCanvas(Studio.hairline).size(height: 1), statusBar().size(height: 36)], spacing: 0))
        window?.contentView = content
        refreshPlaces()
        paneChanged(focused)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.left.list)
            self.outer.splitView.setPosition(202, ofDividerAt: 0)
            self.setDual(self.dual)
        }
    }

    private func layoutSplits() {
        let paneItems = [left, right].map { pane in
            let item = NSSplitViewItem(viewController: pane)
            item.minimumThickness = 260
            item.canCollapse = pane === right
            return item
        }
        paneItems[1].isCollapsed = !dual
        paneItems.forEach(panes.addSplitViewItem)
        let sidebar = NSSplitViewItem(viewController: tree)
        sidebar.minimumThickness = 160
        sidebar.maximumThickness = 240
        sidebar.holdingPriority = .defaultHigh
        outer.addSplitViewItem(sidebar)
        content.addChild(panes)
        content.view = workspaceView(header: header(), panes: panes.view)
        outer.addSplitViewItem(NSSplitViewItem(viewController: content))
        for split in [outer.splitView, panes.splitView] {
            split.isVertical = true
            split.dividerStyle = .thin
        }
        connectSidebar()
    }

    private func button(_ title: String, _ symbol: String?, _ action: Selector, hint: String? = nil) -> NSButton {
        let button = StudioButton(title, symbol: symbol, action: action, hint: hint)
        button.showsState = [#selector(toggleDual), #selector(toggleInspector), #selector(toggleGrid)].contains(action)
        button.target = self
        buttons.append(button)
        return button
    }

    static func menu(_ actions: [String: Selector], order: [String]) -> NSMenu {
        let menu = NSMenu()
        order.forEach { menu.addItem(withTitle: $0, action: actions[$0], keyEquivalent: "") }
        return menu
    }

    /// The list's context menu. Items reach the window controller through the responder chain.
    static func contextMenu(delegate: NSMenuDelegate) -> NSMenu {
        let menu = NSMenu()
        menu.delegate = delegate
        let items: [(String, Selector?)] = [
            ("열기", #selector(openSelection)), ("다른 앱으로 열기", #selector(openWith(_:))), ("새 탭에서 열기", #selector(openInNewTab(_:))),
            ("미리보기 (Space)", #selector(preview)), ("", nil),
            ("새 폴더", #selector(newFolder)), ("새 텍스트 파일", #selector(newTextFile)), ("", nil),
            ("잘라두기", #selector(cut(_:))), ("복사", #selector(copy(_:))), ("붙여넣기", #selector(paste(_:))),
            ("반대쪽으로 복사 (F5)", #selector(copyToOther)), ("반대쪽으로 이동 (F6)", #selector(moveToOther)), ("", nil),
            ("이름 바꾸기", #selector(beginRename)), ("휴지통으로 옮기기", #selector(trash)), ("", nil), ("압축", #selector(compress)), ("", nil),
            ("경로 복사", #selector(copyPath)), ("원래 폴더에서 보기", #selector(revealOriginal)), ("정보 보기", #selector(showInfo)),
            ("터미널에서 열기", #selector(openInTerminal)), ("현재 폴더를 즐겨찾기에 추가", #selector(addFavorite)), ("", nil),
            ("공유…", #selector(share)), ("AirDrop으로 보내기", #selector(airDrop)),
            ("지금 내려받기", #selector(download)), ("내려받은 항목 제거", #selector(evict)),
        ]
        for (title, action) in items {
            menu.addItem(action == nil ? .separator() : NSMenuItem(title: title, action: action, keyEquivalent: ""))
        }
        menu.items[1].submenu = NSMenu()
        return menu
    }

    // MARK: Quick Look

    /// The panel asks the responder chain; the window answers for whichever pane and view has the focus.
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel?) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel?) {
        MainActor.assumeIsolated { previewFocusedPane(in: panel) }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel?) {
        MainActor.assumeIsolated {
            panel?.dataSource = nil
            panel?.delegate = nil
        }
    }

    private func previewFocusedPane(in panel: QLPreviewPanel?) {
        panel?.dataSource = focused
        panel?.delegate = focused
        panel?.reloadData()
    }

    // MARK: State

    private func observe() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.handleKey(event) == true }
            return handled ? nil : event
        }
        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            workspace.addObserver(self, selector: #selector(volumesChanged(_:)), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(redrawLists), name: FileClipboard.changed, object: nil)
        center.addObserver(self, selector: #selector(redrawLists), name: NSApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(favoritesChanged), name: Store.favoritesChanged, object: nil)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.window === window, let action = KeyBinding.action(
            code: event.keyCode, characters: event.charactersIgnoringModifiers ?? "", flags: event.modifierFlags,
            inText: window?.firstResponder is NSTextView, inList: window?.firstResponder == focused.list) else { return false }
        let target = NSApp.target(forAction: action, to: nil, from: self)
        if target as? BrowserWindowController !== self || canPerform(action) { NSApp.sendAction(action, to: target, from: self) }
        return true
    }

    func focus(_ pane: FilePaneController) {
        focused = pane
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.updateController()
            if panel.currentController as? BrowserWindowController === self { previewFocusedPane(in: panel) }
        }
        paneChanged(pane)
    }

    /// Called whenever a pane's listing, selection or status changes.
    func paneChanged(_ pane: FilePaneController) {
        left.setFocusedLook(dual && focused === left)
        right.setFocusedLook(dual && focused === right)
        left.pathControl.isHidden = focused !== left
        right.pathControl.isHidden = focused !== right
        updateButtons()
        if dual {
            let destination = other.folderName
            shortcutHint.stringValue = focused === left ? "Tab 전환    대상: \(destination) →" : "Tab 전환    ← 대상: \(destination)"
            shortcutHint.toolTip = other.session.url.path
            copyAcross.toolTip = "복사 대상: " + other.session.url.path
            moveAcross.toolTip = "이동 대상: " + other.session.url.path
        }
        guard pane === focused else { return }
        tree.includeHidden = pane.session.includeHidden
        tree.highlight(pane.session.url)
        window?.title = pane.folderName
        if !busy {
            let (text, color) = pane.summary()
            footer.stringValue = text
            footer.textColor = color
            footer.toolTip = text
        }
        if !inspector.isHidden { inspector.update(pane.selection) }
        onChange?()
    }

    func setDual(_ on: Bool) {
        dual = on
        copyAcross.isHidden = !on
        moveAcross.isHidden = !on
        if !on {
            shortcutHint.stringValue = "미리보기  Space"
            shortcutHint.toolTip = nil
        }
        dualButton.state = on ? .on : .off
        updateInspector()
        panes.splitViewItems[1].isCollapsed = !on
        content.view.layoutSubtreeIfNeeded()
        if on {
            panes.splitView.setPosition(panes.splitView.bounds.width / 2, ofDividerAt: 0)
            panes.splitView.layoutSubtreeIfNeeded()
            right.table.sizeToFit()
            left.table.sizeToFit()
        }
        if !on, focused === right {
            focus(left)
            window?.makeFirstResponder(left.list)
        }
        paneChanged(focused)
    }

    /// What to restore. Only folders that were read count, so one still loading never replaces the last good one.
    var workspace: Workspace {
        var workspace = Workspace(left: left.session.state ?? opened.left, right: right.session.state ?? opened.right, dual: dual)
        (workspace.left.grid, workspace.right.grid) = (left.isGrid, right.isGrid)
        return workspace
    }

    @objc func redrawLists() {
        for pane in [left, right] where pane.isViewLoaded && !pane.isRenaming {
            pane.refreshCutAppearance()
        }
        updateButtons()
    }

    @objc private func favoritesChanged() {
        guard let saved = store?.favorites, saved != favorites else { return }
        favorites = saved
        refreshPlaces()
    }

    func setFavorites(_ urls: [URL]) {
        favorites = urls
        store?.favorites = urls
        refreshPlaces()
    }
}

/// Enablement and window lifecycle.
extension BrowserWindowController {
    /// Conditions a command can require of the focused pane and window.
    struct Need: OptionSet {
        let rawValue: Int
        static let idle = Need(rawValue: 1 << 0), notEditing = Need(rawValue: 1 << 1), listed = Need(rawValue: 1 << 2)
        static let notNavigating = Need(rawValue: 1 << 3), folder = Need(rawValue: 1 << 4), searching = Need(rawValue: 1 << 5)
        static let selection = Need(rawValue: 1 << 6), single = Need(rawValue: 1 << 7), dual = Need(rawValue: 1 << 8)
        static let back = Need(rawValue: 1 << 9), forward = Need(rawValue: 1 << 10), notRoot = Need(rawValue: 1 << 11)
        static let files = Need(rawValue: 1 << 12), newFavorite = Need(rawValue: 1 << 13), undoable = Need(rawValue: 1 << 14)
        static let outsideTrash = Need(rawValue: 1 << 15), foldersOnly = Need(rawValue: 1 << 16)
        static let remote = Need(rawValue: 1 << 17), downloaded = Need(rawValue: 1 << 18)
        /// Free to change files in the shown folder.
        static let ready: Need = [.notEditing, .listed, .notNavigating]
    }

    /// What each command needs; commands not listed are always available.
    static let needs: [Selector: Need] = [
        #selector(goBack): [.back, .notEditing], #selector(goForward): [.forward, .notEditing], #selector(goUp): [.notRoot, .notEditing],
        #selector(refresh): [.notNavigating, .notEditing], #selector(newFolder): [.ready, .folder], #selector(newTextFile): [.ready, .folder],
        #selector(paste(_:)): [.ready, .folder, .files], #selector(cut(_:)): [.ready, .selection], #selector(copy(_:)): [.ready, .selection],
        #selector(trash): [.ready, .selection, .outsideTrash], #selector(beginRename): [.ready, .single],
        #selector(compress): [.ready, .single, .outsideTrash],
        #selector(copyToOther): [.ready, .dual, .selection], #selector(moveToOther): [.ready, .dual, .selection],
        #selector(openSelection): .selection, #selector(openWith(_:)): .selection, #selector(copyPath): .selection,
        #selector(preview): [.notEditing, .selection], #selector(showInfo): .single, #selector(revealOriginal): [.searching, .single],
        #selector(addFavorite): .newFavorite, #selector(undoFileOperation): [.idle, .undoable],
        #selector(openInNewTab(_:)): .foldersOnly, #selector(download): .remote, #selector(evict): .downloaded,
        #selector(share): .selection, #selector(airDrop): .selection,
    ]

    /// What holds right now.
    var facts: Need {
        let (pane, selection) = (focused, focused.selection)
        let count = selection.count
        let holding: [(Need, Bool)] = [
            (.idle, !busy), (.notEditing, !pane.isRenaming), (.listed, pane.session.state != nil), (.notNavigating, !pane.session.isNavigating),
            (.folder, !pane.isSearching && !pane.isInTrash), (.outsideTrash, !pane.isInTrash),
            (.searching, pane.isSearching), (.selection, count > 0), (.single, count == 1), (.dual, dual),
            (.back, pane.session.canGoBack), (.forward, pane.session.canGoForward), (.notRoot, pane.session.url.path != "/"),
            (.files, clipboard.hasFiles), (.newFavorite, pane.session.state != nil && !favorites.contains(pane.session.url)),
            (.undoable, !undoStack.isEmpty), (.foldersOnly, count > 0 && selection.allSatisfy(\.isDirectory)),
            (.remote, selection.contains { $0.cloud == .remote }), (.downloaded, selection.contains { $0.cloud == .local }),
        ]
        return Need(holding.filter(\.1).map(\.0))
    }

    /// The one place that decides whether a command can run now: toolbar, menus and keys all ask it.
    func canPerform(_ action: Selector) -> Bool {
        canPerform(action, state: facts)
    }

    private func canPerform(_ action: Selector, state: Need) -> Bool {
        if action == #selector(toggleInspector) { return canShowInspector }
        if action == #selector(copyToOther) || action == #selector(moveToOther) {
            guard other.session.state != nil, !other.session.isNavigating, !other.isRenaming else { return false }
            // Only a move into the Trash means something, and not for items already there.
            if other.isInTrash, action == #selector(copyToOther) || focused.isInTrash { return false }
        }
        return state.isSuperset(of: Self.needs[action] ?? [])
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleInspector) { item.state = inspectorButton.state }
        if item.action == #selector(toggleGrid) { item.state = focused.isGrid ? .on : .off }
        if let column = item.action.flatMap({ Self.sorts[$0] }) { item.state = focused.session.sort.column == column ? .on : .off }
        if item.action == #selector(copyToOther) || item.action == #selector(moveToOther) {
            let copying = item.action == #selector(copyToOther)
            item.title = "반대쪽 \(other.folderName)으로 \(copying ? "복사 (F5)" : "이동 (F6)")"
            item.toolTip = other.session.url.path
        }
        let favoriteRules: [Selector: (Int) -> Bool] = [
            #selector(openFavorite): { _ in true }, #selector(removeFavorite): { _ in true },
            #selector(moveFavoriteUp): { $0 > 0 }, #selector(moveFavoriteDown): { [favorites] in $0 + 1 < favorites.count },
        ]
        if item.menu === tree.outline.menu, [#selector(ejectDisk(_:)), #selector(openInNewTab(_:)), #selector(emptyTrash)].contains(item.action) {
            item.representedObject = tree.clickedFolder(item.action == #selector(ejectDisk(_:)) ? .ejectable : nil)
            return item.representedObject != nil
        }
        guard let action = item.action, let rule = favoriteRules[action] else { return item.action.map(canPerform) ?? true }
        guard let favorite = tree.clickedFolder(.favorite), let index = favorites.firstIndex(of: favorite) else { return false }
        item.representedObject = favorite
        return rule(index)
    }

    private func updateButtons() {
        let state = facts
        for button in buttons {
            button.isEnabled = button.action.map { canPerform($0, state: state) } ?? true
            if button.action == #selector(toggleGrid) { button.state = focused.isGrid ? .on : .off }
        }
    }

    // MARK: Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard busy else { return true }
        alert("파일 작업이 남아 있습니다. 작업을 완료하거나 취소한 뒤 닫으십시오.")
        return false
    }

    func windowDidBecomeKey(_ notification: Notification) {
        tree.updateStorage()
        redrawLists()
        onChange?()
    }

    func windowWillClose(_ notification: Notification) {
        keyMonitor.map(NSEvent.removeMonitor)
        keyMonitor = nil
        onClose?()
    }
}
