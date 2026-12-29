import AppKit
import IHateFinderCore

/// Zipping and unzipping.
extension BrowserWindowController {
    @objc func compress() {
        let urls = focused.selectedURLs
        guard let first = urls.first else { return }
        let items = urls.map(Mark.init)
        let operation = FileOperation("\(FileOperation.name(urls)) 압축", undo: "압축") { ops, job, _ in
            items.onOriginals(together: true) { [ops.compress($0, job: job)] }
        }
        (operation.items, operation.destination, operation.selectsResults) = (urls, first.deletingLastPathComponent(), true)
        run(operation)
    }

    @objc func extractSelection() { extract(focused.selectedURLs) }

    func extract(_ archives: [URL]) {
        guard let first = archives.first else { return }
        // Extraction writes beside each archive, which may not be in the folder the pane shows.
        guard !archives.contains(where: tree.ops.isInTrash) else {
            return alert("휴지통에 든 압축 파일은 풀지 않습니다. 원래 위치로 되돌리거나 다른 폴더로 꺼낸 뒤 여십시오.")
        }
        let items = archives.map(Mark.init)
        let operation = FileOperation("\(FileOperation.name(archives)) 압축 풀기", undo: "압축 풀기") { ops, job, questions in
            items.onOriginals { ops.extract($0, job: job, password: questions.password) }
        }
        (operation.items, operation.destination, operation.selectsResults) = (archives, first.deletingLastPathComponent(), true)
        run(operation)
    }

    /// Unless someone chose another app for them, archives are unpacked here: the system's own utility garbles names from Windows.
    static func isLeftToTheSystem(_ url: URL) -> Bool {
        guard FileOps.isArchive(url) else { return false }
        let app = NSWorkspace.shared.urlForApplication(toOpen: url)
        return app == nil || app.flatMap(Bundle.init)?.bundleIdentifier == "com.apple.archiveutility"
    }

    func askPassword(for archive: URL, _ wasWrong: Bool, in operation: FileOperation, then reply: @escaping (String?) -> Void) {
        if let decidePassword { return reply(decidePassword(archive, wasWrong)) }
        let dialog = NSAlert()
        dialog.messageText = "‘\(archive.lastPathComponent)’의 암호를 입력하십시오"
        dialog.informativeText = wasWrong ? "암호가 맞지 않습니다. 다시 입력하십시오." : "이 압축 파일은 암호로 잠겨 있습니다."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.delegate = LineKeys.shared
        dialog.accessoryView = field
        dialog.addButton(withTitle: "압축 풀기")
        dialog.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
        dialog.window.initialFirstResponder = field
        ask(dialog, in: operation) { reply($0 == .alertFirstButtonReturn ? field.stringValue : nil) }
    }
}
