import AppKit
import IHateFinderCore
import Quartz

/// Opening this tab's folders in more tabs.
extension BrowserWindowController {
    /// Command-T, and the + button of the tab bar.
    @objc override func newWindowForTab(_ sender: Any?) {
        onNewTab?(workspace(showing: nil))
    }

    /// The folder of the menu, or the folders selected in the list.
    private func folders(_ sender: Any?) -> [URL] {
        let folders = place(of: sender).map { [$0] } ?? focused.selection.filter(\.isDirectory).map(\.url)
        return folders.count <= 10 || confirm(.openTabs(folders.count)) ? folders : []
    }

    @objc func openInNewTab(_ sender: Any?) { folders(sender).forEach { openTab(at: $0, inFront: true) } }

    /// Folders in tabs behind this one, to look at later. Files open as usual.
    @objc func openBehind() { openChosen(behind: true) }

    @objc func openInNewWindow(_ sender: Any?) { folders(sender).forEach { onNewWindow?(workspace(showing: $0)) } }
    @objc func openInOther() { focused.selection.first.map { other.navigate(to: $0.url) } }

    func openTab(at folder: URL, inFront: Bool) { (inFront ? onNewTab : onBackgroundTab)?(workspace(showing: folder)) }

    /// The ninth is the last one, however many there are.
    func selectTab(_ number: Int) {
        guard let tabs = window?.tabGroup?.windows, tabs.count > 1, let tab = number == 9 ? tabs.last : tabs.dropFirst(number - 1).first else { return }
        tab.makeKeyAndOrderFront(nil)
    }

    /// Command-W. Not `performClose`, which presses the red button and so would close every tab.
    @objc func closeTab(_ sender: Any?) {
        // Quick Look in front of the tab has the keyboard, so it goes first.
        if QLPreviewPanel.sharedPreviewPanelExists(), let preview = QLPreviewPanel.shared(), preview.isKeyWindow { return preview.orderOut(nil) }
        guard let window, window.attachedSheet == nil, windowShouldClose(window) else { return }
        closeTabs([self])
    }

    /// All the tabs of this window, from the left.
    var tabs: [BrowserWindowController] {
        (window?.tabGroup?.windows ?? [window].compactMap { $0 }).compactMap { $0.windowController as? BrowserWindowController }
    }

    /// The red button and Command-Shift-W: closes the window with all its tabs, or none of them while one is at work or asking something.
    @objc func closeWindow(_ sender: Any?) {
        let tabs = tabs
        if let tab = tabs.first(where: { $0.busy || $0.window?.attachedSheet != nil }) {
            tab.showWindow(nil)
            return tab.closeTab(sender)
        }
        closeTabs(tabs)
    }

    private func closeTabs(_ tabs: [BrowserWindowController]) {
        onClosingTabs?(tabs.count)
        tabs.forEach { $0.window?.close() }
    }

    /// This tab as a starting point: the focused pane comes first, at `folder` when one is given.
    func workspace(showing folder: URL?) -> Workspace {
        var next = workspace
        if focused === right { swap(&next.left, &next.right) }
        if let folder { next.left.path = folder.path }
        return next
    }
}

/// Every window and tab of the app: opening, remembering and restoring them.
extension AppDelegate {
    @objc func newWindow(_ sender: Any?) {
        let home = PaneState(path: FileManager.default.homeDirectoryForCurrentUser.path)
        let behind = active
        openWindow(behind?.workspace(showing: nil) ?? Workspace(left: home, right: home, dual: false), over: behind)
    }

    @discardableResult
    func openWindow(_ workspace: Workspace, over behind: BrowserWindowController?) -> BrowserWindowController {
        let browser = makeBrowser(workspace)
        if let behind = behind?.window, let window = browser.window, !behind.styleMask.contains(.fullScreen) {
            window.setFrame(behind.frame, display: false)
            window.setFrameTopLeftPoint(NSPoint(x: behind.frame.minX + 24, y: behind.frame.maxY - 24))
        }
        // The system setting "prefer tabs" must not turn a window someone asked for into a tab.
        browser.window?.tabbingMode = .disallowed
        browser.showWindow(nil)
        browser.window?.tabbingMode = .automatic
        return browser
    }

    /// The tab closed last comes back, in the window in front.
    @objc func reopenTab(_ sender: Any?) {
        guard let last = closed.popLast() else { return NSSound.beep() }
        if let active { addTab(last, to: active).showWindow(nil) } else { openWindow(last, over: nil) }
    }

    private func makeBrowser(_ workspace: Workspace, builds: Bool = true) -> BrowserWindowController {
        let browser = BrowserWindowController(clipboard: clipboard, store: store, ops: ops, workspace: workspace, shared: shared, builds: builds)
        browser.onClosingTabs = { [weak self] count in
            guard let self, browsers.count == count else { return }
            save()
        }
        browser.onChange = { [weak self] in self?.saveSoon() }
        browser.onClose = { [weak self, weak browser] in
            guard let self, let browser else { return }
            browsers.removeAll { $0 === browser }
            closed = (closed + [browser.workspace]).suffix(20)
            saveSoon()
        }
        browser.onNewTab = { [weak self, weak browser] workspace in
            guard let self, let browser else { return }
            addTab(workspace, to: browser).showWindow(nil)
        }
        browser.onBackgroundTab = { [weak self, weak browser] workspace in
            guard let self, let browser else { return }
            addTab(workspace, to: browser)
        }
        browser.onNewWindow = { [weak self, weak browser] workspace in self?.openWindow(workspace, over: browser) }
        browsers.append(browser)
        return browser
    }

    /// After the last tab, or next to the one of `browser`.
    @discardableResult
    func addTab(_ workspace: Workspace, to browser: BrowserWindowController, isNext: Bool = false) -> BrowserWindowController {
        let tab = makeBrowser(workspace)
        let neighbor = isNext ? browser.window : browser.window?.tabGroup?.windows.last ?? browser.window
        if let neighbor, let window = tab.window { neighbor.addTabbedWindow(window, ordered: .above) }
        return tab
    }

    // MARK: Remembering

    /// Front window first.
    var windowStates: [WindowState] {
        let order = NSApp.orderedWindows
        var seen = Set<ObjectIdentifier>()
        let states = browsers.compactMap { browser -> (depth: Int, state: WindowState)? in
            guard let window = browser.window else { return nil }
            let windows = window.tabGroup?.windows ?? [window]
            let tabs = windows.compactMap { window in browsers.first { $0.window === window } }
            guard let first = tabs.first, seen.insert(ObjectIdentifier(first)).inserted else { return nil }
            let front = window.tabGroup?.selectedWindow ?? window
            let selected = tabs.firstIndex { $0.window === front } ?? 0
            let ordinary = tabs.lazy.compactMap(\.ordinaryFrame).first
            let isFull = ordinary != nil || front.styleMask.contains(.fullScreen)
            let state = WindowState(frame: isFull ? ordinary : front.frame, tabs: tabs.map(\.workspace), selected: selected, fullScreen: isFull)
            return (order.firstIndex(of: front) ?? order.count, state)
        }
        return states.sorted { $0.depth < $1.depth }.map(\.state)
    }

    private func saveSoon() {
        guard !savePending else { return }
        savePending = true
        DispatchQueue.main.async { [weak self] in self?.save() }
    }

    /// Closing the last window saves it before removing its tabs; afterward there is nothing new to write.
    func save() {
        savePending = false
        let states = windowStates
        guard !states.isEmpty, states != saved else { return }
        store.windows = states
        saved = states
    }

    /// Opens every remembered window, back to front, or one at home.
    func restoreWindows() {
        let states = store.windows
        guard !states.isEmpty else { return newWindow(nil) }
        states.reversed().forEach(restore)
    }

    /// Only the tab in front is filled. The others read their folders when someone turns to them.
    private func restore(_ state: WindowState) {
        let tabs = state.tabs.enumerated().map { makeBrowser($1, builds: $0 == state.selected) }
        guard let window = tabs[state.selected].window else { return }
        if let frame = state.frame, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) { window.setFrame(frame, display: false) }
        // The system setting "prefer tabs" must not merge windows that were apart.
        window.tabbingMode = .disallowed
        tabs[state.selected].showWindow(nil)
        window.tabbingMode = .automatic
        let (before, after) = (tabs[..<state.selected].compactMap(\.window), tabs[(state.selected + 1)...].compactMap(\.window))
        for (left, right) in zip(before.reversed(), [window] + before.reversed()) { right.addTabbedWindow(left, ordered: .below) }
        for (left, right) in zip([window] + after, after) { left.addTabbedWindow(right, ordered: .above) }
        window.makeKeyAndOrderFront(nil)
        if state.fullScreen { window.toggleFullScreen(nil) }
    }
}
