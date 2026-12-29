import AppKit
import IHateFinderCore

/// Looking into the Trash, taking items out of it and deleting them for good.
extension BrowserWindowController {
    @objc func openTrash() { visit(tree.ops.trashFolder, "휴지통") { _ = try $0.trashedItems() } }

    func openCloudDrive(_ drive: URL) { visit(drive, "iCloud Drive") { _ in _ = try FileManager.default.contentsOfDirectory(atPath: drive.path) } }

    /// Whoever has gone elsewhere before the disk has answered stays there.
    private func visit(_ folder: URL, _ name: String, _ look: @escaping @Sendable (FileOps) throws -> Void) {
        let (pane, arrive) = (focused, focused.setOut())
        readProtected(name, look, then: { [weak self] in
            guard let self else { return }
            arrive {
                pane.navigate(to: folder)
                if pane === focused, !(window?.firstResponder is NSText) { window?.makeFirstResponder(pane.list) }
            }
        }, otherwise: { arrive {} })
    }

    @objc func putBack() {
        let urls = focused.selectedURLs
        let items = focused.session.ops.trashedItems(urls)
        let operation = FileOperation("\(FileOperation.name(urls)) 되돌려 놓기", undo: "되돌려 놓기") { ops, job, questions in
            items.onOriginals { ops.putBack($0, job: job, resolve: questions.resolve) }
        }
        (operation.items, operation.changesItems) = (urls, true)
        run(operation)
    }

    /// Only for what lies in the Trash itself. Deletes exactly the items that were picked when asking.
    @objc func deleteForever() {
        let items = focused.session.ops.trashedItems(focused.selectedURLs)
        guard !items.isEmpty, confirm(.deleteForever(FileOperation.name(items.map(\.url)))) else { return }
        delete(items, title: "\(FileOperation.name(items.map(\.url))) 영구히 지우기")
    }

    /// Counts first, then deletes only what was counted.
    @objc func emptyTrash() {
        readProtected("휴지통", { try $0.trashedItems() }, then: { [weak self] items in
            guard let self else { return }
            guard !items.isEmpty else { return alert("휴지통이 비어 있습니다.") }
            guard confirm(.emptyTrash(items.count)) else { return }
            delete(items, title: "휴지통 비우기")
        })
    }

    private func delete(_ items: [Mark], title: String) {
        let operation = FileOperation(title, undo: nil) { ops, job, _ in ops.deleteTrashed(items, job: job) }
        (operation.items, operation.changesItems) = (items.map(\.url), true)
        run(operation)
    }

    /// macOS keeps the Trash and iCloud Drive from apps without permission. Explains that instead of showing an empty folder.
    private func readProtected<T: Sendable>(_ name: String, _ read: @escaping @Sendable (FileOps) throws -> T, then use: @escaping (T) -> Void,
                                            otherwise giveUp: @escaping () -> Void = {}) {
        let ops = tree.ops
        background({ try read(ops) }, then: { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let found): use(found)
            case .failure(let error):
                giveUp()
                paneChanged(focused)
                guard (error as? CocoaError)?.code == .fileReadNoPermission else {
                    return alert("\(name)을(를) 읽지 못했습니다.\n\(error.localizedDescription)")
                }
                if confirm(.fullDiskAccess(name)) { launch(.fullDiskAccess) }
            }
        })
    }
}
