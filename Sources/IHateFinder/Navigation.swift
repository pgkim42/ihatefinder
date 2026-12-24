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

    // MARK: Looks

    @objc func toggleGrid() {
        focused.setGrid(!focused.isGrid)
        onChange?()
    }

    @objc func toggleDual() { setDual(!dual) }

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
    ]
    @objc func sortByName() { focused.sort(by: .name) }
    @objc func sortByModified() { focused.sort(by: .modified) }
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
