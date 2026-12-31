import AppKit

/// macOS 27 ignores double-clicks on a transparent title bar, so this window answers them itself.
final class BrowserWindow: NSWindow {
    /// What the tab bar sends to close one tab. AppKit would press the red button, which closes all of them here.
    override func performClose(_ sender: Any?) {
        guard let browser = windowController as? BrowserWindowController else { return super.performClose(sender) }
        browser.closeTab(sender)
    }

    override func sendEvent(_ event: NSEvent) {
        guard [.leftMouseDown, .leftMouseUp].contains(event.type), event.clickCount == 2, let titleBar = contentView?.superview,
              titleBar.hitTest(event.locationInWindow) === titleBar, event.locationInWindow.y > contentLayoutRect.maxY else { return super.sendEvent(event) }
        // Older versions act on these clicks too, so they never see them.
        if event.type == .leftMouseDown { titleBarDoubleClicked() }
    }
}

extension NSWindow {
    /// Follows the action chosen in System Settings; anything but minimizing or nothing fills the screen.
    func titleBarDoubleClicked() {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": performMiniaturize(nil)
        case "None": break
        default: zoom(nil)
        }
    }
}

/// Treat the noninteractive parts of the navigation and folder headings as title bars.
final class WindowTitleArea: NSView {
    init(_ row: NSStackView) {
        super.init(frame: .zero)
        pin(row)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        var view: NSView? = hit
        while let candidate = view, candidate !== self {
            if candidate is NSButton || candidate is NSPathControl { return hit }
            view = candidate.superview
        }
        return self
    }

    /// Like a real title bar, takes the click that also brings the window forward. Otherwise a double-click from another app can get lost.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            window?.titleBarDoubleClicked()
        } else {
            window?.performDrag(with: event)
        }
    }
}

extension BrowserWindowController {
    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame: NSRect) -> NSRect {
        window.screen?.visibleFrame ?? defaultFrame
    }

    func statusBar() -> NSView {
        progress.style = .bar
        progress.controlSize = .small
        progress.maxValue = 1
        progress.isHidden = true
        cancelButton.target = self
        cancelButton.isHidden = true
        operationsButton.target = self
        operationsButton.isHidden = true
        footer.lineBreakMode = .byTruncatingTail
        footer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footer.maximumNumberOfLines = 1
        shortcutHint.lineBreakMode = .byTruncatingMiddle
        shortcutHint.widthAnchor.constraint(lessThanOrEqualToConstant: 225).isActive = true
        return Studio.row([footer, progress.size(width: 140), cancelButton, operationsButton, NSView(), shortcutHint, copyAcross, moveAcross], inset: 20)
    }

    func workspaceView(header: NSStackView, panes: NSView) -> NSView {
        let body = NSStackView(views: [panes, inspector])
        body.distribution = .fill
        panes.setContentHuggingPriority(.init(1), for: .horizontal)
        body.orientation = .horizontal
        body.alignment = .top
        body.spacing = 0
        panes.bottomAnchor.constraint(equalTo: body.bottomAnchor).isActive = true
        inspector.bottomAnchor.constraint(equalTo: body.bottomAnchor).isActive = true
        return Studio.column([WindowTitleArea(header).size(height: 52), StudioCanvas(Studio.hairline).size(height: 1), body], spacing: 0)
    }

    // MARK: Sidebar

    /// As wide as it was left in any window, or gone.
    func showSidebar() {
        let settings = shared.settings.current
        if !settings.showsSidebar, window?.firstResponder === tree.outline { window?.makeFirstResponder(focused.list) }
        if outer.splitViewItems.first?.isCollapsed == settings.showsSidebar {
            outer.splitViewItems.first?.isCollapsed = !settings.showsSidebar
            outer.view.layoutSubtreeIfNeeded()
        }
        guard settings.showsSidebar, abs(tree.view.frame.width - settings.sidebarWidth) > 0.5 else { return }
        outer.splitView.setPosition(settings.sidebarWidth, ofDividerAt: 0)
    }

    /// Keeps the width that someone drags the sidebar to.
    @objc func sidebarResized(_ notification: Notification) {
        guard notification.userInfo?["NSSplitViewUserResizeKey"] != nil, outer.splitViewItems.first?.isCollapsed == false else { return }
        shared.settings.change { $0.sidebarWidth = Double(tree.view.frame.width) }
    }

    // MARK: Full screen

    func windowWillEnterFullScreen(_ notification: Notification) { ordinaryFrame = window?.frame }
    func windowDidEnterFullScreen(_ notification: Notification) { onChange?() }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { leftFullScreen() }
    func windowDidExitFullScreen(_ notification: Notification) { leftFullScreen() }

    /// Another tab may have been in front when the window filled the screen.
    private func leftFullScreen() {
        tabs.forEach { $0.ordinaryFrame = nil }
        onChange?()
    }

    // MARK: Inspector

    // Preserve the user's choice while the list needs the space.
    var canShowInspector: Bool {
        guard !dual, let size = window?.contentView?.bounds.size else { return false }
        return size.width >= 1080 && size.height >= 670
    }

    func windowDidResize(_ notification: Notification) {
        updateInspector()
        onChange?()
    }

    func windowDidMove(_ notification: Notification) {
        onChange?()
    }

    @objc func toggleInspector() { shared.settings.change { $0.showsInspector.toggle() } }

    func updateInspector() {
        let visible = shared.settings.current.showsInspector && canShowInspector
        inspectorButton.state = visible ? .on : .off
        inspectorButton.toolTip = canShowInspector ? "미리보기 패널" : "넓은 단일 창에서 미리보기 패널 사용 가능"
        inspectorButton.isEnabled = canShowInspector
        guard inspector.isHidden == visible else { return }
        inspector.isHidden = !visible
        inspector.update(visible ? focused.selection : [], revision: focused.session.revision)
    }

    /// Everything the context menus have, for whoever looks for it here.
    @objc func showActions(_ sender: NSButton) {
        let menu = NSMenu()
        let searching = [Self.item("하위 폴더 검색", #selector(search)), Self.item("내 Mac 검색", #selector(searchMac))]
        let looks = [Self.submenu("보기", Self.viewItems), Self.submenu("정렬 기준", Self.sortItems)]
        Self.fill(menu, [searching] + (focused.selection.isEmpty ? listMenu(onItems: false) : listMenu(onItems: true) + [looks]))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
    }
}
