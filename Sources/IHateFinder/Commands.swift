import AppKit
import IHateFinderCore
import os

/// Commands that change files. Each acts on the focused pane; the changes all go through `run(_:)`.
extension BrowserWindowController {
    /// The folder a menu item was made for, such as the one under the pointer; without one a command acts on the pane.
    func place(of sender: Any?) -> URL? { (sender as? NSMenuItem)?.representedObject as? URL }

    func transfer(_ urls: [URL], to folder: URL, move: Bool, pasting contents: FileClipboard.Contents? = nil,
                  then finish: @escaping ([Outcome]) -> Void = { _ in }) {
        let items = contents?.cut ?? urls.map(Mark.init)
        let excluded = contents.map { _ in OSAllocatedUnfairLock(initialState: [URL]()) }
        let complete: ([Outcome]) -> Void = { [clipboard] outcomes in
            if let contents, let excluded {
                let succeeded = outcomes.filter { $0.destination != nil }
                let moved = succeeded.filter { $0.destination != $0.source }.map(\.source)
                let inPlace = succeeded.filter { $0.destination == $0.source }.map(\.source)
                clipboard.consume(moved, from: contents, inPlace: inPlace, excluding: excluded.withLock { $0 })
            }
            finish(outcomes)
        }
        if move, focused.session.ops.isInTrash(folder) { return moveToTrash(urls, cut: items, then: complete) }
        let destination = TransferFolder(folder)
        let verb = move ? "이동" : "복사"
        let title = "\(FileOperation.name(urls)) \(verb) → \(focused.session.ops.name(of: folder))"
        let operation = FileOperation(title, undo: move ? "옮기기" : "복사") { ops, job, questions in
            if let problem = destination.problem {
                return urls.enumerated().map { $0 == 0 ? .failed($1, problem) : .unprocessed($1) }
            }
            return items.onOriginals { current in
                questions.changing(move ? current : [], ops, job: job, into: destination) {
                    let result = ops.transferReportingExclusions(current, to: folder, move: move, job: job, resolve: questions.resolve)
                    excluded?.withLock { $0 = result.excluded }
                    return result.outcomes
                }
            }
        }
        (operation.items, operation.destination, operation.changesItems) = (urls, folder, move)
        operation.canReplace = true
        (operation.selectsResults, operation.finish) = (true, complete)
        // Moving within a disk only changes names, so it does not have to wait until a long copy is done.
        let (ops, sources) = (focused.session.ops, Set(urls.map { $0.deletingLastPathComponent() }))
        if move { operation.isFast = { sources.allSatisfy { ops.sameVolume($0, folder) } } }
        run(operation)
    }

    @objc func paste(_ sender: Any?) {
        let folder = place(of: sender) ?? focused.session.url
        guard let contents = clipboard.read() else { return pastePicture(into: folder) }
        transfer(contents.urls, to: folder, move: contents.isCut, pasting: contents.isCut ? contents : nil)
    }

    /// A screenshot or a picture copied in another app becomes a file.
    private func pastePicture(into folder: URL) {
        guard let picture = clipboard.picture else { return }
        let operation = FileOperation("클립보드 이미지 붙여넣기", undo: "이미지 붙여넣기") { ops, _, _ in
            [ops.create("클립보드 이미지.png", containing: picture, in: folder)]
        }
        (operation.items, operation.isQuick, operation.selectsResults) = ([folder], true, true)
        run(operation)
    }

    @objc func copyToOther() { transfer(focused.selectedURLs, to: other.session.url, move: false) }
    @objc func moveToOther() { transfer(focused.selectedURLs, to: other.session.url, move: true) }

    /// F5 copies across where there is another pane, and otherwise means what it does in Explorer.
    @objc func copyOrRefresh() {
        guard dual else { return refresh() }
        if canPerform(#selector(copyToOther)) { copyToOther() }
    }

    // MARK: Making new items

    @objc func newFolder(_ sender: Any? = nil) { create(in: place(of: sender)) { ops, parent, _ in ops.create(folder: true, in: parent) } }
    @objc func newTextFile(_ sender: Any? = nil) { create(in: place(of: sender)) { ops, parent, _ in ops.create(folder: false, in: parent) } }

    @objc func newFromTemplate(_ sender: NSMenuItem) {
        guard let template = place(of: sender) else { return }
        create { ops, parent, job in ops.create(from: template, in: parent, job: job) }
    }

    /// Starts renaming what was made. A folder that is not on screen is opened for that.
    private func create(in folder: URL? = nil, _ make: @escaping @Sendable (FileOps, URL, FileJob) -> Outcome) {
        let (pane, parent, moment) = (focused, folder ?? focused.session.url, focused.moment)
        let operation = FileOperation("새로 만들기", undo: "새로 만들기") { ops, job, _ in [make(ops, parent, job)] }
        (operation.items, operation.isQuick) = ([parent], true)
        operation.finish = { outcomes in outcomes.first?.destination.map { pane.name($0, since: moment) } }
        run(operation)
    }

    /// Puts the selected items into a new folder next to them.
    @objc func groupSelection() {
        let (pane, parent, urls, moment) = (focused, focused.session.url, focused.selectedURLs, focused.moment)
        let items = urls.map(Mark.init)
        let operation = FileOperation("\(FileOperation.name(urls)) 새 폴더에 넣기", undo: "새 폴더에 넣기") { ops, job, questions in
            items.onOriginals { current in
                questions.changing(current, ops, job: job) { ops.group(current, in: parent, job: job) }
            }
        }
        (operation.items, operation.changesItems, operation.isQuick) = (urls, true, true)
        operation.finish = { outcomes in outcomes.first?.destination.map { pane.name($0, since: moment) } }
        run(operation)
    }

    /// Copies each item next to itself.
    @objc func duplicate() {
        let urls = focused.selectedURLs
        let folders = Dictionary(grouping: urls.map(Mark.init)) { $0.url.deletingLastPathComponent() }.sorted { $0.key.path < $1.key.path }
        let operation = FileOperation("\(FileOperation.name(urls)) 복제", undo: "복제") { ops, job, questions in
            folders.flatMap { folder, items in
                items.onOriginals { ops.transfer($0, to: folder, move: false, job: job, resolve: questions.resolve) }
            }
        }
        (operation.items, operation.destination, operation.selectsResults) = (urls, folders.first?.key, true)
        run(operation)
    }

    @objc func makeLinks() {
        let urls = focused.selectedURLs
        let items = urls.map(Mark.init)
        let operation = FileOperation("\(FileOperation.name(urls)) 바로가기 만들기", undo: "바로가기 만들기") { ops, _, _ in items.onOriginals(ops.link) }
        (operation.items, operation.isQuick, operation.selectsResults) = (urls, true, true)
        run(operation)
    }

    // MARK: Trash and names

    /// In the Trash itself there is only one thing deleting can mean.
    @objc func trash() {
        if focused.isTrashItself { deleteForever() } else { moveToTrash(focused.selectedURLs) }
    }

    func moveToTrash(_ urls: [URL], cut: [Mark] = [], then finish: @escaping ([Outcome]) -> Void = { _ in }) {
        let items = cut.isEmpty ? urls.map(Mark.init) : cut
        let operation = FileOperation("\(FileOperation.name(urls)) 휴지통으로 보내기", undo: "휴지통으로 보내기") { ops, job, questions in
            items.onOriginals { current in
                questions.changing(current, ops, job: job) { ops.trash(current) }
            }
        }
        (operation.items, operation.changesItems, operation.isQuick) = (urls, true, true)
        operation.finish = finish
        // Finder can ask for a password where this app is refused.
        operation.offer = { [weak self] outcomes in
            guard let self, let refused = outcomes.first(where: { $0.label == "실패" }) else { return nil }
            // It still works when the tab was closed before anyone read this.
            return ("Finder에서 폴더 열기", { self.launch(.finder(refused.source.deletingLastPathComponent())) })
        }
        run(operation)
    }

    /// `selects` the item again under its new name, as long as nobody chooses another one.
    func rename(_ url: URL, to name: String, original: Mark? = nil, selects: Bool = true, then finish: @escaping ([Outcome]) -> Void = { _ in }) {
        let operation = FileOperation("\(FileOperation.name([url])) 이름 바꾸기", undo: "이름 바꾸기") { ops, job, questions in
            if let original, original.url != url || !original.isCurrent {
                return [.failed(url, Problem("이름을 편집하는 동안 항목이 바뀌어 그대로 두었습니다."))]
            }
            return questions.changing([url], ops, job: job) { ops.rename(url, to: name, job: job, resolve: questions.resolve) }
        }
        // Renaming can replace the item at the new name, including a folder another tab is reading.
        let target = url.deletingLastPathComponent().appendingPathComponent(name.trimmingCharacters(in: .whitespaces))
        (operation.items, operation.changesItems, operation.isQuick, operation.selectsResults) = ([url, Address.listed(target)], true, true, selects)
        operation.finish = finish
        run(operation)
    }

    /// Edits the name of one item in place, and of several in a sheet.
    @objc func beginRename() {
        window?.makeFirstResponder(focused.list)
        if focused.selection.count == 1 { focused.beginRename() } else { showBatchRename() }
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
