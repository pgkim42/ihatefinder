import AppKit
import IHateFinderCore

/// Commands that go somewhere or change what is seen.
extension BrowserWindowController {
    func open(_ url: URL) {
        focused.navigate(to: url)
        window?.makeFirstResponder(focused.list)
    }

    @objc func goBack() { focused.session.goBack() }
    @objc func goForward() { focused.session.goForward() }
    @objc func goUp() { focused.goUp() }
    @objc func goHome() { open(home) }
    @objc func goToDesktop() { open(home.appendingPathComponent("Desktop", isDirectory: true)) }
    @objc func goToDocuments() { open(home.appendingPathComponent("Documents", isDirectory: true)) }
    @objc func goToDownloads() { open(home.appendingPathComponent("Downloads", isDirectory: true)) }
    @objc func goToApplications() { open(URL(fileURLWithPath: "/Applications", isDirectory: true)) }
    @objc func focusPath() { focused.focusPath() }
    @objc func find() { focused.showFilter() }
    @objc func search() { focused.showSearch() }
    @objc func searchMac() { focused.showMacSearch() }

    /// The folder of a search result, or of what a link leads to.
    @objc func revealOriginal() { focused.revealOriginal() }

    @objc func showSidebarFolder() {
        if !shared.settings.current.showsSidebar { toggleSidebar() }
        tree.show(focused.session.url)
        _ = focusSidebar()
    }

    /// Gives the keyboard to the sidebar. False when it is hidden.
    func focusSidebar() -> Bool {
        guard shared.settings.current.showsSidebar else { return false }
        focused.takeKeysFromPreview()
        return tree.takeKeyboard()
    }

    // MARK: Looks

    @objc func toggleGrid() {
        focused.setGrid(!focused.isGrid)
        onChange?()
    }

    @objc func showList() {
        focused.setGrid(false)
        updateButtons()
        onChange?()
    }

    @objc func showHugePictures() { focused.show(pictureSize: Self.pictures[#selector(showHugePictures)] ?? 240) }
    @objc func showLargePictures() { focused.show(pictureSize: Self.pictures[#selector(showLargePictures)] ?? 176) }
    @objc func showMediumPictures() { focused.show(pictureSize: Self.pictures[#selector(showMediumPictures)] ?? 96) }
    @objc func showSmallPictures() { focused.show(pictureSize: Self.pictures[#selector(showSmallPictures)] ?? 64) }
    @objc func zoomIn() { focused.zoom(by: 1) }
    @objc func zoomOut() { focused.zoom(by: -1) }
    static let pictures: [Selector: Double] = [
        #selector(showHugePictures): 240, #selector(showLargePictures): 176, #selector(showMediumPictures): 96, #selector(showSmallPictures): 64,
    ]

    @objc func toggleDual() { setDual(!dual) }
    @objc func toggleSidebar() { shared.settings.change { $0.showsSidebar.toggle() } }
    @objc func toggleSidebarFollows() {
        shared.settings.change { $0.sidebarFollows.toggle() }
        if shared.settings.current.sidebarFollows { tree.show(focused.session.url) }
    }

    @objc func toggleFoldersFirst() { shared.settings.change { $0.foldersFirst.toggle() } }
    @objc func toggleFolderSizes() { shared.settings.change { $0.showsFolderSizes.toggle() } }

    /// The list's columns after the name, for its header's menu.
    static var columnItems: [[NSMenuItem]] {
        [SortColumn.allCases.filter { $0 != .name }.map { item($0.title, #selector(toggleColumn(_:)), $0.rawValue) },
         [item("폴더 크기 계산", #selector(toggleFolderSizes))], [item("열을 내용에 맞추기", #selector(fitColumns)), item("기본 열로 되돌리기", #selector(resetColumns))]]
    }

    @objc func toggleColumn(_ sender: NSMenuItem) {
        guard let column = (sender.representedObject as? String).flatMap(SortColumn.init) else { return }
        shared.settings.change { settings in
            if settings.columns.contains(column) { settings.columns.removeAll { $0 == column } } else { settings.columns.append(column) }
        }
    }

    @objc func fitColumns() { focused.table.fitToText() }

    @objc func resetColumns() {
        let standard = Preferences()
        shared.settings.change { ($0.columns, $0.widths) = (standard.columns, standard.widths) }
    }

    // MARK: Selection

    @objc func invertSelection() { focused.invertSelection() }
    @objc func deselect() { focused.table.deselectAll(nil) }
    @objc func showMenu() { focused.showMenu() }

    /// Looks inside a package, which opens as one file otherwise.
    @objc func showContents() { focused.selectedURLs.first.map(open) }

    // MARK: Order

    @objc func sortAscending() { focused.sort(ascending: true) }
    @objc func sortDescending() { focused.sort(ascending: false) }

    @objc func showInfo() {
        guard let url = focused.selectedURLs.first else { return }
        let alert = NSAlert()
        alert.messageText = url.lastPathComponent
        alert.icon = NSWorkspace.shared.icon(forFile: url.path)
        alert.addButton(withTitle: "닫기")
        let rows = Studio.column([Studio.label("읽는 중…")]).size(width: 460)
        alert.accessoryView = rows
        background({ infoRows(url) }, then: { result in
            rows.setViews((try? result.get())?.map { label, value in
                let detail = Studio.label(value, color: Studio.ink)
                detail.isSelectable = true
                detail.lineBreakMode = .byCharWrapping
                return Studio.row([Studio.label(label, font: Studio.headerFont).size(width: 72), detail], spacing: 12)
            } ?? [], in: .top)
        })
        if let window { alert.beginSheetModal(for: window) }
    }

    @objc func preview() {
        window?.makeFirstResponder(focused.list)
        focused.toggleQuickLook()
    }

    @objc func refresh() {
        focused.refresh()
        tree.refresh()
    }

    @objc func toggleHidden() {
        let hidden = !focused.session.includeHidden
        [left, right].forEach { $0.session.includeHidden = hidden }
        [left, right].forEach { $0.refresh() }
        tree.refresh()
    }

    static let sorts: [Selector: SortColumn] = [
        #selector(sortByName): .name, #selector(sortByModified): .modified, #selector(sortByKind): .kind, #selector(sortBySize): .size,
        #selector(sortByCreated): .created, #selector(sortByAdded): .added,
    ]
    @objc func sortByName() { focused.sort(by: .name) }
    @objc func sortByModified() { focused.sort(by: .modified) }
    @objc func sortByCreated() { focused.sort(by: .created) }
    @objc func sortByAdded() { focused.sort(by: .added) }
    @objc func sortByKind() { focused.sort(by: .kind) }
    @objc func sortBySize() { focused.sort(by: .size) }

    /// Another app asked to show a folder, or a file in its folder. Navigation and selection only.
    func handle(_ request: OpenRequest) {
        window?.deminiaturize(nil)
        showWindow(nil)
        NSApp.activate()
        switch request {
        case .failure(let message): alert(message)
        case .folder(let url): open(url)
        case .reveal(let url):
            focused.show([url])
            window?.makeFirstResponder(focused.list)
        }
    }
}
