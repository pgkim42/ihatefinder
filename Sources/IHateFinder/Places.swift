import AppKit
import IHateFinderCore

/// The sidebar's places: opening them, ejecting disks, and taking drops.
extension BrowserWindowController: NSMenuDelegate {
    func connectSidebar() {
        tree.ops = left.session.ops
        tree.onNavigate = { [weak self] url in
            guard let self else { return }
            if url.path == tree.ops.trashFolder.path { openTrash() } else { open(url) }
            // NSOutlineView finishes tracking a click after sending its action.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window?.firstResponder === self.tree.outline else { return }
                self.window?.makeFirstResponder(self.focused.table)
            }
        }
        tree.onEject = { [weak self] in self?.eject($0) }
        tree.onDrop = { [weak self] drop in
            switch drop {
            case let .files(urls, folder, move): self?.transfer(urls, to: folder, move: move)
            case let .favorites(urls, index): self?.placeFavorites(urls, at: index)
            }
        }
        let menu = Self.menu(["즐겨찾기 열기": #selector(openFavorite), "즐겨찾기에서 제거": #selector(removeFavorite),
                              "즐겨찾기 위로 이동": #selector(moveFavoriteUp), "즐겨찾기 아래로 이동": #selector(moveFavoriteDown),
                              "꺼내기": #selector(ejectDisk(_:))],
                             order: ["즐겨찾기 열기", "즐겨찾기에서 제거", "즐겨찾기 위로 이동", "즐겨찾기 아래로 이동", "꺼내기"])
        menu.delegate = self
        tree.outline.menu = menu
    }

    /// Favorites and disks share the sidebar menu; each shows only its own commands.
    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items {
            item.isHidden = tree.clickedFolder(item.action == #selector(ejectDisk(_:)) ? .ejectable : .favorite) == nil
        }
    }

    @objc func refreshPlaces() {
        let places = [("홈", home, "house"), ("데스크탑", home.appendingPathComponent("Desktop"), "desktopcomputer"),
                      ("문서", home.appendingPathComponent("Documents"), "doc.text"),
                      ("다운로드", home.appendingPathComponent("Downloads"), "arrow.down.circle"),
                      ("응용 프로그램", URL(fileURLWithPath: "/Applications"), "square.grid.2x2"),
                      ("휴지통", tree.ops.trashFolder, "trash")]
        let disks = Self.disks()
        tree.setSections([("즐겨찾기", favorites.map { ($0.lastPathComponent.isEmpty ? $0.path : $0.lastPathComponent, $0, "star", .favorite) }),
                          ("위치", places.map { ($0.0, $0.1, $0.2, .folder) })] + (disks.isEmpty ? [] : [("디스크", disks)]))
        tree.updateStorage()
        tree.highlight(focused.session.url)
    }

    private static func disks() -> [(title: String, url: URL, symbol: String, role: TreeNode.Role)] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsBrowsableKey, .volumeIsEjectableKey, .volumeIsRemovableKey,
                                      .volumeIsInternalKey, .volumeIsLocalKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? [])
            .filter { $0.path == "/" || $0.path.hasPrefix("/Volumes/") }
            .compactMap { volume in
                let values = try? volume.resourceValues(forKeys: Set(keys))
                guard values?.volumeIsBrowsable != false else { return nil }
                let detachable = [values?.volumeIsEjectable, values?.volumeIsRemovable].contains(true)
                    || [values?.volumeIsInternal, values?.volumeIsLocal].contains(false)
                let ejectable = volume.path != "/" && detachable
                return (values?.volumeName ?? volume.lastPathComponent, volume, ejectable ? "externaldrive" : "internaldrive",
                        ejectable ? .ejectable : .folder)
            }
    }

    // MARK: Disks

    @objc func ejectDisk(_ sender: NSMenuItem) {
        (sender.representedObject as? URL).map(eject)
    }

    func eject(_ volume: URL) {
        guard !busy else { return alert("파일 작업이 진행 중입니다. 완료하거나 취소한 뒤 디스크를 꺼내십시오.") }
        guard ejecting.insert(volume).inserted else { return }
        footer.stringValue = "‘\(volume.lastPathComponent)’을(를) 꺼내는 중…"
        unmount(volume) { [weak self] problem in
            guard let self else { return }
            ejecting.remove(volume)
            paneChanged(focused)
            if let problem { alert("‘\(volume.lastPathComponent)’을(를) 꺼내지 못했습니다.\n\(problem)") }
        }
    }

    /// Unmounts every volume of the device. Never forces a disk that is in use.
    static func systemUnmount(_ volume: URL, then done: @escaping @MainActor @Sendable (String?) -> Void) {
        FileManager.default.unmountVolume(at: volume, options: [.allPartitionsAndEjectDisk, .withoutUI]) { error in
            let problem = error.map(unmountProblem)
            DispatchQueue.main.async { done(problem) }
        }
    }

    nonisolated private static func unmountProblem(_ error: Error) -> String {
        guard let pid = (error as NSError).userInfo[NSFileManagerUnmountDissentingProcessIdentifierErrorKey] as? Int else {
            return error.localizedDescription
        }
        // Command-line tools are not running applications, but the system knows their names.
        var name = [UInt8](repeating: 0, count: 256)
        let length = proc_name(pid_t(pid), &name, UInt32(name.count))
        let app = NSRunningApplication(processIdentifier: pid_t(pid))?.localizedName
            ?? String(bytes: name.prefix(Int(max(0, length))), encoding: .utf8) ?? ""
        return "\(error.localizedDescription)\n사용 중인 앱: \(app) (프로세스 \(pid))"
    }

    /// Any app can eject a disk; panes showing it have nowhere to stay.
    @objc func volumesChanged(_ notification: Notification) {
        if notification.name == NSWorkspace.didUnmountNotification, let volume = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
            for pane in [left, right] where (pane.session.url.path + "/").hasPrefix(volume.path + "/") { pane.navigate(to: home) }
        }
        refreshPlaces()
    }

    // MARK: Trash

    /// macOS hides the Trash from apps without Full Disk Access, so try reading it before leaving the current folder.
    func openTrash() {
        let trash = tree.ops.trashFolder
        background({ _ = try FileManager.default.contentsOfDirectory(atPath: trash.path) }, then: { [weak self] result in
            guard let self else { return }
            guard case .failure(let error) = result else { return open(trash) }
            paneChanged(focused)
            guard (error as? CocoaError)?.code == .fileReadNoPermission else {
                return alert("휴지통을 읽지 못했습니다.\n\(error.localizedDescription)")
            }
            let request = """
                휴지통을 볼 권한이 없습니다.
                시스템 설정의 ‘전체 디스크 접근 권한’에서 IHateFinder를 켜고 앱을 다시 실행하십시오. 지금 설정을 여시겠습니까?
                """
            if confirm(request) { launch(.fullDiskAccess) }
        })
    }

    // MARK: Favorites

    /// Puts folders at a position among the favorites; ones already there move.
    func placeFavorites(_ urls: [URL], at index: Int) {
        let placed = urls.map { URL(fileURLWithPath: $0.path, isDirectory: true).standardizedFileURL }
        let others = { (url: URL) in !placed.contains(url) }
        setFavorites(favorites.prefix(index).filter(others) + placed + favorites.dropFirst(index).filter(others))
    }
}
