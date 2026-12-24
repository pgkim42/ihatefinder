import AppKit

/// The menu bar. Commands go to the first responder that takes them; the window controller answers for most.
/// Every command of the context menus is here too, so that each can be found by name and be given a key in System Settings.
extension AppDelegate {
    private typealias Browser = BrowserWindowController

    /// One line of a menu; a line between groups when it has no title.
    struct Entry {
        let title: String
        var action: Selector?
        var key = ""
        var modifiers: NSEvent.ModifierFlags = []
        /// Filled when it opens.
        var submenu: String?

        init(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) {
            (self.title, self.action, self.key, self.modifiers) = (title, action, key, key.isEmpty ? [] : modifiers)
        }

        init(submenu: String) {
            (title, self.submenu) = (submenu, submenu)
        }

        private init() { title = "" }

        static let line = Entry()
    }

    static let services = "서비스"
    private static let menus: [(title: String, entries: [Entry])] = [
        ("IHateFinder", appEntries), ("파일", fileEntries), ("편집", editEntries), ("이동", goEntries), ("보기", viewEntries), ("창", windowEntries),
    ]

    private static let appEntries: [Entry] = [
        .init("IHateFinder에 관하여", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), .line,
        .init(submenu: "터미널로 쓸 앱"), .init(submenu: services), .line,
        .init("IHateFinder 가리기", #selector(NSApplication.hide(_:)), "h"),
        .init("다른 앱 가리기", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
        .init("모두 보기", #selector(NSApplication.unhideAllApplications(_:))), .line,
        .init("IHateFinder 종료", #selector(NSApplication.terminate(_:)), "q"),
    ]

    private static let fileEntries: [Entry] = [
        .init("새 창", #selector(newWindow(_:)), "n"), .init("새 탭", #selector(NSResponder.newWindowForTab(_:)), "t"),
        .init("새 폴더", #selector(Browser.newFolder(_:)), "n", [.command, .shift]),
        .init("새 텍스트 파일", #selector(Browser.newTextFile(_:)), "n", [.command, .option]),
        .init("선택 항목으로 새 폴더", #selector(Browser.groupSelection), "n", [.command, .control]), .line,
        .init("열기", #selector(Browser.openSelection), "o"), .init(submenu: "다른 앱으로 열기"),
        .init("새 탭에서 열기", #selector(Browser.openInNewTab(_:))), .init("새 창에서 열기", #selector(Browser.openInNewWindow(_:))),
        .init("패키지 내용 보기", #selector(Browser.showContents)), .init("터미널에서 열기", #selector(Browser.openInTerminal(_:))),
        .init("Finder에서 열기", #selector(Browser.openInFinder(_:))), .line,
        .init("정보 보기", #selector(Browser.showInfo(_:)), "i"), .init("이름 바꾸기 (F2)", #selector(Browser.beginRename)),
        .init("복제", #selector(Browser.duplicate), "d"), .init("바로가기 만들기", #selector(Browser.makeLinks)),
        .init("압축", #selector(Browser.compress)), .init("압축 풀기", #selector(Browser.extractSelection)), .line,
        .init("현재 폴더를 즐겨찾기에 추가", #selector(Browser.addFavorite(_:))), .init("공유…", #selector(Browser.share)),
        .init("AirDrop으로 보내기", #selector(Browser.airDrop)), .init("지금 내려받기", #selector(Browser.download)),
        .init("내려받은 항목 제거", #selector(Browser.evict)), .line,
        .init("휴지통으로 옮기기 (Delete)", #selector(Browser.trash)), .init("원래 위치로 되돌리기", #selector(Browser.putBack)),
        .init("영구히 지우기… (Delete)", #selector(Browser.deleteForever)), .init("휴지통 비우기…", #selector(Browser.emptyTrash), "\u{8}", [.command, .shift]),
    ]

    private static let editEntries: [Entry] = [
        .init("실행 취소", #selector(FileTableView.undo(_:)), "z"), .init("다시 실행", #selector(FileTableView.redo(_:)), "z", [.command, .shift]), .line,
        .init("잘라두기", #selector(Browser.cut(_:)), "x"), .init("복사", #selector(Browser.copy(_:)), "c"), .init("붙여넣기", #selector(Browser.paste(_:)), "v"),
        .init("경로 복사", #selector(Browser.copyPath(_:)), "c", [.command, .shift]), .line,
        .init("반대쪽으로 복사 (F5, Option-5)", #selector(Browser.copyToOther)),
        .init("반대쪽으로 이동 (F6, Option-6)", #selector(Browser.moveToOther)), .line,
        .init("모두 선택", #selector(NSText.selectAll(_:)), "a"), .init("선택 해제", #selector(Browser.deselect), "a", [.command, .shift]),
        .init("선택 반전", #selector(Browser.invertSelection), "a", [.command, .option]), .line,
        .init("이 폴더에서 이름 거르기", #selector(Browser.find), "f"), .init("하위 폴더에서 이름 검색", #selector(Browser.search), "f", [.command, .shift]),
        .init("내 Mac에서 검색", #selector(Browser.searchMac), "f", [.command, .option]),
    ]

    private static let goEntries: [Entry] = [
        .init("뒤로", #selector(Browser.goBack), "["), .init("앞으로", #selector(Browser.goForward), "]"), .init("위", #selector(Browser.goUp), "\u{F700}"),
        .init("경로 편집", #selector(Browser.focusPath), "l"), .init("원본 위치 보기", #selector(Browser.revealOriginal), "r", [.command, .option]), .line,
        .init("홈", #selector(Browser.goHome), "h", [.command, .shift]), .init("데스크탑", #selector(Browser.goToDesktop), "d", [.command, .shift]),
        .init("문서", #selector(Browser.goToDocuments), "o", [.command, .shift]), .init("다운로드", #selector(Browser.goToDownloads), "l", [.command, .option]),
        .init("응용 프로그램", #selector(Browser.goToApplications), "u", [.command, .shift]), .init("휴지통", #selector(Browser.openTrash)),
        .init(submenu: "최근 폴더"), .line,
        .init("서버에 연결…", #selector(Browser.connectToServer), "k"),
        .init("사이드바에서 현재 폴더 보기 (Control-Shift-E)", #selector(Browser.showSidebarFolder)),
    ]

    private static let viewEntries: [Entry] = [
        .init("미리보기 (Space)", #selector(Browser.preview), "y"), .init("새로 고침", #selector(Browser.refresh), "r"), .line,
        .init("격자 보기", #selector(Browser.toggleGrid)), .init(submenu: "보기 크기"), .init("그림 크게", #selector(Browser.zoomIn), "+"),
        .init("그림 작게", #selector(Browser.zoomOut), "-"), .init(submenu: "정렬 기준"), .init(submenu: "열"), .line,
        .init("숨김 파일", #selector(Browser.toggleHidden), ".", [.command, .shift]), .init("양쪽 창", #selector(Browser.toggleDual)),
        .init("미리보기 패널 (Option-P)", #selector(Browser.toggleInspector)), .init("사이드바", #selector(Browser.toggleSidebar), "s", [.command, .control]),
        .init("사이드바가 현재 폴더 따라가기", #selector(Browser.toggleSidebarFollows)), .line,
        .init("전체 화면", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
    ]

    private static let windowEntries: [Entry] = [
        .init("최소화", #selector(NSWindow.performMiniaturize(_:)), "m"), .init("확대/축소", #selector(NSWindow.performZoom(_:))), .line,
        .init("탭 닫기", #selector(Browser.closeTab(_:)), "w"), .init("창 닫기", #selector(Browser.closeWindow(_:)), "w", [.command, .shift]),
        .init("닫은 탭 다시 열기", #selector(reopenTab(_:)), "t", [.command, .shift]), .line,
        .init("다음 탭", #selector(NSWindow.selectNextTab(_:)), "]", [.command, .shift]),
        .init("이전 탭", #selector(NSWindow.selectPreviousTab(_:)), "[", [.command, .shift]),
        .init("탭을 새 창으로 옮기기", #selector(NSWindow.moveTabToNewWindow(_:))), .init("모든 창 합치기", #selector(NSWindow.mergeAllWindows(_:))),
    ]

    static func mainMenu(target: AppDelegate) -> NSMenu {
        let bar = NSMenu()
        for (title, entries) in menus {
            let menu = NSMenu(title: title)
            entries.map { item($0, target) }.forEach(menu.addItem)
            bar.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
        }
        return bar
    }

    private static func item(_ entry: Entry, _ target: AppDelegate) -> NSMenuItem {
        guard !entry.title.isEmpty else { return .separator() }
        let item = NSMenuItem(title: entry.title, action: entry.action, keyEquivalent: entry.key)
        item.keyEquivalentModifierMask = entry.modifiers
        // These work without a window too.
        if entry.action.map([#selector(newWindow(_:)), #selector(reopenTab(_:))].contains) == true { item.target = target }
        if let submenu = entry.submenu {
            let menu = NSMenu(title: submenu)
            if submenu != services { menu.delegate = target }
            item.submenu = menu
        }
        return item
    }
}

/// The submenus that are put together when they open.
extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        typealias Browser = BrowserWindowController
        switch menu.title {
        case "다른 앱으로 열기": active?.fillOpenWith(menu)
        case "보기 크기": Browser.fill(menu, Array(Browser.viewItems.prefix(1)))
        case "정렬 기준": Browser.fill(menu, Browser.sortItems)
        case "열": Browser.fill(menu, Browser.columnItems)
        case "최근 폴더": Browser.fill(menu, [recentItems()])
        case "터미널로 쓸 앱": Browser.fill(menu, [terminalItems()])
        default: break
        }
    }

    private func recentItems() -> [NSMenuItem] {
        let folders = shared.settings.current.recentFolders.prefix(20).map { URL(fileURLWithPath: $0, isDirectory: true) }
        guard !folders.isEmpty else { return [BrowserWindowController.item("없음", nil)] }
        return folders.map { folder in
            let item = BrowserWindowController.item(ops.name(of: folder), #selector(BrowserWindowController.openPlace(_:)), folder)
            item.toolTip = folder.path
            return item
        }
    }

    // MARK: The terminal

    private static let terminals = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "com.cmuxterm.app", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
        "com.github.wez.wezterm", "org.alacritty",
    ]

    private func terminalItems() -> [NSMenuItem] {
        Self.terminals.compactMap { identifier in
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else { return nil }
            let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
            let item = BrowserWindowController.item(name, #selector(chooseTerminal(_:)), identifier)
            item.target = self
            item.state = shared.settings.current.terminal == identifier ? .on : .off
            return item
        }
    }

    @objc func chooseTerminal(_ sender: NSMenuItem) {
        guard let identifier = sender.representedObject as? String else { return }
        shared.settings.change { $0.terminal = identifier }
    }
}
