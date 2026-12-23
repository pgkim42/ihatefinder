import AppKit
import IHateFinderCore

@main
@MainActor
enum IHateFinderApp {
    static func main() {
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        NSApp.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { NSApp.run() }
    }
}

/// What another app asked to show, with links resolved. A folder opens; a file or package is selected in its folder.
enum OpenRequest: Equatable {
    case folder(URL)
    case reveal(URL)
    case failure(String)

    /// The first item that exists decides; when none does, the first one is reported missing.
    init?(_ urls: [URL]) {
        guard let first = urls.first else { return nil }
        guard let url = urls.lazy.map({ $0.resolvingSymlinksInPath() }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            self = .failure("‘\(first.lastPathComponent)’을(를) 찾을 수 없습니다.\n\(first.path)")
            return
        }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        self = values?.isDirectory == true && values?.isPackage != true ? .folder(url) : .reveal(url)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let clipboard: FileClipboard
    let store: Store
    let ops: FileOps
    var browsers: [BrowserWindowController] = []
    /// The windows last written to the store.
    var saved: [WindowState] = []
    var savePending = false
    private var waiting: [OpenRequest] = []

    init(clipboard: FileClipboard = FileClipboard(), store: Store = Store(), ops: FileOps = FileOps(clone: true)) {
        self.clipboard = clipboard
        self.store = store
        self.ops = ops
    }

    var active: BrowserWindowController? {
        browsers.first { $0.window == NSApp.keyWindow } ?? browsers.first { $0.window == NSApp.mainWindow } ?? browsers.last
    }

    /// Registered early so a cold launch by "Show in Finder" is not lost.
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleReveal(_:reply:)),
                                                     forEventClass: AEEventClass(kAEMiscStandards), andEventID: AEEventID(kAEMakeObjectsVisible))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.mainMenu(target: self)
        restoreWindows()
        waiting.forEach { active?.handle($0) }
        waiting = []
        NSApp.activate()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        receive(urls)
    }

    @objc func handleReveal(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let list = event.paramDescriptor(forKeyword: keyDirectObject) else { return }
        let items = list.descriptorType == typeAEList ? (1...max(1, list.numberOfItems)).compactMap(list.atIndex) : [list]
        receive(items.compactMap { $0.fileURLValue ?? $0.coerce(toDescriptorType: typeFileURL)?.fileURLValue })
    }

    private func receive(_ urls: [URL]) {
        guard let request = OpenRequest(urls) else { return }
        if let active { active.handle(request) } else { waiting.append(request) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let busy = browsers.first(where: \.busy) else { return .terminateNow }
        busy.window?.makeKeyAndOrderFront(nil)
        busy.alert("파일 작업이 남아 있습니다. 작업을 완료하거나 취소한 뒤 다시 종료하십시오.")
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        save()
    }

    static func mainMenu(target: AppDelegate) -> NSMenu {
        typealias Browser = BrowserWindowController
        let up = "\u{F700}"
        let menus: [(String, [(String, Selector?, String, NSEvent.ModifierFlags)])] = [
            ("IHateFinder", [("IHateFinder 종료", #selector(NSApplication.terminate(_:)), "q", .command)]),
            ("파일", [("새 창", #selector(newWindow(_:)), "n", .command),
                     ("새 탭", #selector(NSResponder.newWindowForTab(_:)), "t", .command), ("새 폴더", #selector(Browser.newFolder), "n", [.command, .shift]),
                     ("새 텍스트 파일", #selector(Browser.newTextFile), "n", [.command, .option]),
                     ("현재 폴더를 즐겨찾기에 추가", #selector(Browser.addFavorite), "", []), ("", nil, "", []),
                     ("휴지통 비우기…", #selector(Browser.emptyTrash), "\u{8}", [.command, .shift])]),
            ("편집", [("실행 취소", Selector(("undo:")), "z", .command), ("다시 실행", Selector(("redo:")), "z", [.command, .shift]), ("", nil, "", []),
                     ("잘라두기", #selector(Browser.cut(_:)), "x", .command), ("복사", #selector(Browser.copy(_:)), "c", .command),
                     ("붙여넣기", #selector(Browser.paste(_:)), "v", .command), ("", nil, "", []),
                     ("반대쪽으로 복사 (F5)", #selector(Browser.copyToOther), "", []), ("반대쪽으로 이동 (F6)", #selector(Browser.moveToOther), "", []),
                     ("", nil, "", []), ("모두 선택", #selector(NSText.selectAll(_:)), "a", .command), ("이름 바꾸기", #selector(Browser.beginRename), "", []),
                     ("이 폴더에서 이름 거르기", #selector(Browser.find), "f", .command),
                     ("하위 폴더에서 이름 검색", #selector(Browser.search), "f", [.command, .shift])]),
            ("이동", [("뒤로", #selector(Browser.goBack), "[", .command), ("앞으로", #selector(Browser.goForward), "]", .command),
                     ("위", #selector(Browser.goUp), up, .command), ("경로 편집", #selector(Browser.focusPath), "l", .command)]),
            ("보기", [("미리보기 (Space)", #selector(Browser.preview), "y", .command), ("새로 고침", #selector(Browser.refresh), "r", .command),
                     ("숨김 파일", #selector(Browser.toggleHidden), ".", [.command, .shift]), ("양쪽 창", #selector(Browser.toggleDual), "", []),
                     ("미리보기 패널", #selector(Browser.toggleInspector), "", []), ("축소판 보기", #selector(Browser.toggleThumbnails), "", [])]),
            ("창", [("탭 닫기", #selector(Browser.closeTab(_:)), "w", .command),
                   ("창 닫기", #selector(Browser.closeWindow(_:)), "w", [.command, .shift]), ("", nil, "", []),
                   ("다음 탭", #selector(NSWindow.selectNextTab(_:)), "]", [.command, .shift]),
                   ("이전 탭", #selector(NSWindow.selectPreviousTab(_:)), "[", [.command, .shift]),
                   ("탭을 새 창으로 옮기기", #selector(NSWindow.moveTabToNewWindow(_:)), "", []),
                   ("모든 창 합치기", #selector(NSWindow.mergeAllWindows(_:)), "", [])]),
        ]
        let bar = NSMenu()
        for (title, items) in menus {
            let menu = NSMenu(title: title)
            for (name, action, key, modifiers) in items {
                let item = action == nil ? NSMenuItem.separator() : NSMenuItem(title: name, action: action, keyEquivalent: key)
                item.keyEquivalentModifierMask = modifiers
                if action == #selector(newWindow(_:)) { item.target = target }
                menu.addItem(item)
            }
            bar.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
        }
        return bar
    }
}
