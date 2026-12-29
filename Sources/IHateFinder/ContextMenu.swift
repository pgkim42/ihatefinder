import AppKit
import IHateFinderCore

/// The menus under the pointer, put together for what they open on. Their items reach the window controller through the responder chain.
extension BrowserWindowController {
    static func item(_ title: String, _ action: Selector?, _ object: Any? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.representedObject = object
        return item
    }

    static func submenu(_ title: String, _ groups: [[NSMenuItem]]) -> NSMenuItem {
        let item = item(title, nil)
        let menu = NSMenu(title: title)
        fill(menu, groups)
        item.submenu = menu
        return item
    }

    /// Lines separate the groups; empty ones leave no trace.
    static func fill(_ menu: NSMenu, _ groups: [[NSMenuItem]]) {
        menu.removeAllItems()
        for group in groups where !group.isEmpty {
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            group.forEach(menu.addItem)
        }
    }

    // MARK: The list

    /// For the selected items, or for the open folder when the menu opened on empty space.
    func listMenu(onItems: Bool) -> [[NSMenuItem]] {
        guard onItems else { return folderMenu() }
        // A full list has no empty space to click on.
        let making = facts.contains(.folder) ? [[makingItem]] : []
        return focused.isInTrash ? trashedMenu() : openingItems() + changingItems() + making + [aboutItems(), sharingItems()]
    }

    private var chosenFolder: URL? {
        let selection = focused.selection
        return selection.count == 1 && selection[0].isDirectory ? selection[0].url : nil
    }

    private func openingItems() -> [[NSMenuItem]] {
        let state = facts
        var items = [Self.item("열기", #selector(openSelection))]
        if state.contains(.foldersOnly) {
            items += [Self.item("새 탭에서 열기", #selector(openInNewTab(_:))), Self.item("새 창에서 열기", #selector(openInNewWindow(_:)))]
            if state.isSuperset(of: [.dual, .single]) { items.append(Self.item("반대쪽 창에서 열기", #selector(openInOther))) }
        }
        if state.contains(.package) { items.append(Self.item("패키지 내용 보기", #selector(showContents))) }
        let openWith = Self.submenu("다른 앱으로 열기", [])
        openWith.submenu?.delegate = focused
        return [items + [openWith, Self.item("미리보기 (Space)", #selector(preview))]]
    }

    private func changingItems() -> [[NSMenuItem]] {
        let state = facts
        // Someone who right-clicks a folder and pastes means that folder.
        let paste = chosenFolder.map { Self.item("‘\($0.lastPathComponent)’에 붙여넣기", #selector(paste(_:)), $0) } ?? Self.item("붙여넣기", #selector(paste(_:)))
        let pack = state.contains(.archives) ? [Self.item("압축 풀기", #selector(extractSelection))] : []
        return [
            [Self.item("잘라두기", #selector(cut(_:))), Self.item("복사", #selector(copy(_:))), paste] + acrossItems,
            [Self.item("이름 바꾸기 (F2)", #selector(beginRename)), Self.item("휴지통으로 옮기기 (Delete)", #selector(trash))],
            [Self.item("복제", #selector(duplicate)), Self.item("바로가기 만들기", #selector(makeLinks)), Self.item("선택 항목으로 새 폴더", #selector(groupSelection))]
                + pack + [Self.item("압축", #selector(compress))],
        ]
    }

    private var acrossItems: [NSMenuItem] {
        guard dual else { return [] }
        return [Self.item("반대쪽으로 복사 (F5, Option-5)", #selector(copyToOther)), Self.item("반대쪽으로 이동 (F6, Option-6)", #selector(moveToOther))]
    }

    private func aboutItems() -> [NSMenuItem] {
        let state = facts
        var items = [Self.item("경로 복사", #selector(copyPath(_:))), Self.item("정보 보기", #selector(showInfo(_:)))]
        if state.isSuperset(of: [.elsewhere, .single]) {
            items.append(Self.item(focused.isSearching ? "원래 폴더에서 보기" : "원본 위치 보기", #selector(revealOriginal)))
        }
        items.append(Self.item("터미널에서 열기", #selector(openInTerminal(_:))))
        if state.contains(.foldersOnly) { items.append(Self.item("즐겨찾기에 추가", #selector(addFavorite(_:)))) }
        return items
    }

    private func sharingItems() -> [NSMenuItem] {
        let state = facts
        return [Self.item("공유…", #selector(share)), Self.item("AirDrop으로 보내기", #selector(airDrop))]
            + (state.contains(.remote) ? [Self.item("지금 내려받기", #selector(download))] : [])
            + (state.contains(.downloaded) ? [Self.item("내려받은 항목 제거", #selector(evict))] : [])
    }

    private func trashedMenu() -> [[NSMenuItem]] {
        [[Self.item("열기", #selector(openSelection)), Self.item("미리보기 (Space)", #selector(preview))],
         [Self.item("원래 위치로 되돌리기", #selector(putBack)), Self.item("잘라두기", #selector(cut(_:))), Self.item("복사", #selector(copy(_:)))] + acrossItems,
         [Self.item("영구히 지우기… (Delete)", #selector(deleteForever))],
         [Self.item("경로 복사", #selector(copyPath(_:))), Self.item("정보 보기", #selector(showInfo(_:)))]]
    }

    private func folderMenu() -> [[NSMenuItem]] {
        let looks = [Self.submenu("보기", Self.viewItems), Self.submenu("정렬 기준", Self.sortItems), Self.item("새로 고침", #selector(refresh))]
        guard !focused.isInTrash else { return [looks, [Self.item("휴지통 비우기…", #selector(emptyTrash))]] }
        return [
            looks, [Self.item("붙여넣기", #selector(paste(_:)))], [makingItem],
            [Self.item("터미널에서 열기", #selector(openInTerminal(_:))), Self.item("경로 복사", #selector(copyPath(_:))), Self.item("정보 보기", #selector(showInfo(_:))),
             Self.item("현재 폴더를 즐겨찾기에 추가", #selector(addFavorite(_:)))],
        ]
    }

    // MARK: Shared submenus

    private var makingItem: NSMenuItem {
        Self.submenu("새로 만들기", [
            [Self.item("폴더", #selector(newFolder(_:))), Self.item("텍스트 파일", #selector(newTextFile(_:)))],
            Self.templates().map { Self.item($0.deletingPathExtension().lastPathComponent, #selector(newFromTemplate(_:)), $0) },
            [Self.item("템플릿 폴더 열기", #selector(openTemplates))],
        ])
    }

    static var sortItems: [[NSMenuItem]] {
        [SortColumn.allCases.compactMap { column in sorts.first { $0.value == column }.map { item(column.title, $0.key) } },
         [item("오름차순", #selector(sortAscending)), item("내림차순", #selector(sortDescending))], [item("폴더를 항상 위에", #selector(toggleFoldersFirst))]]
    }

    static var viewItems: [[NSMenuItem]] {
        [[item("아주 큰 그림 (Control-Shift-1)", #selector(showHugePictures)), item("큰 그림 (Control-Shift-2)", #selector(showLargePictures)),
          item("보통 그림 (Control-Shift-3)", #selector(showMediumPictures)), item("작은 그림 (Control-Shift-4)", #selector(showSmallPictures)),
          item("자세히 (Control-Shift-6)", #selector(showList))],
         [item("숨김 파일", #selector(toggleHidden))]]
    }

    // MARK: The sidebar

    func sidebarMenu(_ folder: URL, _ role: TreeNode.Role) -> [[NSMenuItem]] {
        let open = Self.item(role == .favorite ? "즐겨찾기 열기" : "열기", #selector(openPlace(_:)), folder)
        guard folder.path != tree.ops.trashFolder.path else { return [[open], [Self.item("휴지통 비우기…", #selector(emptyTrash))]] }
        let own: [(String, Selector)] = switch role {
        case .favorite: [("즐겨찾기에서 제거", #selector(removeFavorite)), ("즐겨찾기 위로 이동", #selector(moveFavoriteUp)), ("즐겨찾기 아래로 이동", #selector(moveFavoriteDown))]
        case .ejectable: [("즐겨찾기에 추가", #selector(addFavorite(_:))), ("꺼내기", #selector(ejectDisk(_:)))]
        case .folder: [("즐겨찾기에 추가", #selector(addFavorite(_:)))]
        }
        let opening = [("새 탭에서 열기", #selector(openInNewTab(_:))), ("새 창에서 열기", #selector(openInNewWindow(_:)))]
        let using = [("‘\(folder.lastPathComponent)’에 붙여넣기", #selector(paste(_:))), ("새 폴더", #selector(newFolder(_:)))]
        let about = [("터미널에서 열기", #selector(openInTerminal(_:))), ("경로 복사", #selector(copyPath(_:))), ("정보 보기", #selector(showInfo(_:)))]
        return [[open]] + [opening, using, about, own].map { $0.map { Self.item($0.0, $0.1, folder) } }
    }

    @objc func openPlace(_ sender: NSMenuItem) { place(of: sender).map { tree.onNavigate?($0) } }

    // MARK: Templates

    /// Files and folders kept here are offered as new ones.
    static let templateFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/IHateFinder/Templates", isDirectory: true)

    static func templates() -> [URL] {
        let files = try? FileManager.default.contentsOfDirectory(at: templateFolder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        return (files ?? []).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    @objc func openTemplates() {
        do {
            try FileManager.default.createDirectory(at: Self.templateFolder, withIntermediateDirectories: true)
            open(Self.templateFolder)
        } catch {
            alert("템플릿 폴더를 만들지 못했습니다.\n\(error.localizedDescription)")
        }
    }
}

extension SortColumn {
    var title: String {
        switch self {
        case .name: "이름"
        case .modified: "수정한 날짜"
        case .created: "만든 날짜"
        case .added: "추가한 날짜"
        case .kind: "종류"
        case .size: "크기"
        }
    }
}
