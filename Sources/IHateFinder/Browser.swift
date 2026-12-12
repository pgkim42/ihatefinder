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
    var busy = false { didSet { updateButtons() } }
    /// Test seams: conflicts (nil cancels the batch), confirmations, launches, and the end of each operation.
    var decideConflict: ((URL, URL) -> Conflict?)?
    var confirm: (String) -> Bool = { message in
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "열기")
        alert.addButton(withTitle: "취소")
        return alert.runModal() == .alertFirstButtonReturn
    }
    lazy var launch: (Launch) -> Void = { [unowned self] in self.systemLaunch($0) }
    var onSettled: (() -> Void)?
    var onClose: (() -> Void)?
    var remembered: Conflict?
    var job: FileJob?
    let footer = Studio.label("")
    let shortcutHint = Studio.label("미리보기  Space")
    lazy var copyAcross = button("F5 복사", nil, #selector(copyToOther))
    lazy var moveAcross = button("F6 이동", nil, #selector(moveToOther))
    let progress = NSProgressIndicator()
    let cancelButton = StudioButton("취소", action: #selector(cancelOperation(_:)))
    private let store: Store?
    private var buttons: [NSButton] = []
    private let panes = NSSplitViewController()
    private let outer = NSSplitViewController()
    private let workspace = NSViewController()
    lazy var inspector = FileInspector { [weak self] in self?.toggleInspector() }
    var wantsInspector = true
    lazy var inspectorButton = button("미리보기 패널", "sidebar.right", #selector(toggleInspector))
    lazy var dualButton = button("양쪽 창", "rectangle.split.2x1", #selector(toggleDual))
    private var keyMonitor: Any?
    private var savedWorkspace: Workspace?

    /// With `folders`, both panes start there and nothing is restored or saved.
    init(clipboard: FileClipboard, store: Store? = Store(), ops: FileOps = FileOps(clone: true), folders: (URL, URL)? = nil) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let saved = folders == nil ? store?.workspace : nil
        let start = { (state: PaneState?, folder: URL?) in
            FilePaneController(session: BrowserSession(state ?? PaneState(path: (folder ?? home).path), ops: ops,
                                                       fallbacks: folder == nil ? [home, FileManager.default.temporaryDirectory] : []))
        }
        left = start(saved?.left, folders?.0)
        right = start(saved?.right, folders?.1)
        focused = left
        dual = saved?.dual ?? false
        self.clipboard = clipboard
        self.store = folders == nil ? store : nil
        favorites = self.store?.favorites ?? []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 880, height: 540)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Studio.canvas
        window.center()
        super.init(window: window)
        window.delegate = self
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
            button("축소판 보기", "square.grid.2x2", #selector(toggleThumbnails)),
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
            self.window?.makeFirstResponder(self.left.table)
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
        workspace.addChild(panes)
        workspace.view = workspaceView(header: header(), panes: panes.view)
        outer.addSplitViewItem(NSSplitViewItem(viewController: workspace))
        for split in [outer.splitView, panes.splitView] {
            split.isVertical = true
            split.dividerStyle = .thin
        }
        tree.onNavigate = { [weak self] url in
            self?.open(url)
            // NSOutlineView finishes tracking a click after sending its action.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window?.firstResponder === self.tree.outline else { return }
                self.window?.makeFirstResponder(self.focused.table)
            }
        }
        tree.outline.menu = Self.menu(["즐겨찾기 열기": #selector(openFavorite), "즐겨찾기에서 제거": #selector(removeFavorite),
                                       "즐겨찾기 위로 이동": #selector(moveFavoriteUp), "즐겨찾기 아래로 이동": #selector(moveFavoriteDown)],
                                      order: ["즐겨찾기 열기", "즐겨찾기에서 제거", "즐겨찾기 위로 이동", "즐겨찾기 아래로 이동"])
    }

    private func button(_ title: String, _ symbol: String?, _ action: Selector, hint: String? = nil) -> NSButton {
        let button = StudioButton(title, symbol: symbol, action: action, hint: hint)
        button.showsState = [#selector(toggleDual), #selector(toggleInspector), #selector(toggleThumbnails)].contains(action)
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
            ("열기", #selector(openSelection)), ("다른 앱으로 열기", #selector(openWith(_:))), ("미리보기 (Space)", #selector(preview)), ("", nil),
            ("새 폴더", #selector(newFolder)), ("새 텍스트 파일", #selector(newTextFile)), ("", nil),
            ("잘라두기", #selector(cut(_:))), ("복사", #selector(copy(_:))), ("붙여넣기", #selector(paste(_:))),
            ("반대쪽으로 복사 (F5)", #selector(copyToOther)), ("반대쪽으로 이동 (F6)", #selector(moveToOther)), ("", nil),
            ("이름 바꾸기", #selector(beginRename)), ("휴지통으로 옮기기", #selector(trash)), ("", nil), ("압축", #selector(compress)), ("", nil),
            ("경로 복사", #selector(copyPath)), ("원래 폴더에서 보기", #selector(revealOriginal)), ("정보 보기", #selector(showInfo)),
            ("터미널에서 열기", #selector(openInTerminal)), ("현재 폴더를 즐겨찾기에 추가", #selector(addFavorite)),
        ]
        for (title, action) in items {
            menu.addItem(action == nil ? .separator() : NSMenuItem(title: title, action: action, keyEquivalent: ""))
        }
        menu.items[1].submenu = NSMenu()
        return menu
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
            workspace.addObserver(self, selector: #selector(refreshPlaces), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(redrawLists), name: FileClipboard.changed, object: nil)
        center.addObserver(self, selector: #selector(redrawLists), name: NSApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(favoritesChanged), name: Store.favoritesChanged, object: nil)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.window === window, let action = KeyBinding.action(
            code: event.keyCode, characters: event.charactersIgnoringModifiers ?? "", flags: event.modifierFlags,
            inText: window?.firstResponder is NSTextView, inList: window?.firstResponder == focused.table) else { return false }
        let target = NSApp.target(forAction: action, to: nil, from: self)
        if target as? BrowserWindowController !== self || canPerform(action) { NSApp.sendAction(action, to: target, from: self) }
        return true
    }

    func focus(_ pane: FilePaneController) {
        focused = pane
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { QLPreviewPanel.shared().updateController() }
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
            let destination = other.session.url.lastPathComponent
            shortcutHint.stringValue = focused === left ? "Tab 전환    대상: \(destination) →" : "Tab 전환    ← 대상: \(destination)"
            shortcutHint.toolTip = other.session.url.path
            copyAcross.toolTip = "복사 대상: " + other.session.url.path
            moveAcross.toolTip = "이동 대상: " + other.session.url.path
        }
        guard pane === focused else { return }
        tree.includeHidden = pane.session.includeHidden
        tree.highlight(pane.session.url)
        window?.title = pane.session.url.lastPathComponent
        if !busy {
            let (text, color) = pane.summary()
            footer.stringValue = text
            footer.textColor = color
            footer.toolTip = text
        }
        if !inspector.isHidden { inspector.update(pane.selection) }
        if window?.isKeyWindow == true { saveWorkspace() }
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
        workspace.view.layoutSubtreeIfNeeded()
        if on {
            panes.splitView.setPosition(panes.splitView.bounds.width / 2, ofDividerAt: 0)
            panes.splitView.layoutSubtreeIfNeeded()
            right.table.sizeToFit()
            left.table.sizeToFit()
        }
        if !on, focused === right {
            focus(left)
            window?.makeFirstResponder(left.table)
        }
        paneChanged(focused)
    }

    /// Saves folders only after they were read, so an unread startup folder never replaces a saved one.
    func saveWorkspace() {
        guard let store else { return }
        let saved = savedWorkspace ?? store.workspace
        let home = PaneState(path: FileManager.default.homeDirectoryForCurrentUser.path)
        let workspace = Workspace(left: left.session.state ?? saved?.left ?? home, right: right.session.state ?? saved?.right ?? home, dual: dual)
        guard workspace != savedWorkspace else { return }
        store.workspace = workspace
        savedWorkspace = workspace
    }

    @objc func redrawLists() {
        for pane in [left, right] where pane.isViewLoaded && !pane.isRenaming {
            pane.table.refreshCutAppearance()
        }
        updateButtons()
    }

    @objc func refreshPlaces() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let places = [("홈", home, "house"), ("데스크탑", home.appendingPathComponent("Desktop"), "desktopcomputer"),
                      ("문서", home.appendingPathComponent("Documents"), "doc.text"),
                      ("다운로드", home.appendingPathComponent("Downloads"), "arrow.down.circle"),
                      ("응용 프로그램", URL(fileURLWithPath: "/Applications"), "square.grid.2x2")]
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsBrowsableKey, .volumeIsEjectableKey]
        let disks = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? [])
            .filter { $0.path == "/" || $0.path.hasPrefix("/Volumes/") }
            .compactMap { volume -> (String, URL, String, Bool)? in
                let values = try? volume.resourceValues(forKeys: Set(keys))
                guard values?.volumeIsBrowsable != false else { return nil }
                let symbol = values?.volumeIsEjectable == true ? "externaldrive" : "internaldrive"
                return (values?.volumeName ?? volume.lastPathComponent, volume, symbol, false)
            }
        tree.setSections([("즐겨찾기", favorites.map { ($0.lastPathComponent.isEmpty ? $0.path : $0.lastPathComponent, $0, "star", true) }),
                          ("위치", places.map { ($0.0, $0.1, $0.2, false) })] + (disks.isEmpty ? [] : [("디스크", disks)]))
        tree.updateStorage()
        tree.highlight(focused.session.url)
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
        static let notLoading = Need(rawValue: 1 << 3), folder = Need(rawValue: 1 << 4), searching = Need(rawValue: 1 << 5)
        static let selection = Need(rawValue: 1 << 6), single = Need(rawValue: 1 << 7), dual = Need(rawValue: 1 << 8)
        static let back = Need(rawValue: 1 << 9), forward = Need(rawValue: 1 << 10), notRoot = Need(rawValue: 1 << 11)
        static let files = Need(rawValue: 1 << 12), newFavorite = Need(rawValue: 1 << 13), undoable = Need(rawValue: 1 << 14)
        /// Free to change files in the shown folder.
        static let ready: Need = [.idle, .notEditing, .listed, .notLoading]
    }

    /// What each command needs; commands not listed are always available.
    static let needs: [Selector: Need] = [
        #selector(goBack): [.back, .notEditing], #selector(goForward): [.forward, .notEditing], #selector(goUp): [.notRoot, .notEditing],
        #selector(refresh): [.notLoading, .notEditing], #selector(newFolder): [.ready, .folder], #selector(newTextFile): [.ready, .folder],
        #selector(paste(_:)): [.ready, .folder, .files], #selector(cut(_:)): [.ready, .selection], #selector(copy(_:)): [.ready, .selection],
        #selector(trash): [.ready, .selection], #selector(beginRename): [.ready, .single], #selector(compress): [.ready, .single],
        #selector(copyToOther): [.ready, .dual, .selection], #selector(moveToOther): [.ready, .dual, .selection],
        #selector(openSelection): .selection, #selector(openWith(_:)): .selection, #selector(copyPath): .selection,
        #selector(preview): [.notEditing, .selection], #selector(showInfo): .single, #selector(revealOriginal): [.searching, .single],
        #selector(addFavorite): .newFavorite, #selector(undoFileOperation): [.idle, .undoable],
    ]

    /// What holds right now.
    var facts: Need {
        let (pane, count) = (focused, focused.selection.count)
        let holding: [(Need, Bool)] = [
            (.idle, !busy), (.notEditing, !pane.isRenaming), (.listed, pane.session.state != nil), (.notLoading, !pane.session.isLoading),
            (.folder, !pane.isSearching), (.searching, pane.isSearching), (.selection, count > 0), (.single, count == 1), (.dual, dual),
            (.back, pane.session.canGoBack), (.forward, pane.session.canGoForward), (.notRoot, pane.session.url.path != "/"),
            (.files, clipboard.read() != nil), (.newFavorite, pane.session.state != nil && !favorites.contains(pane.session.url)),
            (.undoable, !undoStack.isEmpty),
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
            guard other.session.state != nil, !other.session.isLoading, !other.isRenaming else { return false }
        }
        return state.isSuperset(of: Self.needs[action] ?? [])
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleInspector) { item.state = inspectorButton.state }
        if item.action == #selector(copyToOther) || item.action == #selector(moveToOther) {
            let copying = item.action == #selector(copyToOther)
            item.title = "반대쪽 \(other.session.url.lastPathComponent)으로 \(copying ? "복사 (F5)" : "이동 (F6)")"
            item.toolTip = other.session.url.path
        }
        let favoriteRules: [Selector: (Int) -> Bool] = [
            #selector(openFavorite): { _ in true }, #selector(removeFavorite): { _ in true },
            #selector(moveFavoriteUp): { $0 > 0 }, #selector(moveFavoriteDown): { [favorites] in $0 + 1 < favorites.count },
        ]
        guard let action = item.action, let rule = favoriteRules[action] else { return item.action.map(canPerform) ?? true }
        guard let favorite = tree.clickedFavorite, let index = favorites.firstIndex(of: favorite) else { return false }
        item.representedObject = favorite
        return rule(index)
    }

    private func updateButtons() {
        let state = facts
        for button in buttons {
            button.isEnabled = button.action.map { canPerform($0, state: state) } ?? true
            if button.action == #selector(toggleThumbnails) { button.state = focused.thumbnails ? .on : .off }
        }
    }

    // MARK: Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard busy else { return true }
        alert("파일 작업이 진행 중입니다. 작업을 완료하거나 취소한 뒤 닫으십시오.")
        return false
    }

    func windowDidBecomeKey(_ notification: Notification) {
        tree.updateStorage()
        redrawLists()
        saveWorkspace()
    }

    func windowWillClose(_ notification: Notification) {
        if window?.isKeyWindow == true { saveWorkspace() }
        keyMonitor.map(NSEvent.removeMonitor)
        keyMonitor = nil
        onClose?()
    }

    func alert(_ message: String, details: String? = nil) {
        let alert = NSAlert()
        alert.messageText = message
        if let details {
            let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 520, height: 220))
            text.string = details
            text.isEditable = false
            let scroll = NSScrollView(frame: text.frame)
            scroll.hasVerticalScroller = true
            scroll.documentView = text
            alert.accessoryView = scroll
        }
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}
