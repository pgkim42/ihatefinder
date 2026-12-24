import AppKit
import IHateFinderCore

/// Something to ask before going on. Answered by a dialog, or by a test.
enum Confirmation: Equatable {
    case openFiles(Int)
    case openTabs(Int)
    case fullDiskAccess(String)
    case emptyTrash(Int)

    private var question: (message: String, info: String, action: String) {
        switch self {
        case .openFiles(let count): ("파일 \(count)개를 모두 여시겠습니까?", "", "열기")
        case .openTabs(let count): ("폴더 \(count)개를 각각 새 탭으로 여시겠습니까?", "", "열기")
        case .fullDiskAccess(let place):
            ("\(place)을(를) 볼 권한이 없습니다.",
             "시스템 설정의 ‘전체 디스크 접근 권한’에서 IHateFinder를 켜고 앱을 다시 실행하십시오. 지금 설정을 여시겠습니까?", "설정 열기")
        case .emptyTrash(let count):
            ("휴지통에 있는 항목 \(count)개를 영구히 지우시겠습니까?", "숨김 항목을 포함한 개수입니다. 지운 항목은 되돌릴 수 없습니다.", "비우기")
        }
    }

    /// Return accepts, except when that would delete for good. Esc always declines.
    @MainActor
    func dialog() -> NSAlert {
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (question.message, question.info)
        let accept = alert.addButton(withTitle: question.action)
        alert.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
        if case .emptyTrash = self {
            alert.alertStyle = .critical
            accept.hasDestructiveAction = true
            accept.keyEquivalent = ""
        }
        return alert
    }
}

extension BrowserWindowController {
    func alert(_ message: String, details: String? = nil, offer: (title: String, action: () -> Void)? = nil) {
        let alert = NSAlert()
        alert.messageText = message
        if let details {
            let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 520, height: 220))
            text.string = details
            text.isEditable = false
            let scroll = NSScrollView(frame: text.frame)
            scroll.hasVerticalScroller = true
            scroll.documentView = text
            alert.accessoryView = scroll
        }
        if let offer {
            alert.addButton(withTitle: "확인")
            alert.addButton(withTitle: offer.title)
        }
        let answer = { (response: NSApplication.ModalResponse) in if response == .alertSecondButtonReturn { offer?.action() } }
        if let window { alert.beginSheetModal(for: window, completionHandler: answer) } else { answer(alert.runModal()) }
    }

    /// Asks once per name clash; "apply to the rest" answers the remaining clashes of the operation.
    func resolve(_ source: URL, _ existing: URL, in operation: FileOperation) -> Conflict {
        if let remembered = operation.remembered { return remembered }
        let choice = decideConflict.map { $0(source, existing) } ?? askConflict(source, existing, in: operation)
        guard let choice else {
            cancel(operation)
            return .skip
        }
        return choice
    }

    private func askConflict(_ source: URL, _ existing: URL, in operation: FileOperation) -> Conflict? {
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
        if alert.suppressionButton?.state == .on { operation.remembered = choice }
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
}
