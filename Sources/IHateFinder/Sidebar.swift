import AppKit
import IHateFinderCore

/// The sidebar's tree. Return opens the selected folder, letters find one, and Tab or Esc gives the keyboard back to the files.
final class SidebarView: NSOutlineView {
    var onOpen: (() -> Void)?
    /// Whether a drag over it has to be looked at again.
    var hasNews: (() -> Bool)?
    private var typing = TypeSelection()

    override func becomeFirstResponder() -> Bool {
        redrawSelection()
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        redrawSelection()
        return super.resignFirstResponder()
    }

    override func draggingUpdated(_ info: any NSDraggingInfo) -> NSDragOperation {
        hasNews?() == true ? super.draggingEntered(info) : super.draggingUpdated(info)
    }

    override func keyDown(with event: NSEvent) {
        let isPlain = event.modifierFlags.isDisjoint(with: [.command, .control, .option])
        switch event.keyCode {
        case 36 where isPlain, 76 where isPlain: onOpen?()
        case 48 where isPlain, 53: window?.makeFirstResponder((window?.windowController as? BrowserWindowController)?.focused.list)
        default: if !isPlain || !find(event) { super.keyDown(with: event) }
        }
    }

    private func find(_ event: NSEvent) -> Bool {
        guard let text = event.characters, text.isTyped else { return false }
        let titles = (0..<numberOfRows).map { row in (item(atRow: row) as? TreeNode).flatMap { $0.url == nil ? nil : $0.title } ?? "" }
        guard let row = typing.type(text, at: event.timestamp, in: titles, from: selectedRow >= 0 ? selectedRow : nil) else { return true }
        selectRowIndexes([row], byExtendingSelection: false)
        scrollRowToVisible(row)
        return true
    }
}

extension String {
    /// Letters and signs, and not what arrows and other keys send.
    var isTyped: Bool {
        unicodeScalars.first.map { $0.properties.generalCategory != .control && !(0xF700...0xF8FF).contains($0.value) } ?? false
    }
}

/// The selection looks different while the keyboard is elsewhere.
extension NSView {
    /// Whether keys go to this view or to a field in it. A preview in front does not count: it hands them on.
    var hasKeyboard: Bool {
        guard let window, window.isKeyWindow || window.isMainWindow, let focus = window.firstResponder as? NSView else { return false }
        return focus.isDescendant(of: self)
    }

    @objc func redrawSelection() {
        (self as? NSTableView)?.enumerateAvailableRowViews { row, _ in row.needsDisplay = true }
    }
}

/// What is free on the disk of a folder. Read off the main thread.
struct DiskSpace: Sendable {
    let name: String
    let total: Int64
    let free: Int64

    init?(of folder: URL) {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        let values = try? URL(fileURLWithPath: folder.path).resourceValues(forKeys: keys)
        guard let total = values?.volumeTotalCapacity, let free = values?.volumeAvailableCapacity, total > 0 else { return nil }
        (self.name, self.total) = (values?.volumeName ?? folder.path, Int64(total))
        // The system makes room by dropping caches, which is what people see everywhere else.
        self.free = max(Int64(free), values?.volumeAvailableCapacityForImportantUsage ?? 0)
    }
}
