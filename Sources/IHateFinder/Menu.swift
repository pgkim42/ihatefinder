import AppKit

/// The menu bar. Commands go to the first responder that takes them; the window controller answers for most.
extension AppDelegate {
    private typealias Browser = BrowserWindowController
    private typealias Entry = (title: String, action: Selector?, key: String, modifiers: NSEvent.ModifierFlags)

    private static let menus: [(title: String, entries: [Entry])] = [
        ("IHateFinder", appEntries), ("파일", fileEntries), ("편집", editEntries), ("이동", goEntries), ("보기", viewEntries), ("창", windowEntries),
    ]
    private static let separator: Entry = ("", nil, "", [])

    private static let appEntries: [Entry] = [
        ("IHateFinder 종료", #selector(NSApplication.terminate(_:)), "q", .command),
    ]

    private static let fileEntries: [Entry] = [
        ("새 창", #selector(newWindow(_:)), "n", .command),
        ("새 탭", #selector(NSResponder.newWindowForTab(_:)), "t", .command), ("새 폴더", #selector(Browser.newFolder), "n", [.command, .shift]),
        ("새 텍스트 파일", #selector(Browser.newTextFile), "n", [.command, .option]),
        ("현재 폴더를 즐겨찾기에 추가", #selector(Browser.addFavorite), "", []), separator,
        ("공유…", #selector(Browser.share), "", []), ("AirDrop으로 보내기", #selector(Browser.airDrop), "", []), separator,
        ("휴지통 비우기…", #selector(Browser.emptyTrash), "\u{8}", [.command, .shift]),
    ]

    private static let editEntries: [Entry] = [
        ("실행 취소", #selector(FileTableView.undo(_:)), "z", .command), ("다시 실행", #selector(FileTableView.redo(_:)), "z", [.command, .shift]), separator,
        ("잘라두기", #selector(Browser.cut(_:)), "x", .command), ("복사", #selector(Browser.copy(_:)), "c", .command),
        ("붙여넣기", #selector(Browser.paste(_:)), "v", .command), separator,
        ("반대쪽으로 복사 (F5)", #selector(Browser.copyToOther), "", []), ("반대쪽으로 이동 (F6)", #selector(Browser.moveToOther), "", []),
        separator, ("모두 선택", #selector(NSText.selectAll(_:)), "a", .command), ("이름 바꾸기", #selector(Browser.beginRename), "", []),
        ("이 폴더에서 이름 거르기", #selector(Browser.find), "f", .command),
        ("하위 폴더에서 이름 검색", #selector(Browser.search), "f", [.command, .shift]),
        ("내 Mac에서 검색", #selector(Browser.searchMac), "f", [.command, .option]),
    ]

    private static let goEntries: [Entry] = [
        ("뒤로", #selector(Browser.goBack), "[", .command), ("앞으로", #selector(Browser.goForward), "]", .command),
        ("위", #selector(Browser.goUp), "\u{F700}", .command), ("경로 편집", #selector(Browser.focusPath), "l", .command),
    ]

    private static let viewEntries: [Entry] = [
        ("미리보기 (Space)", #selector(Browser.preview), "y", .command), ("새로 고침", #selector(Browser.refresh), "r", .command),
        ("숨김 파일", #selector(Browser.toggleHidden), ".", [.command, .shift]), ("양쪽 창", #selector(Browser.toggleDual), "", []),
        ("미리보기 패널", #selector(Browser.toggleInspector), "", []), ("격자 보기", #selector(Browser.toggleGrid), "", []), separator,
        ("이름으로 정렬", #selector(Browser.sortByName), "", []), ("수정한 날짜로 정렬", #selector(Browser.sortByModified), "", []),
        ("종류로 정렬", #selector(Browser.sortByKind), "", []), ("크기로 정렬", #selector(Browser.sortBySize), "", []),
    ]

    private static let windowEntries: [Entry] = [
        ("탭 닫기", #selector(Browser.closeTab(_:)), "w", .command),
        ("창 닫기", #selector(Browser.closeWindow(_:)), "w", [.command, .shift]), separator,
        ("다음 탭", #selector(NSWindow.selectNextTab(_:)), "]", [.command, .shift]),
        ("이전 탭", #selector(NSWindow.selectPreviousTab(_:)), "[", [.command, .shift]),
        ("탭을 새 창으로 옮기기", #selector(NSWindow.moveTabToNewWindow(_:)), "", []),
        ("모든 창 합치기", #selector(NSWindow.mergeAllWindows(_:)), "", []),
    ]

    static func mainMenu(target: AppDelegate) -> NSMenu {
        let bar = NSMenu()
        for (title, entries) in menus {
            let menu = NSMenu(title: title)
            for entry in entries {
                let item = entry.action == nil ? NSMenuItem.separator() : NSMenuItem(title: entry.title, action: entry.action, keyEquivalent: entry.key)
                item.keyEquivalentModifierMask = entry.modifiers
                if entry.action == #selector(newWindow(_:)) { item.target = target }
                menu.addItem(item)
            }
            bar.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
        }
        return bar
    }
}
