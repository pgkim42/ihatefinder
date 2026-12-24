import AppKit
import IHateFinderCore

/// The pane's text fields: filtering, searching, and what keys mean in them.
extension FilePaneController {
    // MARK: Text fields

    func controlTextDidBeginEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, row(of: field) < 0 else { return }
        browser?.focus(self)
        if field === pathField { field.currentEditor()?.selectAll(nil) }
    }

    func controlTextDidChange(_ notification: Notification) {
        switch notification.object as? NSTextField {
        case filterField?:
            session.dismissFailure()
            setLens(.filter(filterField.stringValue))
            showRows(selecting: Set(selectedURLs), scroll: .keep)
        case searchField?: beginSearch(query(for: searchField.stringValue))
        case pathField?: updateCompletions()
        case let field?:
            hint.close()
            grid.cell(at: row(of: field))?.fitName()
        default: break
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if LineKeys.shared.control(control, textView: textView, doCommandBy: command) { return true }
        if control === pathField { return addressCommand(command) }
        guard control === filterField || control === searchField else { return renameCommand(command, in: textView) }
        switch command {
        case #selector(cancelOperation(_:)): return clearLens()
        case #selector(insertNewline(_:)): return view.window?.makeFirstResponder(list) ?? false
        default: return false
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === pathField { return addressEnded() }
        if row(of: field) >= 0 { renameEnded(field) }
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
        let switches = new.saved.isSearch != lens.saved.isSearch
        lens = new
        if switches { showColumns() }
        filterField.isHidden = new.filterQuery == nil
        searchField.isHidden = !new.saved.isSearch
        if let query = new.filterQuery, filterField.stringValue != query { filterField.stringValue = query }
        if case .search(let query, _) = new, searchField.stringValue != query.text { searchField.stringValue = query.text }
    }

    func showFilter() {
        _ = view
        previewed = nil
        takeKeysFromPreview()
        if lens.filterQuery == nil { setLens(.filter(lens.words)) }
        showRows(selecting: Set(selectedURLs), scroll: .keep)
        view.layoutSubtreeIfNeeded()
        view.window?.makeFirstResponder(filterField)
        filterField.currentEditor()?.selectAll(nil)
        browser?.focus(self)
    }

    /// Searches with the words typed so far; the scope decides where.
    func showSearch(_ query: (String) -> SearchQuery = { .subfolders($0) }) {
        _ = view
        takeKeysFromPreview()
        let next = query(lens.words)
        if lens.saved != .search(next) { beginSearch(next) }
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
        beginSearch(.mac(conditions(searchField.stringValue)))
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
        // A name being edited is taken first, or it would hold the rows as they are.
        view.window?.makeFirstResponder(list)
        setLens(.all)
        showRows(selecting: Set(selectedURLs), scroll: .keep)
        showSelection()
        return true
    }

    /// Spotlight queries cannot be stopped, so they take turns and those overtaken by more typing never start.
    private static let spotlightQueue = DispatchQueue(label: "study.ihatefinder.spotlight", qos: .userInitiated)

    /// For what someone has just typed or chosen. They have seen by then why another folder could not be opened.
    private func beginSearch(_ query: SearchQuery) {
        session.dismissFailure()
        runSearch(query, restoring: nil)
    }

    func runSearch(_ query: SearchQuery, restoring view: BrowserSession.View?) {
        setLens(.search(query, query.isEmpty ? .found([], issues: []) : .running))
        waitingView = query.isEmpty ? nil : view
        showRows(selecting: [], scroll: .top)
        guard !query.isEmpty else { return }
        let (job, root, hidden, sort, ops) = (FileJob(), session.url, session.includeHidden, session.sort, session.ops)
        searchJob = job
        let queue = if case .mac = query { Self.spotlightQueue } else { DispatchQueue.global(qos: .userInitiated) }
        background(on: queue, {
            let found = switch query {
            case .subfolders(let text):
                try search(root, for: text.trimmingCharacters(in: .whitespacesAndNewlines), includeHidden: hidden, sort: sort, job: job)
            case .mac(let query): try ops.searchMac(query, includeHidden: hidden, sort: sort, job: job)
            }
            return (entries: found.entries.sorted(by: sort), issues: found.issues)
        }, then: { [weak self] (result: Result<(entries: [FileEntry], issues: [String]), Error>) in
            guard let self, self.searchJob === job, self.session.url == root else { return }
            let restored = self.waitingView
            self.waitingView = nil
            self.searchJob = nil
            switch result {
            case .success(let found): self.setLens(.search(query, .found(found.entries, issues: found.issues)))
            case .failure(let error): self.setLens(.search(query, .failed(Problem(error).message)))
            }
            self.showRows(selecting: restored?.selection ?? [], scroll: restored?.scroll.map(Scroll.offset) ?? .top)
            self.endReveal()
        })
    }

    func sortChanged(_ sort: Sort) {
        session.setSort(sort)
        browser?.updateButtons()
        sortResults()
    }

    /// Puts search results in another order without searching again. Off the main thread, since there can be very many.
    func sortResults() {
        guard case let .search(query, .found(entries, issues)) = lens else { return }
        let sort = session.sort
        background({ entries.sorted(by: sort) }, then: { [weak self] result in
            guard let self, case .success(let sorted) = result, case let .search(now, .found(current, _)) = lens, now == query else { return }
            guard current == entries else { return sortResults() }
            lens = .search(query, .found(sorted, issues: issues))
            showRows(selecting: Set(selectedURLs), scroll: .keep)
            showSelection()
        })
    }
}
