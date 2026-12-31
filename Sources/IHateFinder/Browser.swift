import AppKit
import IHateFinderCore
import Quartz

/// One window: a sidebar and one or two panes. Every command acts on the focused pane.
@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    let left: FilePaneController
    let right: FilePaneController
    let tree = FolderTreeController()
    let clipboard: FileClipboard
    /// Preferences, undo history and running operations, which all windows have in common.
    let shared: Shared
    private(set) var focused: FilePaneController
    private(set) var dual: Bool
    private(set) var favorites: [URL]
    var lastOutcomes: [Outcome] = []
    /// Running and waiting file operations of this tab, in the order they were asked for.
    var operations: [FileOperation] { shared.operations(of: self) }
    /// Test seams: conflicts (nil cancels the batch), passwords, confirmations, launches, and the end of each operation.
    var decideConflict: ((URL, URL) -> Conflict?)?
    var decidePassword: ((URL, Bool) -> String?)?
    var decideUnlock: ((Confirmation) -> Bool)?
    var confirm: (Confirmation) -> Bool = { $0.dialog().runModal() == .alertFirstButtonReturn }
    lazy var launch: (Launch) -> Void = { [unowned self] in self.systemLaunch($0) }
    /// Whether opening an archive unpacks it here.
    var unpacks: @MainActor (URL) -> Bool = BrowserWindowController.isLeftToTheSystem
    /// Unmounts a disk and reports why it could not.
    var unmount: @MainActor (URL, @escaping @MainActor @Sendable (String?) -> Void) -> Void = BrowserWindowController.systemUnmount
    var ejecting: Set<URL> = []
    /// Connects to a server and reports the folder its files appear in.
    var mount: @MainActor (URL, @escaping @MainActor @Sendable (Result<URL, Problem>) -> Void) -> Void = BrowserWindowController.systemMount
    /// What the sidebar shows besides the places in the home folder. Looked up off the main thread.
    var disks: [Place] = []
    var services: [Place] = []
    var placesRevision = 0
    /// Where panes go when their disk is gone.
    var home = FileManager.default.homeDirectoryForCurrentUser
    /// The share menu lives only as long as someone holds it.
    var sharing: NSSharingServicePicker?
    var onSettled: (() -> Void)?
    var onClosingTabs: ((Int) -> Void)?
    var onClose: (() -> Void)?
    /// Something that is restored at the next launch may have changed.
    var onChange: (() -> Void)?
    var onNewTab: ((Workspace) -> Void)?
    /// Like `onNewTab`, for a tab that stays behind this one.
    var onBackgroundTab: ((Workspace) -> Void)?
    var onNewWindow: ((Workspace) -> Void)?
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
    private(set) var buttons: [NSButton] = []
    let panes = NSSplitViewController()
    /// The sidebar and everything else.
    let outer = NSSplitViewController()
    private let content = NSViewController()
    lazy var inspector = FileInspector { [weak self] in self?.toggleInspector() }
    lazy var inspectorButton = button("미리보기 패널", "sidebar.right", #selector(toggleInspector))
    lazy var dualButton = button("양쪽 창", "rectangle.split.2x1", #selector(toggleDual))
    private var monitors: [Any] = []
    /// What this tab opened with, for a pane whose folder has not been read yet.
    private let opened: Workspace
    private(set) var isBuilt = false
    private(set) var isClosed = false
    /// The window's frame from before it filled the screen.
    var ordinaryFrame: NSRect?

    /// A tab that is not looked at yet can stay empty until `build()`.
    init(clipboard: FileClipboard, store: Store?, ops: FileOps, workspace: Workspace, shared: Shared? = nil, builds: Bool = true) {
        let shared = shared ?? Shared(store)
        // Hidden items are a tab choice, even when the second pane came from another tab.
        var workspace = workspace
        workspace.right.includeHidden = workspace.left.includeHidden
        let start = { (state: PaneState) in
            let fallbacks = [FileManager.default.homeDirectoryForCurrentUser, FileManager.default.temporaryDirectory]
            let session = BrowserSession(state, ops: ops, fallbacks: fallbacks, foldersFirst: shared.settings.current.foldersFirst)
            return FilePaneController(session: session, settings: shared.settings, grid: state.grid)
        }
        left = start(workspace.left)
        right = start(workspace.right)
        focused = left
        dual = workspace.dual
        opened = workspace
        self.clipboard = clipboard
        self.store = store
        self.shared = shared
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
        window.title = left.folderName
        observe()
        if builds { build() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var other: FilePaneController { focused === left ? right : left }

    // MARK: Layout

    private func header() -> NSStackView {
        buttons.append(left.create)
        let paths = Studio.row([left.pathControl, right.pathControl], spacing: 0)
        paths.setHuggingPriority(.init(1), for: .horizontal)
        let row = Studio.row([
            historyButton("뒤로", "chevron.left", #selector(goBack)), historyButton("앞으로", "chevron.right", #selector(goForward)),
            button("위", "chevron.up", #selector(goUp)), StudioCanvas(Studio.hairline).size(width: 1, height: 16), paths,
            button("경로 편집", "pencil", #selector(focusPath), hint: "Command-L"),
            button("이 폴더에서 이름 거르기", "magnifyingglass", #selector(find), hint: "Command-F"),
            button("격자 보기", "square.grid.2x2", #selector(toggleGrid)),
            button("추가 작업", "ellipsis.circle", #selector(showActions(_:))),
            StudioCanvas(Studio.hairline).size(width: 1, height: 16), dualButton, inspectorButton,
        ], spacing: 5, inset: 16)
        // The bar takes what is left, and the buttons stay where they are whatever the path.
        (paths.distribution, row.distribution) = (.fill, .fill)
        return row
    }

    /// Fills the window with what it shows, and reads the folders.
    func build() {
        guard !isBuilt else { return }
        isBuilt = true
        layout()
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
            // Another app may have asked for something in the other list by now.
            self.window?.makeFirstResponder(self.focused.list)
            self.showSidebar()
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
        sidebar.maximumThickness = 420
        // Just more than the files' 250. With anything higher AppKit keeps the least width, and the divider cannot be moved.
        sidebar.holdingPriority = .init(251)
        sidebar.canCollapse = false
        sidebar.isCollapsed = !shared.settings.current.showsSidebar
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

    /// A right click lists where the button leads.
    private func historyButton(_ title: String, _ symbol: String, _ action: Selector) -> NSButton {
        let button = button(title, symbol, action, hint: "오른쪽 클릭으로 목록 보기")
        button.menu = NSMenu()
        button.menu?.delegate = self
        return button
    }

    private func button(_ title: String, _ symbol: String?, _ action: Selector, hint: String? = nil) -> NSButton {
        let button = StudioButton(title, symbol: symbol, action: action, hint: hint)
        button.showsState = [#selector(toggleDual), #selector(toggleInspector), #selector(toggleGrid)].contains(action)
        button.target = self
        buttons.append(button)
        return button
    }

    // MARK: Quick Look

    /// The panel asks the responder chain; the window answers for whichever pane and view has the focus.
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel?) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel?) {
        MainActor.assumeIsolated { focused.offer(to: panel) }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel?) {
        MainActor.assumeIsolated {
            panel?.dataSource = nil
            panel?.delegate = nil
        }
    }

    // MARK: State

    private func observe() {
        let watch = { [weak self] (events: NSEvent.EventTypeMask, handle: @escaping @MainActor (BrowserWindowController, NSEvent) -> Bool) in
            NSEvent.addLocalMonitorForEvents(matching: events) { event in
                let handled = MainActor.assumeIsolated { self.map { handle($0, event) } == true }
                return handled ? nil : event
            }
        }
        monitors = [watch(.keyDown) { $0.handleKey($1) }, watch(.otherMouseUp) { $0.handleExtraButton($1) }].compactMap { $0 }
        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            workspace.addObserver(self, selector: #selector(volumesChanged(_:)), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(redrawLists), name: FileClipboard.changed, object: nil)
        center.addObserver(self, selector: #selector(redrawLists), name: NSApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(favoritesChanged), name: Store.favoritesChanged, object: nil)
        center.addObserver(self, selector: #selector(settingsChanged), name: Settings.changed, object: shared.settings)
        center.addObserver(self, selector: #selector(leaveTrashed(_:)), name: Shared.trashed, object: shared)
        center.addObserver(self, selector: #selector(sidebarResized(_:)), name: NSSplitView.didResizeSubviewsNotification, object: outer.splitView)
    }

    func focus(_ pane: FilePaneController) {
        focused = pane
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.updateController()
            if panel.currentController as? BrowserWindowController === self { pane.offer(to: panel) }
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
            copyAcross.toolTip = "복사 대상: \(other.session.url.path)\nF5 또는 Option-5"
            moveAcross.toolTip = "이동 대상: \(other.session.url.path)\nF6 또는 Option-6"
        }
        guard pane === focused else { return }
        tree.includeHidden = pane.session.includeHidden
        tree.showCurrent(pane.session.url, following: shared.settings.current.sidebarFollows)
        window?.title = pane.folderName
        if !busy {
            // With two panes each says this below its own list.
            let (text, color) = dual ? ("", Studio.muted) : pane.summary()
            footer.stringValue = text
            footer.textColor = color
            footer.toolTip = text
        }
        if !inspector.isHidden { inspector.update(pane.selection, revision: pane.session.revision) }
        onChange?()
    }

    func setDual(_ on: Bool) {
        build()
        dual = on
        copyAcross.isHidden = !on
        moveAcross.isHidden = !on
        if !on {
            shortcutHint.stringValue = "미리보기  Space"
            shortcutHint.toolTip = nil
        }
        dualButton.state = on ? .on : .off
        updateInspector()
        let returns = on && right.isViewLoaded && !right.session.isWatching
        panes.splitViewItems[1].isCollapsed = !on
        right.session.isWatching = on
        if returns { right.session.reload() }
        outer.view.layoutSubtreeIfNeeded()
        // AppKit takes the room for another pane from the sidebar first.
        showSidebar()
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
        (workspace.left.includeHidden, workspace.right.includeHidden) = (left.session.includeHidden, left.session.includeHidden)
        (workspace.left.grid, workspace.right.grid) = (left.isGrid, right.isGrid)
        // The Trash has its own order, which is not for other folders.
        if let order = left.orderOutsideTrash { (workspace.left.sortColumn, workspace.left.ascending) = (order.column, order.ascending) }
        if let order = right.orderOutsideTrash { (workspace.right.sortColumn, workspace.right.ascending) = (order.column, order.ascending) }
        return workspace
    }

    /// Another window may have changed a preference.
    @objc private func settingsChanged() {
        guard isBuilt else { return }
        showSidebar()
        [left, right].forEach { $0.settingsChanged() }
        updateInspector()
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

/// The window's life.
extension BrowserWindowController {
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard busy else { return true }
        refuse("파일 작업이 남아 있습니다. 작업을 완료하거나 취소한 뒤 닫으십시오.")
        return false
    }

    override func showWindow(_ sender: Any?) {
        build()
        super.showWindow(sender)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        build()
        showSidebar()
        tree.updateStorage()
        redrawLists()
        onChange?()
    }

    /// Someone can look at a tab without giving it the keyboard.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        if window?.occlusionState.contains(.visible) == true { build() }
    }

    @objc func redrawLists() {
        for pane in [left, right] where pane.isViewLoaded && !pane.isRenaming {
            pane.refreshCutAppearance()
        }
        updateButtons()
    }

    func windowDidBecomeMain(_ notification: Notification) { redrawSelections() }
    func windowDidResignMain(_ notification: Notification) { redrawSelections() }

    private func redrawSelections() {
        ([tree.outline] + [left, right].filter(\.isViewLoaded).map(\.list)).forEach { $0.redrawSelection() }
    }

    func windowWillClose(_ notification: Notification) {
        isClosed = true
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        left.stop()
        right.stop()
        onClose?()
    }
}
