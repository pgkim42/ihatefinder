import AppKit
import IHateFinderCore

/// User commands. Each acts on the focused pane; file changes all go through `run`.
extension BrowserWindowController {
    // MARK: Running file operations

    /// Runs one file operation off the main thread, then records its undo steps, reloads, and reports problems.
    func run(_ status: String, undo title: String?, reveal: Bool = false,
             work: @escaping @Sendable (FileOps, FileJob, @escaping Resolve) -> [Outcome],
             then finish: @escaping ([Outcome]) -> Void = { _ in }) {
        guard !busy else { return alert("파일 작업이 진행 중입니다. 완료한 뒤 다시 시도하십시오.") }
        let job = FileJob { [weak self] progress in DispatchQueue.main.async { self?.show(progress) } }
        let resolve: Resolve = { [weak self] source, existing in
            DispatchQueue.main.sync { self?.resolve(source, existing, job: job) ?? .skip }
        }
        (self.job, remembered, busy) = (job, nil, true)
        footer.stringValue = status
        progress.isIndeterminate = true
        progress.startAnimation(nil)
        (progress.isHidden, cancelButton.isHidden, cancelButton.isEnabled) = (false, false, true)
        let ops = focused.session.ops
        background({ work(ops, job, resolve) }, then: { [weak self] result in
            guard let self, case .success(let outcomes) = result else { return }
            (self.job, self.busy, self.lastOutcomes) = (nil, false, outcomes)
            (self.progress.isHidden, self.cancelButton.isHidden) = (true, true)
            let steps = outcomes.flatMap(\.undo)
            if let title, !steps.isEmpty { self.undoStack.append(UndoEntry(title: title, steps: steps)) }
            if reveal { self.reveal(outcomes.compactMap(\.destination)) }
            finish(outcomes)
            self.reload()
            if let report = report(outcomes) { self.alert("파일 작업 결과 · \(report.summary)", details: report.details) }
            self.onSettled?()
        })
    }

    private func show(_ sample: FileJob.Progress) {
        guard let job, !job.isCancelled else { return }
        var text = "완료 \(sample.item)/\(sample.total) · \(sample.file.lastPathComponent)"
        if case let .copying(bytes, total?) = sample.phase, total > 0 {
            progress.isIndeterminate = false
            progress.doubleValue = Double(bytes) / Double(total)
            let format = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            text += " · \(format(bytes)) / \(format(total))"
        } else {
            progress.isIndeterminate = true
        }
        footer.stringValue = text
        footer.toolTip = sample.file.path
    }

    @objc override func cancelOperation(_ sender: Any?) {
        job?.cancel()
        cancelButton.isEnabled = false
        footer.stringValue = "취소하는 중… 완료된 항목은 유지합니다."
    }

    /// Asks once per name clash; "apply to the rest" answers the remaining clashes of this run.
    private func resolve(_ source: URL, _ existing: URL, job: FileJob) -> Conflict {
        if let remembered { return remembered }
        let choice = decideConflict.map { $0(source, existing) } ?? askConflict(source, existing)
        guard let choice else {
            job.cancel()
            return .skip
        }
        return choice
    }

    private func askConflict(_ source: URL, _ existing: URL) -> Conflict? {
        let alert = NSAlert()
        alert.messageText = "같은 이름이 있습니다"
        alert.informativeText = [describe(source, "원본"), describe(existing, "대상")].joined(separator: "\n\n")
        ["바꾸기", "건너뛰기", "둘 다 유지", "전체 작업 취소"].forEach { alert.addButton(withTitle: $0) }
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "남은 항목에도 적용"
        let choice: Conflict? = switch alert.runModal() {
        case .alertFirstButtonReturn: .replace
        case .alertSecondButtonReturn: .skip
        case .alertThirdButtonReturn: .keepBoth
        default: nil
        }
        if alert.suppressionButton?.state == .on { remembered = choice }
        return choice
    }

    private func describe(_ url: URL, _ label: String) -> String {
        let entry = try? FileEntry(url, includeHidden: true)
        let size = entry?.isDirectory == true ? "폴더 전체 크기는 계산하지 않음"
            : entry?.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        var text = "\(label): \(url.path)\n\(entry?.kind ?? "확인할 수 없음") · \(size ?? "크기 확인 불가")"
        text += "\n수정: \(entry.map { $0.modified.formatted(date: .abbreviated, time: .standard) } ?? "확인 불가")"
        if label == "대상", entry?.isDirectory == true { text += "\n바꾸기는 대상 폴더 전체를 교체합니다. 두 폴더의 내용을 합치지 않습니다." }
        return text
    }

    private func reveal(_ destinations: [URL]) {
        let folders = Dictionary(grouping: destinations) { $0.deletingLastPathComponent().standardizedFileURL.path }
        for pane in [left, right] where !pane.isSearching {
            if let items = folders[pane.session.url.path] { pane.selectAfterReload(items) }
        }
    }

    private func reload() {
        left.refresh()
        right.refresh()
        tree.refresh()
    }

    // MARK: File commands

    func transfer(_ urls: [URL], to folder: URL, move: Bool, then finish: @escaping ([Outcome]) -> Void = { _ in }) {
        if move, focused.session.ops.isInTrash(folder) { return moveToTrash(urls) }
        run(move ? "옮기는 중…" : "복사하는 중…", undo: move ? "옮기기" : "복사", reveal: true, work: { ops, job, resolve in
            ops.transfer(urls, to: folder, move: move, job: job, resolve: resolve)
        }, then: finish)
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
        run("만드는 중…", undo: "새로 만들기", work: { ops, _, _ in [ops.create(folder: folder, in: parent)] }, then: { outcomes in
            outcomes.first?.destination.map { pane.reveal($0, rename: true) }
        })
    }

    @objc func trash() { moveToTrash(focused.selectedURLs) }

    private func moveToTrash(_ urls: [URL]) {
        run("휴지통으로 보내는 중…", undo: "휴지통으로 보내기", work: { ops, _, _ in ops.trash(urls) })
    }

    func rename(_ url: URL, to name: String) {
        run("이름을 바꾸는 중…", undo: "이름 바꾸기", reveal: true, work: { ops, _, resolve in
            ops.rename(url, to: name, resolve: resolve).map { [$0] } ?? []
        })
    }

    @objc func compress() {
        guard let url = focused.selectedURLs.first else { return }
        run("압축하는 중… \(url.lastPathComponent)", undo: "압축", reveal: true, work: { ops, job, _ in [ops.compress(url, job: job)] })
    }

    /// Undoes the last file operation. Steps blocked by an occupied or missing place stay on top to try again.
    @objc func undoFileOperation() {
        guard canPerform(#selector(undoFileOperation)), let entry = undoStack.popLast() else { return }
        run("되돌리는 중…", undo: nil, reveal: true, work: { ops, _, _ in ops.undo(entry.steps) }, then: { [weak self] outcomes in
            let retry = outcomes.compactMap(\.retry)
            if !retry.isEmpty { self?.undoStack.append(UndoEntry(title: entry.title, steps: retry.reversed())) }
        })
    }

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
        case let .open(urls, ask): if !ask || confirm("파일 \(urls.count)개를 모두 여시겠습니까?") { launch(.files(urls)) }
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
        window?.makeFirstResponder(focused.table)
        focused.toggleQuickLook()
    }

    // MARK: Navigation and view

    func open(_ url: URL) {
        focused.navigate(to: url)
        window?.makeFirstResponder(focused.table)
    }

    @objc func goBack() { focused.session.goBack() }
    @objc func goForward() { focused.session.goForward() }
    @objc func goUp() { focused.goUp() }
    @objc func focusPath() { focused.focusPath() }
    @objc func find() { focused.showFilter() }
    @objc func search() { focused.showSearch() }
    @objc func revealOriginal() { focused.revealOriginal() }
    @objc func toggleThumbnails() { focused.toggleThumbnails() }
    @objc func toggleDual() { setDual(!dual) }

    @objc func beginRename() {
        window?.makeFirstResponder(focused.table)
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
