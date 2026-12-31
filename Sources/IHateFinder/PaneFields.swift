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
            looksAhead()
            session.dismissFailure()
            // While a syllable is being put together the matches come and go. The selection waits for them.
            selectedBeforeFilter.formUnion(selectedURLs)
            spared = []
            setLens(.filter(filterField.stringValue))
            showRows(selecting: selectedBeforeFilter, scroll: .keep)
        case searchField?:
            looksAhead()
            beginSearch(query(for: searchField.stringValue))
        case pathField?:
            callOff()
            updateCompletions()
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
        // The first match is what people look for, so the next Return opens it.
        case #selector(insertNewline(_:)), #selector(moveDown(_:)): return enterResults()
        default: return false
        }
    }

    private func enterResults() -> Bool {
        guard view.window?.makeFirstResponder(list) == true else { return false }
        if table.selectedRowIndexes.isEmpty { pick(0) }
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === pathField { return addressEnded() }
        if row(of: field) >= 0 { renameEnded(field) }
    }

    // MARK: Filter and search

    func setLens(_ new: Lens) {
        // AppKit takes the keyboard away from a field while it hides it.
        let hadKeyboard = [filterField, searchField].contains { $0.currentEditor() != nil }
        searchJob?.cancel()
        searchJob = nil
        waitingView = nil
        // Even identical words can start a new search. No previous result change belongs to it.
        sorting += 1
        outcomesMeanwhile = []
        updates = 0
        searchBar.isHidden = new == .all
        macBar.isHidden = true
        scope.selectedSegment = new.saved.isSearch ? 1 : 0
        if case .search(.mac(let query), _) = new {
            macBar.isHidden = false
            scope.selectedSegment = 2
            reach.selectItem(at: query.isInside ? 1 : 0)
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
        if hadKeyboard, [filterField, searchField].allSatisfy({ $0.currentEditor() == nil }) { view.window?.makeFirstResponder(list) }
    }

    func showFilter() {
        _ = view
        previewed = nil
        takeKeysFromPreview()
        // Words that are still there from before say nothing about the next folder.
        let isAhead = looksAhead()
        if isAhead || lens.filterQuery == nil { setLens(.filter(isAhead ? "" : lens.words)) }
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
        let next = query(looksAhead() ? "" : lens.words)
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
                              age: .init(rawValue: ages.indexOfSelectedItem) ?? .any, isInside: reach.indexOfSelectedItem == 1)
    }

    private func query(for text: String) -> SearchQuery {
        if case .search(.mac, _) = lens { .mac(conditions(text)) } else { .subfolders(text) }
    }

    @objc func changeConditions() {
        beginSearch(.mac(conditions(searchField.stringValue)))
    }

    @objc func switchScope() {
        // Whoever changes where to look means the words that are there.
        looksAhead()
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
        way.end()
        let selected = selectedBeforeFilter.union(selectedURLs)
        setLens(.all)
        showRows(selecting: selected, scroll: .keep)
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
        setLens(.search(query, query.isEmpty ? .found([], issues: []) : .running([])))
        waitingView = query.isEmpty ? nil : view
        showRows(selecting: [], scroll: .top)
        guard !query.isEmpty else { return }
        let (job, root, hidden, sort, ops) = (FileJob(), session.url, session.includeHidden, session.sort, session.ops)
        let (order, sums, descriptors) = (resultOrder, session.sums, table.sortDescriptors)
        searchJob = job
        // Results show as they come, unless the pane is about to return to where it was in them.
        let soFar: @Sendable ([FileEntry]) -> Void = { [weak self] entries in
            DispatchQueue.main.async { self?.showSoFar(entries, of: job) }
        }
        let queue = if case .mac = query { Self.spotlightQueue } else { DispatchQueue.global(qos: .userInitiated) }
        background(on: queue, {
            let found = switch query {
            case .subfolders(let text):
                try search(root, for: text.trimmingCharacters(in: .whitespacesAndNewlines), includeHidden: hidden, sort: sort, job: job, soFar: soFar)
            case .mac(let query): try ops.searchMac(query, from: root, includeHidden: hidden, sort: sort, job: job)
            }
            return (entries: order(found.entries), issues: found.issues)
        }, then: { [weak self] (result: Result<(entries: [FileEntry], issues: [String]), Error>) in
            guard let self, self.searchJob === job, self.session.url == root else { return }
            let (restored, outcomes) = (self.waitingView, self.outcomesMeanwhile)
            switch result {
            case .success(let found): self.setLens(.search(query, .found(found.entries, issues: found.issues)))
            case .failure(let error): self.setLens(.search(query, .failed(Problem(error).message)))
            }
            // Something may have been picked from what came first.
            if self.rows.isEmpty || restored != nil {
                self.showRows(selecting: restored?.selection ?? [], scroll: restored?.scroll.map(Scroll.offset) ?? .top)
            } else {
                self.showRows(selecting: Set(self.selectedURLs), scroll: .keep)
            }
            // The search may have seen items before something was done to them, and does not know about another order.
            if !outcomes.isEmpty {
                self.updateResults(after: outcomes)
            } else if self.session.sort != sort || self.session.sums != sums || self.table.sortDescriptors != descriptors {
                self.sortResults()
            }
            self.endReveal()
        })
    }

    private func showSoFar(_ entries: [FileEntry], of job: FileJob) {
        guard searchJob === job, waitingView == nil, case .search(let query, _) = lens else { return }
        var moves = Moves()
        moves.add(outcomesMeanwhile)
        let left = moves.isEmpty ? entries : entries.filter { moves.place(of: $0.url) == nil }
        lens = .search(query, .running(left))
        let places = selectedURLs.compactMap { url in moves.place(of: url).flatMap { session.ops.isInTrash($0) ? nil : (url, $0) } }
        showResults(left, moved: Dictionary(places) { $1 })
    }

    /// Shows results that changed. The next one takes over when the selected ones are gone, as in a folder.
    private func showResults(_ entries: [FileEntry], moved: [URL: URL] = [:]) {
        let (chosen, left) = (selectedURLs, Set(entries.map(\.url)))
        let kept = Set(chosen.map { moved[$0] ?? $0 })
        let isGone = kept.isDisjoint(with: left)
        if isGone || isHeld, chosen.contains(where: { moved[$0] != nil }) {
            // Rows that are held still have the old addresses, and nobody would find those later. A running search shows what was moved at its end.
            selectAfterReload(Array(kept))
        } else if isGone, let last = table.selectedRowIndexes.last,
                  let next = rows[(last + 1)...].first(where: { left.contains($0.url) }) ?? rows[..<last].last(where: { left.contains($0.url) }) {
            selectAfterReload([next.url])
        }
        showRows(selecting: kept, scroll: .keep)
    }

    /// Follows a file operation without restarting the whole search.
    func updateResults(after outcomes: [Outcome]) {
        guard !outcomes.isEmpty else { return }
        if case .search(_, .running(let entries)) = lens, let searchJob {
            // The search may still find them where they were, so they are needed once more at its end.
            outcomesMeanwhile += outcomes
            return showSoFar(entries, of: searchJob)
        }
        guard case .search(_, .found) = lens else { return }
        // If a second rename comes before the first is shown, follow both moves from the displayed name.
        outcomesMeanwhile += outcomes
        sortResults()
    }

    private func applyChanges(to entries: [FileEntry], query: SearchQuery, issues: [String]) {
        let (ops, sort, root) = (session.ops, session.sort, session.url.path)
        let (pattern, sorting, order, hidden) = (NamePattern(query.text), sorting, resultOrder, session.includeHidden)
        let outcomes = outcomesMeanwhile
        updates = outcomes.count
        background(on: resultsQueue, {
            func inScope(_ url: URL) -> Bool {
                guard case .subfolders = query, !query.isEmpty else { return false }
                return url.path.pathBelow(root) != nil
            }
            let updated = ops.update(entries, after: outcomes, sort: sort, includeHidden: hidden,
                                     queryForFolder: { inScope($0) ? query.text : nil },
                                     belongs: { inScope($0) && pattern.matches($0.lastPathComponent) })
            return (entries: order(updated.entries), moved: updated.moved, issues: updated.issues)
        }, then: { [weak self] (result: Result<(entries: [FileEntry], moved: [URL: URL], issues: [String]), Error>) in
            guard let self, sorting == self.sorting else { return }
            updates = 0
            outcomesMeanwhile = []
            guard case .success(let updated) = result, session.includeHidden == hidden, session.url.path == root else { return }
            lens = .search(query, .found(updated.entries, issues: issues + updated.issues))
            showResults(updated.entries, moved: updated.moved)
            // A new name does not have to be one the search would find.
            endReveal()
        })
    }

    func sortChanged(_ sort: Sort) {
        session.setSort(sort)
        browser?.updateButtons()
        sortResults()
    }

    /// Results can also be in the order of the folders they are in, which means nothing for the items of one folder.
    var sortsByFolder: Bool { table.sortDescriptors.first?.key == FileTableView.location }

    private var resultOrder: @Sendable ([FileEntry]) -> [FileEntry] {
        let (sort, sums, ascending) = (session.sort, session.sums, table.sortDescriptors.first?.ascending != false)
        if sortsByFolder { return { entries in entries.sortedByFolder(ascending: ascending, foldersFirst: sort.foldersFirst) } }
        return { entries in entries.sorted(by: sort, sums: sums) }
    }

    /// Puts search results in another order without searching again. Off the main thread, since there can be very many.
    func sortResults() {
        guard case let .search(query, .found(entries, issues)) = lens else { return }
        sorting += 1
        if !outcomesMeanwhile.isEmpty { return applyChanges(to: entries, query: query, issues: issues) }
        let (sorting, order) = (sorting, resultOrder)
        background(on: resultsQueue, { order(entries) }, then: { [weak self] result in
            guard let self, sorting == self.sorting, case .success(let sorted) = result else { return }
            lens = .search(query, .found(sorted, issues: issues))
            showRows(selecting: Set(selectedURLs), scroll: .keep)
            showSelection()
        })
    }
}
