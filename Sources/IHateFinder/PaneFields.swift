import AppKit
import IHateFinderCore

/// The pane's text fields: address completion, filter and search typing, and renaming in the list.
extension FilePaneController {
    func updateCompletions() {
        completionTicket += 1
        let (ticket, text, base, hidden) = (completionTicket, pathField.stringValue, session.url, session.includeHidden)
        setCandidates([])
        guard !text.isEmpty else { return }
        background({ try folderCompletions(text, base: base, includeHidden: hidden) }, then: { [weak self] result in
            guard let self, ticket == self.completionTicket else { return }
            self.setCandidates((try? result.get()) ?? [])
        })
    }

    func dismissCompletions() {
        completionTicket += 1
        setCandidates([])
    }

    func setCandidates(_ urls: [URL]) {
        candidates = urls
        completions.reloadData()
        completionScroll.isHidden = urls.isEmpty
        completionHeight.constant = CGFloat(min(5, urls.count)) * 24
        completionHeight.isActive = true
        if !urls.isEmpty {
            view.layoutSubtreeIfNeeded()
            completions.sizeToFit()
        }
    }

    func acceptCompletion() -> Bool {
        let row = max(0, completions.selectedRow)
        guard candidates.indices.contains(row) else { return false }
        pathField.stringValue = candidates[row].path + "/"
        pathField.currentEditor()?.selectedRange = NSRange(location: pathField.stringValue.utf16.count, length: 0)
        dismissCompletions()
        return true
    }

    @objc func commitCompletion() {
        if acceptCompletion() { commitPath() }
    }

    // MARK: Text fields

    func controlTextDidBeginEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, table.row(for: field) < 0 else { return }
        browser?.focus(self)
        if field === pathField { field.currentEditor()?.selectAll(nil) }
    }

    func controlTextDidChange(_ notification: Notification) {
        switch notification.object as? NSTextField {
        case filterField?:
            setLens(.filter(filterField.stringValue))
            showRows(selecting: Set(selectedURLs), scroll: .keep)
        case searchField?: runSearch(searchField.stringValue, restoring: nil)
        case pathField?: updateCompletions()
        default: break
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch (control, command) {
        case (filterField, #selector(cancelOperation(_:))), (searchField, #selector(cancelOperation(_:))): return clearLens()
        case (filterField, #selector(insertNewline(_:))), (searchField, #selector(insertNewline(_:))):
            return view.window?.makeFirstResponder(table) ?? false
        case (pathField, #selector(moveDown(_:))), (pathField, #selector(moveUp(_:))):
            guard !candidates.isEmpty else { updateCompletions(); return true }
            let row = max(0, min(candidates.count - 1, completions.selectedRow + (command == #selector(moveDown(_:)) ? 1 : -1)))
            completions.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            completions.scrollRowToVisible(row)
        case (pathField, #selector(insertTab(_:))):
            if !acceptCompletion() { updateCompletions() }
        case (pathField, #selector(insertNewline(_:))):
            if completions.selectedRow >= 0 { _ = acceptCompletion() }
            commitPath()
        case (pathField, #selector(cancelOperation(_:))) where !candidates.isEmpty:
            dismissCompletions()
        case (pathField, #selector(cancelOperation(_:))):
            pathField.stringValue = session.url.path
            view.window?.makeFirstResponder(table)
        default: return false
        }
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === pathField {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pathField.currentEditor() == nil else { return }
                self.pathField.isHidden = true
                self.dismissCompletions()
            }
        }
        let row = table.row(for: field)
        guard row >= 0 else { return }
        field.isSelectable = false
        DispatchQueue.main.async { [weak self] in self?.sessionChanged() }
        guard rows.indices.contains(row) else { return }
        let cancelled = notification.userInfo?["NSTextMovement"] as? Int == NSTextMovement.cancel.rawValue
        guard !cancelled, field.stringValue != rows[row].name else {
            field.stringValue = rows[row].name
            return
        }
        browser?.rename(rows[row].url, to: field.stringValue)
    }

    func beginRename() {
        if browser?.busy == true {
            browser?.alert("파일 작업이 진행 중입니다. 완료한 뒤 이름을 바꾸십시오.")
            return
        }
        let row = table.selectedRow
        guard rows.indices.contains(row), let window = view.window else { return }
        table.scrollRowToVisible(row)
        guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NameCell, let field = cell.textField else { return }
        field.isEditable = true
        guard window.makeFirstResponder(field), let editor = field.currentEditor() else {
            field.isSelectable = false
            return
        }
        editor.selectedRange = rows[row].renameRange
        updateStatus()
    }
    // MARK: Filter and search

    func setLens(_ new: Lens) {
        searchJob?.cancel()
        searchJob = nil
        waitingView = nil
        searchBar.isHidden = new == .all
        scope.selectedSegment = new.saved.isSearch ? 1 : 0
        if new.saved.isSearch != lens.saved.isSearch { table.showLocationColumn(new.saved.isSearch) }
        lens = new
        filterField.isHidden = new.filterQuery == nil
        searchField.isHidden = !new.saved.isSearch
        if let query = new.filterQuery, filterField.stringValue != query { filterField.stringValue = query }
        if case .search(let query, _) = new, searchField.stringValue != query { searchField.stringValue = query }
    }

    func showFilter() {
        _ = view
        if lens.filterQuery == nil { setLens(.filter(isSearching ? searchField.stringValue : "")) }
        showRows(selecting: Set(selectedURLs), scroll: .keep)
        view.layoutSubtreeIfNeeded()
        view.window?.makeFirstResponder(filterField)
        filterField.currentEditor()?.selectAll(nil)
        browser?.focus(self)
    }

    func showSearch() {
        _ = view
        if !isSearching { runSearch(lens.filterQuery ?? "", restoring: nil) }
        view.window?.makeFirstResponder(searchField)
        searchField.currentEditor()?.selectAll(nil)
        browser?.focus(self)
    }

    @objc func switchScope() {
        if scope.selectedSegment == 0 { showFilter() } else { showSearch() }
    }

    @objc func endSearch() { _ = clearLens() }

    /// Esc: ends a search or filter. False when there was none.
    func clearLens() -> Bool {
        guard lens != .all else { return false }
        setLens(.all)
        showRows(selecting: Set(selectedURLs), scroll: .keep)
        view.window?.makeFirstResponder(table)
        return true
    }

    func runSearch(_ query: String, restoring view: BrowserSession.View?) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        setLens(.search(query, trimmed.isEmpty ? .found([], issues: []) : .running))
        waitingView = trimmed.isEmpty ? nil : view
        showRows(selecting: [], scroll: .top)
        guard !trimmed.isEmpty else { return }
        let (job, root, hidden, sort) = (FileJob(), session.url, session.includeHidden, session.sort)
        searchJob = job
        background({ try search(root, for: trimmed, includeHidden: hidden, sort: sort, job: job) }, then: { [weak self] result in
            guard let self, self.searchJob === job, self.session.url == root else { return }
            let restored = self.waitingView
            self.waitingView = nil
            self.searchJob = nil
            switch result {
            case .success(let found): self.setLens(.search(query, .found(found.entries, issues: found.issues)))
            case .failure(let error): self.setLens(.search(query, .failed("\(root.path): \(Problem(error).message)")))
            }
            self.showRows(selecting: restored?.selection ?? [], scroll: restored?.scroll.map(Scroll.offset) ?? .top)
        })
    }

    /// Sorting search results reorders them without searching again.
    func sortChanged(_ sort: Sort) {
        session.setSort(sort)
        if case let .search(query, .found(entries, issues)) = lens {
            setLens(.search(query, .found(entries.sorted(by: sort), issues: issues)))
            showRows(selecting: Set(selectedURLs), scroll: .keep)
        }
    }

}
