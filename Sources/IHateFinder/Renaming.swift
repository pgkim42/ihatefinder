import AppKit
import IHateFinderCore

/// Changing names in place.
extension FilePaneController {
    func beginRename() {
        guard let entry = selection.first, let row = rows.firstIndex(where: { $0.url == entry.url }), let window = view.window else { return }
        if table.selectedRowIndexes.count > 1 { pick(row) }
        takeKeysFromPreview()
        showRow(row)
        view.layoutSubtreeIfNeeded()
        let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NameCell
        guard let field = isGrid ? grid.cell(at: row)?.textField : cell?.textField else { return }
        // The list may show a translated or shortened name.
        field.stringValue = rows[row].name
        field.isEditable = true
        guard window.makeFirstResponder(field), let editor = field.currentEditor() else {
            field.isSelectable = false
            return
        }
        editor.selectedRange = rows[row].renameRange
        updateStatus()
    }

    /// Starts to name something that was just made, and opens its folder for that.
    func name(_ made: URL) {
        let folder = made.deletingLastPathComponent()
        if folder.path != session.url.path || isSearching { navigate(to: folder) }
        reveal(made) { [weak self] in self?.beginRename() }
    }

    /// Return takes the name, Esc leaves it.
    func renameCommand(_ command: Selector, in editor: NSTextView) -> Bool {
        guard let field = editor.delegate as? NSTextField, rows.indices.contains(row(of: field)) else { return false }
        switch command {
        case #selector(cancelOperation(_:)): editor.string = rows[row(of: field)].name
        case #selector(insertNewline(_:)): break
        default: return false
        }
        view.window?.makeFirstResponder(list)
        return true
    }

    func renameEnded(_ field: NSTextField) {
        let (row, name) = (row(of: field), field.stringValue)
        field.isSelectable = false
        guard rows.indices.contains(row) else { return catchUp() }
        let entry = rows[row]
        guard name != entry.name else {
            field.stringValue = isGrid ? grid.shortened(entry.title) : entry.title
            return catchUp()
        }
        // When it does not come to that, the old name has to come back.
        redraws = true
        browser?.rename(entry.url, to: name)
    }
}
