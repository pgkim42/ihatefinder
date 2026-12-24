import AppKit
import IHateFinderCore

/// The folders that lead to the one on screen. Each takes drops, and its menu goes on to the folders inside it.
final class PathBar: NSPathControl, NSMenuDelegate {
    weak var pane: FilePaneController?
    private var menuFolder: URL?

    func folder(under event: NSEvent) -> URL? { folder(at: convert(event.locationInWindow, from: nil)) }

    private func folder(at point: NSPoint) -> URL? {
        (cell as? NSPathCell)?.pathComponentCell(at: point, withFrame: bounds, in: self)?.url?.standardizedFileURL
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Beside the folders a click begins a new path, as in Explorer. That part is a title bar as well: it moves the window and fills the screen.
    override func mouseDown(with event: NSEvent) {
        guard folder(under: event) == nil, let pane, let window else { return super.mouseDown(with: event) }
        if event.clickCount == 2 {
            // The first click has begun a path.
            window.makeFirstResponder(pane.list)
            return window.titleBarDoubleClicked()
        }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            let (start, now) = (event.locationInWindow, next.locationInWindow)
            if hypot(now.x - start.x, now.y - start.y) > 3 { return window.performDrag(with: event) }
        }
        pane.browser?.focus(pane)
        pane.focusPath()
    }

    // MARK: Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let folder = folder(under: event) ?? pane?.session.url, let browser = pane?.browser else { return nil }
        menuFolder = folder
        let menu = NSMenu()
        BrowserWindowController.fill(menu, browser.sidebarMenu(folder, .folder))
        menu.addItem(.separator())
        let loading = menu.addItem(withTitle: "하위 폴더를 읽는 중…", action: nil, keyEquivalent: "")
        let hidden = pane?.session.includeHidden == true
        // The menu opens at once, whatever the disk is doing.
        background({ try FolderTreeController.subfolders(folder, includeHidden: hidden).map(\.url) }, then: { [weak menu] result in
            guard let menu else { return }
            menu.removeItem(loading)
            let folders = (try? result.get()) ?? []
            for url in folders.prefix(60) { menu.addItem(Self.folderItem(url)) }
            if folders.isEmpty { menu.addItem(withTitle: "하위 폴더 없음", action: nil, keyEquivalent: "") }
        })
        return menu
    }

    private static func folderItem(_ url: URL) -> NSMenuItem {
        let item = BrowserWindowController.item(url.lastPathComponent, #selector(BrowserWindowController.openPlace(_:)), url)
        item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        return item
    }

    // MARK: Drops

    private func plan(_ info: NSDraggingInfo) -> (folder: URL, operation: NSDragOperation)? {
        guard let pane, let folder = folder(at: convert(info.draggingLocation, from: nil)) else { return nil }
        let operation = pane.drag.operation(info, onto: folder, ops: pane.session.ops)
        return operation.isEmpty ? nil : (folder, operation)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { plan(sender)?.operation ?? [] }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { plan(sender)?.operation ?? [] }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { plan(sender) != nil }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let pane, let plan = plan(sender) else { return false }
        pane.browser?.transfer(pane.drag.files(sender), to: plan.folder, move: plan.operation == .move)
        return true
    }
}
