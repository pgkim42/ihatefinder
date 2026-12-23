import AppKit
import IHateFinderCore

/// User commands. Each acts on the focused pane; file changes all go through `run(_:)`.
extension BrowserWindowController {
    // MARK: File commands

    func transfer(_ urls: [URL], to folder: URL, move: Bool, then finish: @escaping ([Outcome]) -> Void = { _ in }) {
        if move, focused.session.ops.isInTrash(folder) { return moveToTrash(urls) }
        let verb = move ? "이동" : "복사"
        let title = "\(FileOperation.name(urls)) \(verb) → \(focused.session.ops.name(of: folder))"
        let operation = FileOperation(title, undo: move ? "옮기기" : "복사") { ops, job, resolve in
            ops.transfer(urls, to: folder, move: move, job: job, resolve: resolve)
        }
        (operation.items, operation.destination, operation.changesItems) = (urls, folder, move)
        (operation.selectsResults, operation.finish) = (true, finish)
        run(operation)
    }

    @objc func paste(_ sender: Any?) {
        guard let contents = clipboard.read() else { return }
        transfer(contents.urls, to: focused.session.url, move: contents.isCut) { [clipboard] outcomes in
            clipboard.consume(outcomes.compactMap { $0.destination == nil ? nil : $0.source }, from: contents)
        }
    }

    @objc func copyToOther() { transfer(focused.selectedURLs, to: other.session.url, move: false) }
    @objc func moveToOther() { transfer(focused.selectedURLs, to: other.session.url, move: true) }

    @objc func newFolder() { create(folder: true) }
    @objc func newTextFile() { create(folder: false) }

    private func create(folder: Bool) {
        let (pane, parent) = (focused, focused.session.url)
        let operation = FileOperation("새로 만들기", undo: "새로 만들기") { ops, _, _ in [ops.create(folder: folder, in: parent)] }
        (operation.items, operation.isQuick) = ([parent], true)
        operation.finish = { outcomes in
            guard let made = outcomes.first?.destination, pane.session.url == parent else { return }
            pane.reveal(made, rename: true)
        }
        run(operation)
    }

    @objc func trash() { moveToTrash(focused.selectedURLs) }

    private func moveToTrash(_ urls: [URL]) {
        let operation = FileOperation("\(FileOperation.name(urls)) 휴지통으로 보내기", undo: "휴지통으로 보내기") { ops, _, _ in ops.trash(urls) }
        (operation.items, operation.changesItems, operation.isQuick) = (urls, true, true)
        run(operation)
    }

    func rename(_ url: URL, to name: String) {
        let operation = FileOperation("\(FileOperation.name([url])) 이름 바꾸기", undo: "이름 바꾸기") { ops, _, resolve in
            ops.rename(url, to: name, resolve: resolve).map { [$0] } ?? []
        }
        (operation.items, operation.changesItems, operation.isQuick, operation.selectsResults) = ([url], true, true, true)
        run(operation)
    }

    @objc func compress() {
        guard let url = focused.selectedURLs.first else { return }
        let operation = FileOperation("\(FileOperation.name([url])) 압축", undo: "압축") { ops, job, _ in [ops.compress(url, job: job)] }
        (operation.items, operation.destination, operation.selectsResults) = ([url], url.deletingLastPathComponent(), true)
        run(operation)
    }

    /// Undoes the last file operation. Steps blocked by an occupied or missing place stay on top to try again.
    @objc func undoFileOperation() {
        guard canPerform(#selector(undoFileOperation)), let entry = undoStack.popLast() else { return }
        let operation = FileOperation("실행 취소: \(entry.title)", undo: nil) { ops, _, _ in ops.undo(entry.steps) }
        (operation.items, operation.changesItems, operation.selectsResults) = (entry.steps.map(\.item), true, true)
        operation.finish = { [weak self] outcomes in
            let retry = outcomes.compactMap(\.retry)
            if !retry.isEmpty { self?.undoStack.append(UndoEntry(title: entry.title, steps: retry.reversed())) }
        }
        run(operation)
    }

    // MARK: iCloud and sharing

    @objc func download() { setDownloaded(true, where: .remote) }
    @objc func evict() { setDownloaded(false, where: .local) }

    private func setDownloaded(_ downloaded: Bool, where status: CloudStatus) {
        let urls = focused.selection.filter { $0.cloud == status }.map(\.url)
        let title = "\(FileOperation.name(urls)) \(downloaded ? "내려받기" : "내려받은 항목 제거")"
        let operation = FileOperation(title, undo: nil) { ops, _, _ in ops.setDownloaded(downloaded, urls) }
        (operation.items, operation.isQuick) = (urls, true)
        run(operation)
    }

    @objc func share() { launch(.share(focused.selectedURLs)) }
    @objc func airDrop() { launch(.airDrop(focused.selectedURLs)) }

    // MARK: Clipboard

    @objc func cut(_ sender: Any?) { writeClipboard(cut: true) }
    @objc func copy(_ sender: Any?) { writeClipboard(cut: false) }

    private func writeClipboard(cut: Bool) {
        if !clipboard.write(focused.selectedURLs, cut: cut) { alert("클립보드에 파일을 기록하지 못했습니다.") }
    }

    /// Paths as text, one per line. This replaces copied files and ends a cut.
    @objc func copyPath() {
        if !clipboard.write(text: focused.selectedURLs.map(\.path).joined(separator: "\n")) { alert("클립보드에 경로를 기록하지 못했습니다.") }
    }

    // MARK: Opening

    @objc func openSelection() {
        let (pane, folder, selection) = (focused, focused.session.url, focused.selection)
        guard selection.contains(where: \.isLink) else { return carryOut(OpenPlan(selection), in: pane) }
        // Following a link can wait on a slow disk.
        background({ selection.map(\.followed) }, then: { [weak self] result in
            guard pane.session.url == folder, case .success(let entries) = result else { return }
            self?.carryOut(OpenPlan(entries), in: pane)
        })
    }

    private func carryOut(_ plan: OpenPlan?, in pane: FilePaneController) {
        switch plan {
        case .enter(let url): pane.navigate(to: url)
        case let .open(urls, ask): if !ask || confirm(.openFiles(urls.count)) { launch(.files(urls)) }
        case .refuse(let message): alert(message)
        case nil: break
        }
    }

    @objc func openWith(_ sender: NSMenuItem) {
        if let app = sender.representedObject as? URL { launch(.app(app, focused.selectedURLs)) }
    }

    /// At the one selected folder, else at the folder shown.
    @objc func openInTerminal() {
        let selection = focused.selection
        launch(.terminal(selection.count == 1 && selection[0].isDirectory ? selection[0].url : focused.session.url))
    }

    func systemLaunch(_ launch: Launch) {
        let report: @Sendable (URL, Error?) -> Void = { [weak self] url, error in
            guard let error else { return }
            DispatchQueue.main.async { self?.alert("‘\(url.lastPathComponent)’을(를) 열지 못했습니다.\n\(url.path)\n\(error.localizedDescription)") }
        }
        let configuration = NSWorkspace.OpenConfiguration()
        switch launch {
        case .files(let urls):
            urls.forEach { url in NSWorkspace.shared.open(url, configuration: configuration) { _, error in report(url, error) } }
        case let .app(app, urls):
            NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: configuration) { _, error in report(app, error) }
        case .fullDiskAccess:
            let settings = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")
            settings.map { url in NSWorkspace.shared.open(url, configuration: configuration) { _, error in report(url, error) } }
        case .share(let urls):
            let picker = NSSharingServicePicker(items: urls)
            sharing = picker
            picker.show(relativeTo: focused.selectionFrame, of: focused.list, preferredEdge: .maxY)
        case .airDrop(let urls):
            guard let airDrop = NSSharingService(named: .sendViaAirDrop), airDrop.canPerform(withItems: urls) else {
                return alert("AirDrop을 쓸 수 없습니다. Wi-Fi와 Bluetooth가 켜져 있는지 확인하십시오.")
            }
            airDrop.perform(withItems: urls)
        case .terminal(let folder):
            guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
                return alert("터미널 앱을 찾을 수 없습니다. /System/Applications/Utilities/Terminal.app을 확인해 주세요.")
            }
            NSWorkspace.shared.open([folder], withApplicationAt: terminal, configuration: configuration) { _, error in report(folder, error) }
        }
    }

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

    // MARK: Navigation and view

    func open(_ url: URL) {
        focused.navigate(to: url)
        window?.makeFirstResponder(focused.list)
    }

    @objc func goBack() { focused.session.goBack() }
    @objc func goForward() { focused.session.goForward() }
    @objc func goUp() { focused.goUp() }
    @objc func focusPath() { focused.focusPath() }
    @objc func find() { focused.showFilter() }
    @objc func search() { focused.showSearch() }
    @objc func revealOriginal() { focused.revealOriginal() }
    @objc func searchMac() { focused.showMacSearch() }
    @objc func toggleGrid() {
        focused.setGrid(!focused.isGrid)
        onChange?()
    }

    static let sorts: [Selector: SortColumn] = [
        #selector(sortByName): .name, #selector(sortByModified): .modified, #selector(sortByKind): .kind, #selector(sortBySize): .size,
    ]
    @objc func sortByName() { focused.sort(by: .name) }
    @objc func sortByModified() { focused.sort(by: .modified) }
    @objc func sortByKind() { focused.sort(by: .kind) }
    @objc func sortBySize() { focused.sort(by: .size) }
    @objc func toggleDual() { setDual(!dual) }

    @objc func beginRename() {
        window?.makeFirstResponder(focused.list)
        focused.beginRename()
    }

    @objc func refresh() {
        focused.refresh()
        tree.refresh()
    }

    @objc func toggleHidden() {
        let hidden = !focused.session.includeHidden
        [left, right].forEach { $0.session.includeHidden = hidden }
        reload()
    }

    /// Another app asked to show a folder, or a file in its folder. Navigation and selection only.
    func handle(_ request: OpenRequest) {
        window?.deminiaturize(nil)
        showWindow(nil)
        NSApp.activate()
        switch request {
        case .failure(let message): alert(message)
        case .folder(let url): open(url)
        case .reveal(let url):
            open(url.deletingLastPathComponent())
            focused.reveal(url, rename: false)
        }
    }

    // MARK: Favorites

    @objc func addFavorite() {
        setFavorites(favorites + [focused.session.url])
    }

    @objc func openFavorite(_ sender: NSMenuItem) {
        (sender.representedObject as? URL).map(open)
    }

    @objc func removeFavorite(_ sender: NSMenuItem) {
        setFavorites(favorites.filter { $0 != sender.representedObject as? URL })
    }

    @objc func moveFavoriteUp(_ sender: NSMenuItem) { moveFavorite(sender, by: -1) }
    @objc func moveFavoriteDown(_ sender: NSMenuItem) { moveFavorite(sender, by: 1) }

    private func moveFavorite(_ sender: NSMenuItem, by offset: Int) {
        guard let url = sender.representedObject as? URL, let index = favorites.firstIndex(of: url),
              favorites.indices.contains(index + offset) else { return }
        var reordered = favorites
        reordered.swapAt(index, index + offset)
        setFavorites(reordered)
    }
}
