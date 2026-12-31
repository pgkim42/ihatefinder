import AppKit
import IHateFinderCore

/// What is known about one item, or about several together. A folder is added up while the sheet is open.
extension BrowserWindowController {
    @objc func showInfo(_ sender: Any? = nil) {
        let urls = place(of: sender).map { [$0] } ?? (focused.selectedURLs.isEmpty ? [focused.session.url] : focused.selectedURLs)
        let ops = focused.session.ops
        background({ InfoSheet.Facts(urls, ops) }, then: { [weak self] result in
            guard let self, !isClosed, let window, window.attachedSheet == nil, case .success(let facts) = result else { return }
            InfoSheet(facts, ops).show(on: window)
        })
    }
}

/// Esc closes the sheet as well. The only button of an alert answers to Return.
private final class InfoContent: NSView {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.keyCode == 53, let window, let parent = window.sheetParent else { return super.performKeyEquivalent(with: event) }
        parent.endSheet(window)
        return true
    }
}

@MainActor
final class InfoSheet {
    /// What has to be read from the disk first.
    struct Facts: Sendable {
        let urls: [URL]
        let ids: [FileID?]
        let rows: [(String, String)]
        /// Their contents have to be added up to know the size.
        let needsSum: Bool
        let locked: Int

        init(_ urls: [URL], _ ops: FileOps) {
            self.urls = urls
            ids = urls.map(FileID.init)
            locked = ops.locked(urls).count
            guard urls.count == 1 else {
                let folders = Set(urls.map { $0.deletingLastPathComponent().path }).sorted()
                rows = [("항목", "\(urls.count)개"), ("위치", folders.count == 1 ? folders[0] : "폴더 \(folders.count)곳")]
                needsSum = true
                return
            }
            let known = infoRows(urls[0])
            needsSum = !known.contains { $0.0 == "크기" }
            rows = known
        }
    }

    static let width: CGFloat = 480
    let alert = NSAlert()
    let size = InfoSheet.value("계산하는 중…")
    private static let lockTitle = "잠금 (바꾸거나 지울 수 없게 합니다)"
    let lock = NSButton(checkboxWithTitle: InfoSheet.lockTitle, target: nil, action: nil)
    private let facts: Facts
    private let ops: FileOps
    private let job = FileJob()

    /// A mixed check mark does not say which direction to retry.
    private enum LockAction: String {
        case lock = "잠금"
        case unlock = "잠금 해제"
    }
    private var retryLock: LockAction?

    init(_ facts: Facts, _ ops: FileOps) {
        (self.facts, self.ops) = (facts, ops)
        let first = facts.urls[0]
        alert.messageText = facts.urls.count == 1 ? ops.name(of: first) : FileOperation.name(facts.urls)
        alert.icon = facts.urls.count == 1 ? NSWorkspace.shared.icon(forFile: first.path) : NSImage(named: NSImage.multipleDocumentsName)
        alert.addButton(withTitle: "닫기")
        showLockCount(facts.locked)
        (lock.target, lock.action) = (self, #selector(changeLock))
        var rows = facts.rows.map { Self.row($0, Self.value($1)) }
        if facts.needsSum { rows.insert(Self.row("크기", size), at: min(2, rows.count)) }
        let list = Studio.column(rows + [Self.row("", lock)], spacing: 8).size(width: Self.width)
        // The sheet takes the size that this has now.
        list.frame.size = list.fittingSize
        let content = InfoContent(frame: list.frame)
        content.addSubview(list)
        alert.accessoryView = content
    }

    func show(on window: NSWindow) {
        if facts.needsSum { addUp() }
        // The sheet keeps this alive.
        alert.beginSheetModal(for: window) { _ in self.job.cancel() }
    }

    private func addUp() {
        let (urls, job) = (facts.urls, job)
        let show: @MainActor @Sendable (Totals, Bool) -> Void = { [weak self] sum, isFinal in
            self?.size.stringValue = Self.text(sum) + (isFinal ? "" : " · 계산하는 중…")
        }
        background({
            try measure(urls, job: job) { sum in DispatchQueue.main.async { show(sum, false) } }
        }, then: { [weak self] result in
            switch result {
            case .success(let sum): show(sum, true)
            case .failure(let error): self?.size.stringValue = Problem(error).message
            }
        })
    }

    static func text(_ sum: Totals) -> String {
        let counts = [sum.files > 0 ? "파일 \(sum.files.formatted())개" : nil, sum.folders > 0 ? "폴더 \(sum.folders.formatted())개" : nil]
        let notes = [sum.unreadable > 0 ? "읽지 못한 폴더 \(sum.unreadable)개" : nil]
        return ([sizeText(sum.bytes)] + (counts + notes).compactMap { $0 }).joined(separator: " · ")
    }

    @objc private func changeLock() {
        let action = retryLock ?? (lock.state == .on ? .lock : .unlock)
        var replaced = false
        let current = zip(facts.urls, facts.ids).compactMap { url, id -> URL? in
            guard let id, let now = FileID(url) else { return nil }
            guard id == now else {
                replaced = true
                return nil
            }
            return url
        }
        for url in current { ops.setLocked(url, action == .lock) }
        let locked = ops.locked(current).count
        let applied = action == .lock ? locked : current.count - locked
        let failed = facts.urls.count - applied
        showLockCount(locked, incomplete: current.count < facts.urls.count)
        retryLock = nil
        if replaced {
            lock.title = "잠금 (바뀐 항목은 제외했습니다. 정보를 다시 여세요)"
        } else if failed > 0 {
            retryLock = action
            lock.title = "\(action.rawValue) (\(failed)개 실패. 권한을 확인하고 다시 시도하세요)"
        } else {
            lock.title = Self.lockTitle
        }
    }

    private func showLockCount(_ locked: Int, incomplete: Bool = false) {
        lock.allowsMixedState = incomplete || (locked > 0 && locked < facts.urls.count)
        lock.state = lock.allowsMixedState ? .mixed : locked == 0 ? .off : .on
    }

    private static func value(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        (label.font, label.textColor, label.isSelectable) = (Studio.metaFont, Studio.ink, true)
        label.lineBreakMode = .byCharWrapping
        label.preferredMaxLayoutWidth = width - 92
        return label.size(width: width - 92)
    }

    private static func row(_ label: String, _ view: NSView) -> NSView {
        let row = Studio.row([Studio.label(label, font: Studio.headerFont).size(width: 80), view], spacing: 12)
        row.alignment = .top
        return row
    }
}
