import AppKit
import IHateFinderCore

/// Commands that change files. Each acts on the focused pane; the changes all go through `run(_:)`.
extension BrowserWindowController {
    /// The folder a menu item was made for, such as the one under the pointer; without one a command acts on the pane.
    func place(of sender: Any?) -> URL? { (sender as? NSMenuItem)?.representedObject as? URL }

    func transfer(_ urls: [URL], to folder: URL, move: Bool, then finish: @escaping ([Outcome]) -> Void = { _ in }) {
        if move, focused.session.ops.isInTrash(folder) { return moveToTrash(urls) }
        let verb = move ? "이동" : "복사"
        let title = "\(FileOperation.name(urls)) \(verb) → \(focused.session.ops.name(of: folder))"
        let operation = FileOperation(title, undo: move ? "옮기기" : "복사") { ops, job, questions in
            guard !move || questions.mayChange(urls, ops) else { return [] }
            return ops.transfer(urls, to: folder, move: move, job: job, resolve: questions.resolve)
        }
        (operation.items, operation.destination, operation.changesItems) = (urls, folder, move)
        (operation.selectsResults, operation.finish) = (true, finish)
        // Moving within a disk only changes names, so it does not have to wait until a long copy is done.
        let (ops, sources) = (focused.session.ops, Set(urls.map { $0.deletingLastPathComponent() }))
        if move { operation.isFast = { sources.allSatisfy { ops.sameVolume($0, folder) } } }
        run(operation)
    }

    @objc func paste(_ sender: Any?) {
        let folder = place(of: sender) ?? focused.session.url
        guard let contents = clipboard.read() else { return }
        transfer(contents.urls, to: folder, move: contents.isCut) { [clipboard] outcomes in
            // Where the files are already, pasting only ends the cut. Nothing happens when they are locked and stay so.
            if !outcomes.isEmpty, outcomes.allSatisfy({ $0.destination == $0.source }) { return clipboard.release(contents) }
            clipboard.consume(outcomes.compactMap { $0.destination == nil ? nil : $0.source }, from: contents)
        }
    }

    @objc func copyToOther() { transfer(focused.selectedURLs, to: other.session.url, move: false) }
    @objc func moveToOther() { transfer(focused.selectedURLs, to: other.session.url, move: true) }

    /// F5 copies across where there is another pane, and otherwise means what it does in Explorer.
    @objc func copyOrRefresh() {
        guard dual else { return refresh() }
        if canPerform(#selector(copyToOther)) { copyToOther() }
    }

    // MARK: Making new items

    @objc func newFolder(_ sender: Any? = nil) { create(folder: true, in: place(of: sender)) }
    @objc func newTextFile(_ sender: Any? = nil) { create(folder: false, in: place(of: sender)) }

    /// Starts renaming what was made. A folder that is not on screen is opened for that.
    private func create(folder: Bool, in place: URL?) {
        let (pane, parent, moment) = (focused, place ?? focused.session.url, focused.moment)
        let operation = FileOperation("새로 만들기", undo: "새로 만들기") { ops, _, _ in [ops.create(folder: folder, in: parent)] }
        (operation.items, operation.isQuick) = ([parent], true)
        operation.finish = { outcomes in outcomes.first?.destination.map { pane.name($0, since: moment) } }
        run(operation)
    }

    // MARK: Trash and names

    /// In the Trash itself there is only one thing deleting can mean.
    @objc func trash() {
        if focused.isTrashItself { deleteForever() } else { moveToTrash(focused.selectedURLs) }
    }

    func moveToTrash(_ urls: [URL]) {
        let operation = FileOperation("\(FileOperation.name(urls)) 휴지통으로 보내기", undo: "휴지통으로 보내기") { ops, _, questions in
            questions.mayChange(urls, ops) ? ops.trash(urls) : []
        }
        (operation.items, operation.changesItems, operation.isQuick) = (urls, true, true)
        // Finder can ask for a password where this app is refused.
        operation.offer = { [weak self] outcomes in
            guard let self, let refused = outcomes.first(where: { $0.label == "실패" }) else { return nil }
            // It still works when the tab was closed before anyone read this.
            return ("Finder에서 폴더 열기", { self.launch(.finder(refused.source.deletingLastPathComponent())) })
        }
        run(operation)
    }

    @objc func compress() {
        guard let url = focused.selectedURLs.first else { return }
        let operation = FileOperation("\(FileOperation.name([url])) 압축", undo: "압축") { ops, job, _ in [ops.compress(url, job: job)] }
        (operation.items, operation.destination, operation.selectsResults) = ([url], url.deletingLastPathComponent(), true)
        run(operation)
    }

    /// `selects` the item again under its new name, as long as nobody chooses another one.
    func rename(_ url: URL, to name: String, selects: Bool = true, then finish: @escaping ([Outcome]) -> Void = { _ in }) {
        let operation = FileOperation("\(FileOperation.name([url])) 이름 바꾸기", undo: "이름 바꾸기") { ops, _, questions in
            questions.mayChange([url], ops) ? ops.rename(url, to: name, resolve: questions.resolve) : []
        }
        (operation.items, operation.changesItems, operation.isQuick, operation.selectsResults) = ([url], true, true, selects)
        operation.finish = finish
        run(operation)
    }

    @objc func beginRename() {
        window?.makeFirstResponder(focused.list)
        focused.beginRename()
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

    /// Paths as text, one per line; of the open folder when nothing is selected. This replaces copied files and ends a cut.
    @objc func copyPath(_ sender: Any? = nil) {
        let urls = place(of: sender).map { [$0] } ?? (focused.selectedURLs.isEmpty ? [focused.session.url] : focused.selectedURLs)
        // Other programs show names spelled in pieces letter by letter.
        let text = urls.map(\.path.precomposedStringWithCanonicalMapping).joined(separator: "\n")
        if !clipboard.write(text: text) { alert("클립보드에 경로를 기록하지 못했습니다.") }
    }
}
