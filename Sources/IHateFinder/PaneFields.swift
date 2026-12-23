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
        guard let field = notification.object as? NSTextField, row(of: field) < 0 else { return }
        browser?.focus(self)
        if field === pathField { field.currentEditor()?.selectAll(nil) }
    }

    func controlTextDidChange(_ notification: Notification) {
        switch notification.object as? NSTextField {
        case filterField?:
            setLens(.filter(filterField.stringValue))
            showRows(selecting: Set(selectedURLs), scroll: .keep)
        case searchField?: runSearch(query(for: searchField.stringValue), restoring: nil)
        case pathField?: updateCompletions()
        default: break
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch (control, command) {
        case (filterField, #selector(cancelOperation(_:))), (searchField, #selector(cancelOperation(_:))): return clearLens()
        case (filterField, #selector(insertNewline(_:))), (searchField, #selector(insertNewline(_:))):
            return view.window?.makeFirstResponder(list) ?? false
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
            view.window?.makeFirstResponder(list)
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
        let row = row(of: field)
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
        let row = table.selectedRow
        guard rows.indices.contains(row), let window = view.window else { return }
        showRow(row)
        view.layoutSubtreeIfNeeded()
        let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NameCell
        guard let field = isGrid ? grid.cell(at: row)?.textField : cell?.textField else { return }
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
        macBar.isHidden = true
        scope.selectedSegment = new.saved.isSearch ? 1 : 0
        if case .search(.mac(let query), _) = new {
            macBar.isHidden = false
            scope.selectedSegment = 2
            kinds.selectItem(at: query.kind.rawValue)
            ages.selectItem(at: query.age.rawValue)
            depth.selectItem(at: query.namesOnly ? 1 : 0)
        }
        if new.saved.isSearch != lens.saved.isSearch { table.showLocationColumn(new.saved.isSearch) }
        lens = new
        filterField.isHidden = new.filterQuery == nil
        searchField.isHidden = !new.saved.isSearch
        if let query = new.filterQuery, filterField.stringValue != query { filterField.stringValue = query }
        if case .search(let query, _) = new, searchField.stringValue != query.text { searchField.stringValue = query.text }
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

    /// Searches with the words typed so far; the scope decides where.
    func showSearch(_ query: (String) -> SearchQuery = { .subfolders($0) }) {
        _ = view
        let next = query(lens.filterQuery ?? (isSearching ? searchField.stringValue : ""))
        if lens.saved != .search(next) { runSearch(next, restoring: nil) }
        view.layoutSubtreeIfNeeded()
        view.window?.makeFirstResponder(searchField)
        searchField.currentEditor()?.selectAll(nil)
        browser?.focus(self)
    }

    func showMacSearch() {
        showSearch { [self] in .mac(conditions($0)) }
    }

    /// The chosen conditions with other words. They stay chosen while the pane is open.
    private func conditions(_ text: String) -> SpotlightQuery {
        _ = macBar
        return SpotlightQuery(text, namesOnly: depth.indexOfSelectedItem == 1, kind: .init(rawValue: kinds.indexOfSelectedItem) ?? .any,
                              age: .init(rawValue: ages.indexOfSelectedItem) ?? .any)
    }

    private func query(for text: String) -> SearchQuery {
        if case .search(.mac, _) = lens { .mac(conditions(text)) } else { .subfolders(text) }
    }

    @objc func changeConditions() {
        runSearch(.mac(conditions(searchField.stringValue)), restoring: nil)
    }

    @objc func switchScope() {
        switch scope.selectedSegment {
        case 0: showFilter()
        case 1: showSearch()
        default: showMacSearch()
        }
    }

    @objc func endSearch() { _ = clearLens() }

    /// Esc: ends a search or filter. False when there was none.
    func clearLens() -> Bool {
        guard lens != .all else { return false }
        setLens(.all)
        showRows(selecting: Set(selectedURLs), scroll: .keep)
        view.window?.makeFirstResponder(list)
        return true
    }

    /// Spotlight queries cannot be stopped, so they take turns and those overtaken by more typing never start.
    private static let spotlightQueue = DispatchQueue(label: "study.ihatefinder.spotlight", qos: .userInitiated)

    func runSearch(_ query: SearchQuery, restoring view: BrowserSession.View?) {
        setLens(.search(query, query.isEmpty ? .found([], issues: []) : .running))
        waitingView = query.isEmpty ? nil : view
        showRows(selecting: [], scroll: .top)
        guard !query.isEmpty else { return }
        let (job, root, hidden, sort, ops) = (FileJob(), session.url, session.includeHidden, session.sort, session.ops)
        searchJob = job
        let queue = if case .mac = query { Self.spotlightQueue } else { DispatchQueue.global(qos: .userInitiated) }
        background(on: queue, {
            switch query {
            case .subfolders(let text):
                try search(root, for: text.trimmingCharacters(in: .whitespacesAndNewlines), includeHidden: hidden, sort: sort, job: job)
            case .mac(let query): try ops.searchMac(query, includeHidden: hidden, sort: sort, job: job)
            }
        }, then: { [weak self] result in
            guard let self, self.searchJob === job, self.session.url == root else { return }
            let restored = self.waitingView
            self.waitingView = nil
            self.searchJob = nil
            switch result {
            case .success(let found): self.setLens(.search(query, .found(found.entries, issues: found.issues)))
            case .failure(let error): self.setLens(.search(query, .failed(Problem(error).message)))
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
