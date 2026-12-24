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
    @objc func openInNewTab(_ sender: Any?) {
        let folders = place(of: sender).map { [$0] } ?? focused.selection.filter(\.isDirectory).map(\.url)
        guard folders.count <= 10 || confirm(.openTabs(folders.count)) else { return }
        folders.forEach { onNewTab?(workspace(showing: $0)) }
    }

    /// Command-W. Not `performClose`, which presses the red button and so would close every tab.
    @objc func closeTab(_ sender: Any?) {
        // Quick Look in front of the tab has the keyboard, so it goes first.
        if QLPreviewPanel.sharedPreviewPanelExists(), let preview = QLPreviewPanel.shared(), preview.isKeyWindow { return preview.orderOut(nil) }
        guard let window, window.attachedSheet == nil, windowShouldClose(window) else { return }
        window.close()
    }

    /// The red button and Command-Shift-W: closes the window with all its tabs, or none of them while one is at work or asking something.
    @objc func closeWindow(_ sender: Any?) {
        let windows = window?.tabGroup?.windows ?? [window].compactMap { $0 }
        for case let tab as BrowserWindowController in windows.map(\.windowController) where tab.busy || tab.window?.attachedSheet != nil {
            tab.showWindow(nil)
            return tab.closeTab(sender)
        }
        windows.forEach { $0.close() }
    }

    /// This tab as a starting point: the focused pane comes first, at `folder` when one is given.
    private func workspace(showing folder: URL?) -> Workspace {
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
        let browser = makeBrowser(behind?.workspace ?? Workspace(left: home, right: home, dual: false))
        if let behind = behind?.window, let window = browser.window {
            window.setFrame(behind.frame, display: false)
            window.setFrameTopLeftPoint(NSPoint(x: behind.frame.minX + 24, y: behind.frame.maxY - 24))
        }
        browser.showWindow(nil)
    }

    private func makeBrowser(_ workspace: Workspace) -> BrowserWindowController {
        let browser = BrowserWindowController(clipboard: clipboard, store: store, ops: ops, workspace: workspace, shared: shared)
        browser.onChange = { [weak self] in self?.saveSoon() }
        browser.onClose = { [weak self, weak browser] in
            guard let self else { return }
            browsers.removeAll { $0 === browser }
            saveSoon()
        }
        browser.onNewTab = { [weak self, weak browser] workspace in
            guard let self, let browser else { return }
            addTab(workspace, to: browser).showWindow(nil)
        }
        browsers.append(browser)
        return browser
    }

    @discardableResult
    private func addTab(_ workspace: Workspace, to browser: BrowserWindowController) -> BrowserWindowController {
        let tab = makeBrowser(workspace)
        if let last = browser.window?.tabGroup?.windows.last ?? browser.window, let window = tab.window { last.addTabbedWindow(window, ordered: .above) }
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
            return (order.firstIndex(of: front) ?? order.count, WindowState(frame: front.frame, tabs: tabs.map(\.workspace), selected: selected))
        }
        return states.sorted { $0.depth < $1.depth }.map(\.state)
    }

    private func saveSoon() {
        guard !savePending else { return }
        savePending = true
        DispatchQueue.main.async { [weak self] in self?.save() }
    }

    /// Closing the last window ends the app and leaves nothing to write, so the next launch shows that window again.
    /// Its tabs close in one turn of the run loop, before a pending save, so it comes back with all of them.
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
        for state in states.reversed() {
            let tabs = state.tabs.map(makeBrowser)
            guard let first = tabs.first, let window = first.window else { continue }
            if let frame = state.frame, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) { window.setFrame(frame, display: false) }
            // The system setting "prefer tabs" must not merge windows that were apart.
            window.tabbingMode = .disallowed
            first.showWindow(nil)
            window.tabbingMode = .automatic
            for (previous, next) in zip(tabs, tabs.dropFirst()) {
                if let after = previous.window, let window = next.window { after.addTabbedWindow(window, ordered: .above) }
            }
            tabs[state.selected].showWindow(nil)
        }
    }
}
