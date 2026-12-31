import AppKit
import IHateFinderCore

/// A name being edited in the list or the grid.
struct Renaming {
    enum Ending: Equatable {
        /// Someone went elsewhere, so nobody has looked at the new name yet.
        case open
        case cancelled
        /// Goes on with the name so many steps further.
        case accepted(then: Int)
    }

    let item: Mark
    var url: URL { item.url }
    /// What Tab goes through: the items in the order from when the first of them was edited.
    var order: [URL]
    /// Any name is fine for an item that was just made.
    let isNew: Bool
    var ending = Ending.open
}

/// What someone was at when they asked for something that can take a while.
struct Moment {
    fileprivate let keyboard: ObjectIdentifier?
    fileprivate let place: URL
    fileprivate let choices: Int
}

/// Changing names in place.
extension FilePaneController {
    /// What stands in the way of a new name.
    private enum Doubt {
        case unusable(String)
        case changesType(from: String, to: String)
    }

    func beginRename(isNew: Bool = false, order: [URL] = []) {
        guard let entry = selection.first, let row = rows.firstIndex(where: { $0.url == entry.url }), let window = view.window else { return }
        if table.selectedRowIndexes.count > 1 { pick(row) }
        takeKeysFromPreview()
        showRow(row)
        view.layoutSubtreeIfNeeded()
        let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NameCell
        guard let field = isGrid ? grid.cell(at: row)?.textField : cell?.textField else { return }
        // The list may show a translated or shortened name.
        field.stringValue = rows[row].name
        grid.cell(at: row)?.isNaming = isGrid
        field.isEditable = true
        guard window.makeFirstResponder(field), let editor = field.currentEditor() else {
            field.isSelectable = false
            return
        }
        renaming = Renaming(item: Mark(entry.url), order: order.isEmpty ? rows.map(\.url) : order, isNew: isNew)
        editor.selectedRange = rows[row].renameRange
        updateStatus()
    }

    /// The view that has the keyboard. All fields of a window share one editor, which works for the field.
    private var keyboard: NSResponder? {
        let view = view.window?.firstResponder
        return (view as? NSTextView)?.delegate as? NSResponder ?? view
    }

    var moment: Moment {
        Moment(keyboard: keyboard.map(ObjectIdentifier.init), place: session.destination, choices: choices)
    }

    /// Starts to name something that was just made, and opens its folder for that. Someone who has gone on to something else keeps it:
    /// the folder and the selection chosen since, or the keyboard.
    func name(_ made: URL, since moment: Moment) {
        guard session.destination == moment.place, choices == moment.choices else { return }
        let folder = made.deletingLastPathComponent()
        let isHere = folder.path == session.url.path && !isSearching
        guard keyboard === list || keyboard.map(ObjectIdentifier.init) == moment.keyboard else {
            if isHere { selectAfterReload([made]) }
            return
        }
        view.window?.makeFirstResponder(list)
        if !isHere { navigate(to: folder) }
        selectAndRename(made, isNew: true)
    }

    /// Waits until the item is listed.
    private func selectAndRename(_ url: URL, isNew: Bool = false, order: [URL] = []) {
        reveal(url) { [weak self] in
            guard let self, view.window?.firstResponder === list, chosen.map(\.url.path) == [url.path] else { return }
            beginRename(isNew: isNew, order: order)
        }
    }

    /// Return takes the name, Esc leaves it, and Tab goes on to the next one. A name that cannot be used stays to be put right.
    func renameCommand(_ command: Selector, in editor: NSTextView) -> Bool {
        guard let edit = renaming, let field = editor.delegate as? NSTextField, let entry = rows.first(where: { $0.url == edit.url }) else { return false }
        switch command {
        case #selector(cancelOperation(_:)): renaming?.ending = .cancelled
        case #selector(insertNewline(_:)), #selector(insertTab(_:)), #selector(insertBacktab(_:)):
            switch doubt(editor.string, for: entry, isNew: edit.isNew) {
            case .unusable(let problem)?:
                hint.show(problem, at: field)
                return true
            case let .changesType(old, new)? where browser?.confirm(.changeType(from: old, to: new)) == false: return true
            case .changesType?, nil: break
            }
            renaming?.ending = .accepted(then: command == #selector(insertNewline(_:)) ? 0 : command == #selector(insertTab(_:)) ? 1 : -1)
        default: return false
        }
        view.window?.makeFirstResponder(list)
        return true
    }

    /// Spaces at the ends do not count, except when the name had them before and was left as it is.
    private func isName(_ text: String, of entry: FileEntry) -> Bool {
        [text, text.trimmingCharacters(in: .whitespaces)].contains(entry.name)
    }

    private func doubt(_ name: String, for entry: FileEntry, isNew: Bool) -> Doubt? {
        guard !isName(name, of: entry) else { return nil }
        let name = name.trimmingCharacters(in: .whitespaces)
        if let problem = FileOps.nameProblem(name) { return .unusable(problem) }
        let (old, new) = (entry.name.fileExtension, name.fileExtension)
        return isNew || entry.isDirectory || old.isEmpty || old.lowercased() == new.lowercased() ? nil : .changesType(from: old, to: new)
    }

    func renameEnded(_ field: NSTextField) {
        let (edit, row, name) = (renaming, row(of: field), field.stringValue)
        renaming = nil
        field.isSelectable = false
        hint.close()
        guard rows.indices.contains(row) else { return catchUp() }
        let entry = rows[row]
        grid.cell(at: row)?.isNaming = false
        let ending = edit?.ending ?? .open
        let doubt = ending == .open ? doubt(name, for: entry, isNew: edit?.isNew == true) : nil
        let isSame = isName(name, of: entry)
        if ending != .cancelled, doubt == nil, !isSame {
            // When it does not come to that, the old name has to come back.
            redraws = true
            return rename(entry, to: name, edit)
        }
        // Someone who takes the name as it is puts one together that was stored in pieces.
        if isSame, case .accepted = ending, FileOps.isInPieces(entry.name), let edit { putTogether(edit.item) }
        field.stringValue = isGrid ? grid.shortened(entry.title) : entry.title
        // The click that ended the edit goes on for a while, and may be on something else. Until then the app is in another mode.
        if let doubt {
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated { [weak self] in self?.browser?.whenFree { self?.settle(doubt, entry, name, edit?.item) } }
            }
        }
        catchUp()
        if case .accepted(let step) = ending, let edit { renameNext(edit, step) }
    }

    private func settle(_ doubt: Doubt, _ entry: FileEntry, _ name: String, _ original: Mark?) {
        switch doubt {
        case .unusable(let problem): browser?.alert("‘\(entry.name)’의 이름을 바꾸지 않았습니다.\n\(problem)")
        case let .changesType(old, new):
            guard browser?.confirm(.changeType(from: old, to: new)) == true else { return }
            // The click that ended the edit may have chosen another item.
            browser?.rename(entry.url, to: name, original: original, selects: selectedURLs.map(\.path) == [entry.url.path])
        }
    }

    private func rename(_ entry: FileEntry, to name: String, _ edit: Renaming?) {
        let started = moment
        browser?.rename(entry.url, to: name, original: edit?.item) { [weak self] outcomes in
            guard let self, let edit, case .accepted(let step) = edit.ending, step != 0 else { return }
            // Someone may be busy with another item or in another place by now.
            guard view.window?.firstResponder === list, session.destination == started.place, choices == started.choices,
                  Set(selectedURLs.map(\.path)).isSubset(of: [entry.url.path]) else { return }
            // In search results the next name can be inside the folder that just moved.
            var moves = Moves()
            moves.add(outcomes)
            guard let renamed = moves.place(of: entry.url) else { return }
            let order = edit.order.map { moves.place(of: $0) ?? $0 }
            renameNext(Renaming(item: Mark(renamed), order: order, isNew: false), step)
        }
    }

    /// Looks the same as before, so nobody is asked about it, not even about a lock: a locked name stays as it is.
    /// So does every name while something is copied, which may be about to look for it.
    private func putTogether(_ item: Mark) {
        // Spaces at the ends of the name would go with that, which is something one could see.
        let name = item.url.lastPathComponent
        let isPlain = name.trimmingCharacters(in: .whitespacesAndNewlines) == name
        guard isPlain, browser?.shared.allOperations.isEmpty == true else { return }
        let ops = session.ops
        background({ item.isCurrent ? ops.rename(item.url, to: name, job: FileJob()) { _, _ in .skip } : [] }, then: { [weak self] _ in
            self?.redraws = true
            self?.session.reload()
        })
    }

    private func renameNext(_ edit: Renaming, _ step: Int) {
        // By their paths: the address of a folder can end in a slash or not.
        guard step != 0, let index = edit.order.firstIndex(where: { $0.path == edit.url.path }), edit.order.indices.contains(index + step) else { return }
        selectAndRename(edit.order[index + step], order: edit.order)
    }
}
