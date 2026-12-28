import AppKit
import IHateFinderCore

/// The mouse beyond clicking and dragging: extra buttons, swipes, the wheel with a key held down, and the menus of 뒤로 and 앞으로.
extension BrowserWindowController {
    /// Buttons 4 and 5 go back and forward, and the wheel opens a folder in a tab behind this one.
    func handleExtraButton(_ event: NSEvent) -> Bool {
        guard event.window === window, let hit = window?.contentView?.superview?.hitTest(event.locationInWindow) else { return false }
        let pane = pane(at: hit)
        switch event.buttonNumber {
        case 2:
            if let link = link(under: event, hit, pane) { return openLink(link) }
            guard let folder = folder(under: event, hit, pane) else { return false }
            openTab(at: folder, inFront: false)
        case 3, 4:
            pane.map(giveKeyboard)
            go(back: event.buttonNumber == 3)
        default: return false
        }
        return true
    }

    private func pane(at hit: NSView) -> FilePaneController? {
        [left, right].first { $0.isViewLoaded && hit.isDescendant(of: $0.view) || hit === $0.pathControl }
    }

    /// Going back or forward in the other pane takes the keyboard there. The next key would act on one pane and seem to be about the other.
    func giveKeyboard(to pane: FilePaneController) {
        if pane !== focused { window?.makeFirstResponder(pane.list) }
    }

    private func folder(under event: NSEvent, _ hit: NSView, _ pane: FilePaneController?) -> URL? {
        if hit.isDescendant(of: tree.outline) { return tree.folder(under: event) }
        guard let pane else { return nil }
        if hit === pane.pathControl { return pane.pathControl.folder(under: event) }
        return entry(under: event, hit, pane).flatMap { $0.isDirectory ? $0.url : nil }
    }

    private func entry(under event: NSEvent, _ hit: NSView, _ pane: FilePaneController) -> FileEntry? {
        let row = pane.isGrid ? pane.grid.row(under: event) : pane.table.row(under: event)
        guard hit.isDescendant(of: pane.list), let row, pane.rows.indices.contains(row) else { return nil }
        return pane.rows[row]
    }

    private func link(under event: NSEvent, _ hit: NSView, _ pane: FilePaneController?) -> FileEntry? {
        pane.flatMap { entry(under: event, hit, $0) }.flatMap { $0.isLink ? $0 : nil }
    }

    /// Opens the folder a link leads to, once that is known.
    private func openLink(_ link: FileEntry) -> Bool {
        background({ link.followed }, then: { [weak self] result in
            if case .success(let target) = result, target.isDirectory { self?.openTab(at: target.url, inFront: false) }
        })
        return true
    }

    /// A three-finger swipe, where the system gives those to apps.
    override func swipe(with event: NSEvent) {
        guard event.deltaX != 0 else { return }
        if let hit = window?.contentView?.superview?.hitTest(event.locationInWindow) { pane(at: hit).map(giveKeyboard) }
        go(back: event.deltaX > 0)
    }

    func go(back: Bool) {
        let action = back ? #selector(goBack) : #selector(goForward)
        if canPerform(action) { NSApp.sendAction(action, to: self, from: nil) }
    }

    /// The places the button leads to, nearest first.
    func fillHistory(_ menu: NSMenu, back: Bool) {
        let session = focused.session
        menu.removeAllItems()
        for (index, url) in (back ? session.placesBehind : session.placesAhead).prefix(20).enumerated() {
            let item = Self.item(session.ops.name(of: url), back ? #selector(goBackTo(_:)) : #selector(goForwardTo(_:)))
            item.tag = session.historyIndex + (back ? -1 : 1) * (index + 1)
            (item.representedObject, item.toolTip, item.target) = (url, url.path, self)
            menu.addItem(item)
        }
    }

    @objc func goBackTo(_ sender: NSMenuItem) { visit(sender) }
    @objc func goForwardTo(_ sender: NSMenuItem) { visit(sender) }

    private func visit(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        focused.session.goToVisit(at: sender.tag, matching: url.path)
    }
}

/// How large the pictures are. The list is the smallest step.
extension FilePaneController {
    /// Turning the wheel with Control or Command changes the size, as in Explorer.
    func zoom(_ event: NSEvent) -> Bool {
        guard !event.modifierFlags.isDisjoint(with: [.control, .command]) else { return false }
        guard event.momentumPhase.isEmpty else { return true }
        if event.phase == .began { zoomed = 0 }
        // One notch of a wheel, or a short way on a trackpad.
        zoomed += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 30 : event.scrollingDeltaY
        guard abs(zoomed) >= 1 else { return true }
        zoom(by: zoomed > 0 ? 1 : -1)
        zoomed = 0
        return true
    }

    func magnify(_ event: NSEvent) {
        zoomed += event.magnification * 4
        guard abs(zoomed) >= 1 else { return }
        zoom(by: zoomed > 0 ? 1 : -1)
        zoomed = 0
    }

    func zoom(by step: Int) {
        let sizes = Preferences.pictureSizes
        guard isGrid else {
            if step > 0 { show(pictureSize: sizes[0]) }
            return
        }
        let current = sizes.lastIndex { $0 <= settings.current.pictureSize } ?? 0
        guard current + step >= 0 else { return setGrid(false) }
        show(pictureSize: sizes[min(sizes.count - 1, current + step)])
    }

    /// Shows pictures of this size, in every window that shows pictures.
    func show(pictureSize size: Double) {
        let selected = table.selectedRowIndexes.first
        settings.change { $0.pictureSize = size }
        grid.show(pictureSize: size)
        setGrid(true)
        view.layoutSubtreeIfNeeded()
        selected.map(showRow)
        browser?.updateButtons()
        browser?.onChange?()
    }
}

/// The scrolling area of a list. Two fingers to the side go back and forward, as in a browser, where there is nothing to scroll that way.
final class SwipeScrollView: NSScrollView {
    weak var pane: FilePaneController?

    override func scrollWheel(with event: NSEvent) {
        let isSideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        let fits = (documentView?.frame.width ?? 0) <= contentSize.width + 1
        guard event.phase == .began, isSideways, fits, NSEvent.isSwipeTrackingFromScrollEventsEnabled, let pane, let browser = pane.browser else {
            return super.scrollWheel(with: event)
        }
        let (canGoBack, canGoForward) = (pane.session.canGoBack, pane.session.canGoForward)
        event.trackSwipeEvent(options: .lockDirection, dampenAmountThresholdMin: canGoForward ? -1 : 0, max: canGoBack ? 1 : 0) { amount, phase, _, _ in
            guard phase == .ended, amount != 0 else { return }
            MainActor.assumeIsolated {
                browser.giveKeyboard(to: pane)
                browser.go(back: amount > 0)
            }
        }
    }
}
