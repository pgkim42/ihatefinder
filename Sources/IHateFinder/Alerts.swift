import AppKit
import IHateFinderCore

/// Something to ask before going on. Answered by a dialog, or by a test.
enum Confirmation: Equatable {
    case openFiles(Int)
    case openTabs(Int)
    case fullDiskAccess(String)
    case emptyTrash(Int)
    case deleteForever(String)
    case unlock(String)
    case changeType(from: String, to: String)

    private var question: (message: String, info: String, action: String) {
        switch self {
        case .openFiles(let count): ("파일 \(count)개를 모두 여시겠습니까?", "", "열기")
        case .openTabs(let count): ("폴더 \(count)개를 각각 새 탭으로 여시겠습니까?", "", "열기")
        case .fullDiskAccess(let place):
            ("\(place)을(를) 볼 권한이 없습니다.",
             "시스템 설정의 ‘전체 디스크 접근 권한’에서 IHateFinder를 켜고 앱을 다시 실행하십시오. 지금 설정을 여시겠습니까?", "설정 열기")
        case .emptyTrash(let count):
            ("휴지통에 있는 항목 \(count)개를 영구히 지우시겠습니까?", "숨김 항목과 다른 디스크, iCloud Drive에서 버린 항목을 포함한 개수입니다. 지운 항목은 되돌릴 수 없습니다.", "비우기")
        case .deleteForever(let name): ("\(name)을(를) 영구히 지우시겠습니까?", "지운 항목은 되돌릴 수 없습니다.", "영구히 지우기")
        case .unlock(let name): ("\(name)은(는) 잠긴 항목입니다. 잠금을 풀고 계속하시겠습니까?", "", "잠금 풀고 계속")
        case let .changeType(old, new):
            ("확장자를 \(Self.quoted(old))에서 \(Self.quoted(new))(으)로 바꾸시겠습니까?", "바꾸면 파일이 다른 앱에서 열리거나 열리지 않을 수 있습니다.", "바꾸기")
        }
    }

    private static func quoted(_ type: String) -> String { type.isEmpty ? "‘없음’" : "‘.\(type)’" }

    /// Deleted items are gone for good, so Return does not stand for that.
    private var deletes: Bool {
        switch self {
        case .emptyTrash, .deleteForever: true
        default: false
        }
    }

    /// Return accepts, except when that would delete. Esc always declines.
    @MainActor
    func dialog() -> NSAlert {
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (question.message, question.info)
        let accept = alert.addButton(withTitle: question.action)
        alert.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
        if deletes {
            alert.alertStyle = .critical
            accept.hasDestructiveAction = true
            accept.keyEquivalent = ""
        }
        return alert
    }
}

/// Questions and reports come up as sheets. Those of an operation come at any time, and the system brings their window forward and gives them the keys.
extension BrowserWindowController {
    /// `asked` is when someone asked for what this is about. Without it, this is the answer to what they did just now.
    func alert(_ message: String, details: String? = nil, since asked: TimeInterval = .infinity, offer: (title: String, action: () -> Void)? = nil) {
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
        callForAttention()
        let report = Shared.Report(dialog: alert) { if $0 == .alertSecondButtonReturn { offer?.action() } }
        // What comes with details is about files, and whoever quits before it could be said still has to know.
        if details != nil { shared.keep(report) }
        whenFree(since: asked) { [self] in
            // How something went is still worth knowing when its tab was closed right after it. Without any window the app is about to end.
            guard let place = isClosed ? inFront ?? open.first : self, details == nil || shared.takeReport(alert) != nil else { return }
            place.begin(alert, then: report.answer)
        }
    }

    /// Says at once why the tab cannot go. That would otherwise wait for the end of a name that is being edited.
    func refuse(_ message: String) {
        window?.makeFirstResponder(focused.list)
        alert(message)
    }

    /// The icon in the Dock says that something is waiting.
    func callForAttention() {
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }

    func begin(_ dialog: NSAlert, then answer: @escaping (NSApplication.ModalResponse) -> Void) {
        guard let window, !isClosed else { return answer(.cancel) }
        window.tabGroup?.selectedWindow = window
        if window.isMiniaturized { window.deminiaturize(nil) }
        dialog.beginSheetModal(for: window, completionHandler: answer)
    }

    /// The windows from front to back, without the sheets and bubbles that belong to them. Those in the Dock count as well.
    private var open: [BrowserWindowController] {
        let windows = (NSApp.orderedWindows + NSApp.windows).compactMap { $0.windowController as? BrowserWindowController }
        return windows.filter { !$0.isClosed && $0.shared === shared }
    }

    /// The first of those on screen.
    private var inFront: BrowserWindowController? { open.first { $0.window?.isVisible == true } }

    /// Does `show` as soon as it is not in the way. What comes up by itself must not take the keys meant for a name, be answered by a Return
    /// that was for something else, or change the window under an open menu.
    func whenFree(since asked: TimeInterval = .infinity, _ show: @escaping @MainActor () -> Void) {
        guard isInUse(since: asked) else { return show() }
        // Not on the main queue: that would stand still while a dialog is open.
        RunLoop.main.add(Timer(timeInterval: 0.1, repeats: false) { _ in MainActor.assumeIsolated { self.whenFree(since: asked, show) } }, forMode: .default)
    }

    private func isInUse(since asked: TimeInterval) -> Bool {
        // The window the keys go to, or would go to if no other app had them.
        let front = NSApp.keyWindow?.sheetParent ?? NSApp.keyWindow ?? inFront?.window
        let isNaming = (front?.windowController as? BrowserWindowController).map { $0.left.isRenaming || $0.right.isRenaming } == true
        // Who presses keys after they asked for it is doing something else by now, and a short rest ends that. The cursor can stay in a field for hours.
        let isTyping = shared.lastKey > asked && ProcessInfo.processInfo.systemUptime - shared.lastKey < 2
        return isNaming || isTyping || NSApp.isTracking || [front, window].contains { $0?.attachedSheet != nil }
    }
}

extension NSApplication {
    /// Whether a menu is open, a mouse button down or a dialog up. While there is one the app runs in another mode.
    var isTracking: Bool {
        let mode = RunLoop.main.currentMode
        return (mode != nil && mode != .default) || (isActive && NSEvent.pressedMouseButtons != 0)
    }
}
