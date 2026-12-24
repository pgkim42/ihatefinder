import AppKit
import IHateFinderCore

/// The sidebar's tree.
final class SidebarView: NSOutlineView {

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
