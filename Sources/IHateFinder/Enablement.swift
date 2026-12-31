import AppKit
import IHateFinderCore

/// Which commands can run now.
extension BrowserWindowController {
    /// Conditions a command can require of the focused pane and window.
    struct Need: OptionSet {
        let rawValue: Int
        static let notEditing = Need(rawValue: 1 << 0), listed = Need(rawValue: 1 << 1), notNavigating = Need(rawValue: 1 << 2)
        static let folder = Need(rawValue: 1 << 3), searching = Need(rawValue: 1 << 4), selection = Need(rawValue: 1 << 5)
        static let single = Need(rawValue: 1 << 6), dual = Need(rawValue: 1 << 7), back = Need(rawValue: 1 << 8)
        static let forward = Need(rawValue: 1 << 9), notRoot = Need(rawValue: 1 << 10), pasteable = Need(rawValue: 1 << 11)
        static let newFavorite = Need(rawValue: 1 << 12), undoable = Need(rawValue: 1 << 13), redoable = Need(rawValue: 1 << 14)
        static let outsideTrash = Need(rawValue: 1 << 15), foldersOnly = Need(rawValue: 1 << 16), remote = Need(rawValue: 1 << 17)
        static let downloaded = Need(rawValue: 1 << 18), archives = Need(rawValue: 1 << 19), trashed = Need(rawValue: 1 << 20)
        static let elsewhere = Need(rawValue: 1 << 21), package = Need(rawValue: 1 << 22), rows = Need(rawValue: 1 << 23)
        /// Free to change files in the shown folder.
        static let ready: Need = [.notEditing, .listed, .notNavigating]
    }

    /// What each command needs; commands not listed are always available.
    static let needs: [Selector: Need] = [
        #selector(goBack): [.back, .notEditing], #selector(goForward): [.forward, .notEditing], #selector(goUp): [.notRoot, .notEditing],
        #selector(refresh): [.notNavigating, .notEditing], #selector(newFolder(_:)): [.ready, .folder], #selector(newTextFile(_:)): [.ready, .folder],
        #selector(newFromTemplate(_:)): [.ready, .folder], #selector(groupSelection): [.ready, .folder, .selection],
        #selector(duplicate): [.ready, .selection, .outsideTrash], #selector(makeLinks): [.ready, .selection, .outsideTrash],
        #selector(paste(_:)): [.ready, .folder, .pasteable], #selector(cut(_:)): [.ready, .selection], #selector(copy(_:)): [.ready, .selection],
        #selector(trash): [.ready, .selection], #selector(deleteForever): [.ready, .trashed], #selector(putBack): [.ready, .trashed],
        // Under another name an item in the Trash would not find its way back.
        #selector(beginRename): [.ready, .selection, .outsideTrash], #selector(compress): [.ready, .selection, .outsideTrash],
        #selector(extractSelection): [.ready, .archives, .outsideTrash],
        #selector(copyToOther): [.ready, .dual, .selection], #selector(moveToOther): [.ready, .dual, .selection],
        #selector(openSelection): .selection, #selector(openWith(_:)): .selection, #selector(chooseApp): .selection, #selector(alwaysOpenWith(_:)): .selection,
        #selector(preview): [.notEditing, .selection], #selector(revealOriginal): [.elsewhere, .single], #selector(showContents): .package,
        #selector(addFavorite(_:)): .newFavorite,
        #selector(undoFileOperation): [.undoable, .notEditing], #selector(redoFileOperation): [.redoable, .notEditing],
        #selector(openInNewTab(_:)): .foldersOnly, #selector(openInNewWindow(_:)): .foldersOnly,
        #selector(openInOther): [.ready, .dual, .foldersOnly, .single],
        #selector(download): .remote, #selector(evict): .downloaded, #selector(share): .selection, #selector(airDrop): .selection,
        #selector(invertSelection): .rows, #selector(deselect): .selection, #selector(copyOrRefresh): .notEditing,
    ]

    /// What holds right now.
    var facts: Need {
        let (pane, selection) = (focused, focused.selection)
        let count = selection.count
        // Search results can be in the Trash even when their search root is not.
        let outsideTrash = !pane.isInTrash && !selection.contains { pane.session.ops.isInTrash($0.url) }
        let holding: [(Need, Bool)] = [
            (.notEditing, !pane.isRenaming), (.listed, pane.session.hasCurrentListing), (.notNavigating, !pane.session.isNavigating),
            (.folder, !pane.isSearching && !pane.isInTrash), (.outsideTrash, outsideTrash), (.trashed, count > 0 && pane.isTrashItself),
            (.searching, pane.isSearching), (.selection, count > 0), (.single, count == 1), (.dual, dual), (.rows, !pane.rows.isEmpty),
            (.back, pane.session.canGoBack), (.forward, pane.session.canGoForward), (.notRoot, pane.session.url.path != "/"),
            (.pasteable, clipboard.hasFiles || clipboard.hasPicture), (.newFavorite, pane.session.state != nil && !newFavorites(nil).isEmpty),
            (.undoable, shared.entry(.undo) != nil), (.redoable, shared.entry(.redo) != nil),
            (.foldersOnly, count > 0 && selection.allSatisfy(\.isDirectory)),
            (.archives, count > 0 && selection.allSatisfy { !$0.isDirectory && FileOps.isArchive($0.url) }),
            (.elsewhere, pane.isSearching || selection.first?.isLink == true), (.package, count == 1 && selection[0].isPackage),
            (.remote, selection.contains { $0.cloud == .remote }), (.downloaded, selection.contains { $0.cloud == .local }),
        ]
        return Need(holding.filter(\.1).map(\.0))
    }

    /// The one place that decides whether a command can run now: toolbar, menus and keys all ask it.
    func canPerform(_ action: Selector) -> Bool {
        // A question comes first. Keys and menus would reach the window behind it.
        window?.attachedSheet == nil && canPerform(action, state: facts)
    }

    private func canPerform(_ action: Selector, state: Need) -> Bool {
        if action == #selector(toggleInspector) { return canShowInspector }
        if action == #selector(copyToOther) || action == #selector(moveToOther) {
            guard other.session.hasCurrentListing, !other.session.isNavigating, !other.isRenaming else { return false }
            // Only a move into the Trash means something, and not for items already there.
            if other.isInTrash, action == #selector(copyToOther) || !state.contains(.outsideTrash) { return false }
        }
        // Things deep inside the Trash can only go together with what they are in.
        if action == #selector(trash), !focused.isTrashItself, !state.contains(.outsideTrash) { return false }
        return state.isSuperset(of: Self.needs[action] ?? [])
    }

    /// Whether a command can run on the folder its menu was opened for.
    private func canPerform(_ action: Selector, at folder: URL) -> Bool {
        switch action {
        case #selector(paste(_:)): (clipboard.hasFiles || clipboard.hasPicture) && !tree.ops.isInTrash(folder)
        case #selector(newFolder(_:)), #selector(newTextFile(_:)): !tree.ops.isInTrash(folder)
        case #selector(moveFavoriteUp): favorites.firstIndex(of: folder).map { $0 > 0 } == true
        case #selector(moveFavoriteDown): favorites.firstIndex(of: folder).map { $0 + 1 < favorites.count } == true
        case #selector(addFavorite(_:)): !favorites.contains(folder)
        case #selector(newFromTemplate(_:)), #selector(openWith(_:)), #selector(alwaysOpenWith(_:)): canPerform(action)
        default: true
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let action = item.action else { return true }
        guard window?.attachedSheet == nil else { return false }
        item.state = isOn(item, action) ? .on : .off
        if action == #selector(copyToOther) || action == #selector(moveToOther) {
            let copying = action == #selector(copyToOther)
            item.title = "반대쪽 \(other.folderName)\(particle(other.folderName)) \(copying ? "복사 (F5, Option-5)" : "이동 (F6, Option-6)")"
            item.toolTip = other.session.url.path
        }
        // In the menu bar it says which folder that would be.
        if action == #selector(addFavorite(_:)), item.title.hasSuffix(" 폴더를 즐겨찾기에 추가") {
            item.title = (focused.selection.contains(where: \.isDirectory) ? "선택한" : "현재") + " 폴더를 즐겨찾기에 추가"
        }
        // Its key deletes for good there, which has an item of its own.
        if action == #selector(trash), focused.isTrashItself { return false }
        return place(of: item).map { canPerform(action, at: $0) } ?? canPerform(action)
    }

    /// 으로 or 로, by how the name ends when it is read aloud.
    private func particle(_ name: String) -> String {
        guard let last = name.precomposedStringWithCanonicalMapping.unicodeScalars.last?.value else { return "으로" }
        switch last {
        // ㄹ is the eighth final consonant, and no final consonant comes first.
        case 0xAC00...0xD7A3: return [0, 8].contains((last - 0xAC00) % 28) ? "로" : "으로"
        case 0x30...0x39: return [0x30, 0x33, 0x36].contains(last) ? "으로" : "로"
        default: return "으로"
        }
    }

    /// Whether a menu item that stands for a setting is the current one.
    private func isOn(_ item: NSMenuItem, _ action: Selector) -> Bool {
        let (settings, sort) = (shared.settings.current, focused.session.sort)
        if let column = Self.sorts[action] { return sort.column == column && !focused.sortsByFolder }
        if let size = Self.pictures[action] { return focused.isGrid && settings.pictureSize == size }
        switch action {
        case #selector(showList): return !focused.isGrid
        case #selector(sortAscending): return focused.isAscending
        case #selector(sortDescending): return !focused.isAscending
        case #selector(toggleFoldersFirst): return settings.foldersFirst
        case #selector(toggleFolderSizes): return settings.showsFolderSizes
        case #selector(toggleSidebar): return settings.showsSidebar
        case #selector(toggleSidebarFollows): return settings.sidebarFollows
        case #selector(toggleColumn(_:)): return settings.columns.contains { $0.rawValue == item.representedObject as? String }
        case #selector(toggleInspector): return inspectorButton.state == .on
        case #selector(toggleGrid): return focused.isGrid
        case #selector(toggleHidden): return focused.session.includeHidden
        case #selector(toggleDual): return dual
        default: return false
        }
    }

    func updateButtons() {
        let state = facts
        for button in buttons {
            button.isEnabled = button.action.map { canPerform($0, state: state) } ?? true
            if button.action == #selector(toggleGrid) { button.state = focused.isGrid ? .on : .off }
        }
    }
}
