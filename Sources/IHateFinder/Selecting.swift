import AppKit
import IHateFinderCore

/// An item and the row it was last seen in. Rows move when a folder changes, so the item decides.
struct Spot {
    let url: URL
    let row: Int
}

/// The list or the grid, as far as the mouse is concerned.
@MainActor
protocol FileListView: NSView {
    /// The row under the pointer; nil on empty space.
    func row(under event: NSEvent) -> Int?
    /// Whether a drag from here draws a selection instead of taking the file along.
    func isBlank(_ event: NSEvent) -> Bool
    /// Lets AppKit follow a press on a file. True when it became a drag.
    func follow(_ event: NSEvent) -> Bool
    /// Selects what the pointer passes until the button is up.
    func lasso(_ event: NSEvent)
}

/// Choosing items, the same in the list and the grid. The table keeps the selection for both.
extension FilePaneController {
    private func spot(_ row: Int) -> Spot? { rows.indices.contains(row) ? Spot(url: rows[row].url, row: row) : nil }

    private func row(of spot: Spot?) -> Int? {
        guard let spot else { return nil }
        if rows.indices.contains(spot.row), rows[spot.row].url == spot.url { return spot.row }
        return rows.firstIndex { $0.url == spot.url }
    }

    /// Ranges and items temporarily hidden by a filter follow renames, but not replacements at a vanished name.
    func followSelection(_ moves: Moves) {
        func moved(_ spot: Spot) -> Spot { Spot(url: moves.place(of: spot.url) ?? spot.url, row: spot.row) }
        (anchor, lead) = (anchor.map(moved), lead.map(moved))
        guard !selectedBeforeFilter.isEmpty else { return }
        let kept = Set(selectedBeforeFilter.map { moves.place(of: $0) ?? $0 })
        selectedBeforeFilter = Set(session.entries.lazy.map(\.url).filter(kept.contains))
    }

    func discardMissingSpots() {
        func present(_ spot: Spot) -> Bool {
            if lens.filterQuery != nil, selectedBeforeFilter.contains(spot.url) { return true }
            return table.numberOfSelectedRows > 0 && row(of: spot) != nil
        }
        if let anchor, !present(anchor) { self.anchor = nil }
        if let lead, !present(lead) { self.lead = nil }
    }

    /// Selects a row, or everything from where the last choice began to it. `adding` keeps what is selected besides.
    func pick(_ row: Int, extending: Bool = false, adding: Bool = false) {
        guard rows.indices.contains(row) else { return }
        let start = extending ? self.row(of: anchor) ?? table.selectedRowIndexes.first ?? row : row
        (anchor, lead) = (spot(start), spot(row))
        table.selectRowIndexes(IndexSet(integersIn: min(start, row)...max(start, row)), byExtendingSelection: adding)
        showRow(row)
    }

    func toggle(_ row: Int) {
        (anchor, lead) = (spot(row), spot(row))
        table.selectRowIndexes(table.selectedRowIndexes.symmetricDifference([row]), byExtendingSelection: false)
    }

    /// Everything in the rectangle someone draws, besides what was selected before when a key says so.
    func pick(_ picked: IndexSet, besides kept: IndexSet, from start: Int?) {
        (anchor, lead) = (start.flatMap(spot), start.flatMap(spot))
        let next = picked.union(kept)
        if next != table.selectedRowIndexes { table.selectRowIndexes(next, byExtendingSelection: false) }
    }

    func invertSelection() {
        (anchor, lead) = (nil, nil)
        table.selectRowIndexes(IndexSet(rows.indices).subtracting(table.selectedRowIndexes), byExtendingSelection: false)
    }

    // MARK: Mouse

    /// Shift picks a range, Command or Control one more, a double click opens.
    func press(_ event: NSEvent, in view: some FileListView) {
        typing = TypeSelection()
        let flags = event.modifierFlags.intersection([.command, .control, .shift, .option])
        let adds = !flags.isDisjoint(with: [.command, .control])
        view.window?.makeFirstResponder(view)
        if browser?.focused !== self { browser?.focus(self) }
        // What was pressed stays under the pointer until the button is up or the drag begins.
        isPressed = true
        defer {
            isPressed = false
            catchUp()
        }
        guard let row = view.row(under: event) else {
            if !adds, !flags.contains(.shift) { table.deselectAll(nil) }
            return view.lasso(event)
        }
        guard event.clickCount != 2 else { return doubleClick(row, behind: adds, flags: flags) }
        let wasSelected = table.selectedRowIndexes.contains(row)
        // On a selected item this may be the start of dragging them all, and the key may say to copy or to move them. A click takes effect at its end.
        if wasSelected, drags(event, in: view) { return }
        if !wasSelected, view.isBlank(event) { return view.lasso(event) }
        choose(row, flags)
        if !wasSelected { _ = drags(event, in: view) }
    }

    /// Follows the mouse and says whether it has dragged the selection. AppKit sees no keys, so at the end of a click it would keep only one item.
    private func drags(_ event: NSEvent, in view: some FileListView) -> Bool {
        let chosen = table.selectedRowIndexes
        if view.follow(event) { return true }
        if table.selectedRowIndexes != chosen { table.selectRowIndexes(chosen, byExtendingSelection: false) }
        return false
    }

    func choose(_ row: Int, _ flags: NSEvent.ModifierFlags) {
        let adds = !flags.isDisjoint(with: [.command, .control])
        if flags.contains(.shift) { pick(row, extending: true, adding: adds) } else if adds { toggle(row) } else { pick(row) }
    }

    private func doubleClick(_ row: Int, behind: Bool, flags: NSEvent.ModifierFlags) {
        if behind {
            pick(row)
            browser?.openBehind()
        } else if flags.isEmpty {
            browser?.openSelection()
        }
    }

    // MARK: Keys

    /// Keys that mean the same in the list and the grid. Tab goes to the other pane or else to the sidebar, Space previews,
    /// Esc steps back, letters find a name.
    func handleListKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .shift, .option])
        let isTyping = typing.isTyping(at: event.timestamp)
        if modifiers.isSubset(of: .shift), let row = destination(of: event.keyCode) {
            typing = TypeSelection()
            pick(row, extending: modifiers == .shift)
            return true
        }
        switch event.keyCode {
        case 48 where modifiers.isSubset(of: .shift):
            return browser?.dual == true ? view.window?.makeFirstResponder(browser?.other.list) ?? false : browser?.focusSidebar() ?? false
        case 49 where modifiers.isEmpty && !isTyping:
            if !event.isARepeat { toggleQuickLook() }
            return true
        case 53:
            // What was cut may be for the place that someone does not wait for any more.
            let isWaiting = way.isLooking
            callOff()
            return clearLens() || isWaiting || browser?.clipboard.cancelCut() == true
        default: return find(event, modifiers)
        }
    }

    /// Goes to the next name that starts with what is typed. Letters with other keys held down are commands, and unknown ones only beep.
    private func find(_ event: NSEvent, _ modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let text = event.characters, text.isTyped else { return false }
        let (titles, start) = (rows.map(\.title), table.selectedRowIndexes.first)
        guard modifiers.isSubset(of: .shift), let row = typing.type(text, at: event.timestamp, in: titles, from: start) else {
            NSSound.beep()
            return true
        }
        pick(row)
        return true
    }

    /// The row an arrow or paging key leads to; nil for other keys.
    private func destination(of key: UInt16) -> Int? {
        guard !rows.isEmpty, let move = Self.moves[key], isGrid || move.across == 0 || isPreviewing else { return nil }
        let (line, last) = (isGrid ? grid.itemsPerLine : 1, rows.count - 1)
        guard let current = row(of: lead) ?? (move.isForward ? table.selectedRowIndexes.last : table.selectedRowIndexes.first) else {
            return move.lines == .max ? last : 0
        }
        guard move.across == 0 else { return min(max(current + move.across, 0), last) }
        switch move.lines {
        case .max: return last
        case .min: return 0
        case Self.page, -Self.page: return min(max(current + move.lines.signum() * line * linesPerPage, 0), last)
        default:
            let next = current + move.lines * line
            // The last line of the grid may be shorter than the one above.
            if next > last { return isGrid && current / line == last / line ? current : last }
            return next < 0 ? current : next
        }
    }

    private struct Move {
        var lines = 0
        var across = 0
        var isForward: Bool { lines > 0 || across > 0 }
    }

    private static let page = 1_000
    /// Arrows, Page Up and Down, Home and End.
    private static let moves: [UInt16: Move] = [
        126: Move(lines: -1), 125: Move(lines: 1), 123: Move(across: -1), 124: Move(across: 1),
        116: Move(lines: -page), 121: Move(lines: page), 115: Move(lines: .min), 119: Move(lines: .max),
    ]

    private var linesPerPage: Int {
        let height = isGrid ? grid.lineHeight : table.rowHeight
        return max(1, Int(listScroll.documentVisibleRect.height / max(1, height)) - 1)
    }
}
