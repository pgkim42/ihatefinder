import AppKit
import IHateFinderCore

/// The sidebar's places: opening them, ejecting disks, and taking drops.
extension BrowserWindowController: NSMenuDelegate {
    func connectSidebar() {
        tree.ops = left.session.ops
        tree.onNavigate = { [weak self] url in
            guard let self else { return }
            switch url.path {
            case tree.ops.trashFolder.path: openTrash()
            case tree.ops.cloudDrive?.path: openCloudDrive(url)
            default: open(url)
            }
            // NSOutlineView finishes tracking a click after sending its action.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window?.firstResponder === self.tree.outline else { return }
                self.window?.makeFirstResponder(self.focused.list)
            }
        }
        tree.onEject = { [weak self] in self?.eject($0) }
        tree.onDrop = { [weak self] drop in
            switch drop {
            case let .files(urls, folder, move): self?.transfer(urls, to: folder, move: move)
            case let .favorites(urls, index): self?.placeFavorites(urls, at: index)
            }
        }
        let menu = Self.menu(["즐겨찾기 열기": #selector(openFavorite), "새 탭에서 열기": #selector(openInNewTab(_:)),
                              "즐겨찾기에서 제거": #selector(removeFavorite), "즐겨찾기 위로 이동": #selector(moveFavoriteUp),
                              "즐겨찾기 아래로 이동": #selector(moveFavoriteDown), "꺼내기": #selector(ejectDisk(_:)), "휴지통 비우기…": #selector(emptyTrash)],
                             order: ["즐겨찾기 열기", "새 탭에서 열기", "즐겨찾기에서 제거", "즐겨찾기 위로 이동", "즐겨찾기 아래로 이동", "꺼내기", "휴지통 비우기…"])
        menu.delegate = self
        tree.outline.menu = menu
    }

    /// Every sidebar row shares one menu; each shows only its own commands.
    func menuNeedsUpdate(_ menu: NSMenu) {
        let isTrash = tree.clickedFolder()?.path == tree.ops.trashFolder.path
        for item in menu.items {
            item.isHidden = switch item.action {
            case #selector(ejectDisk(_:)): tree.clickedFolder(.ejectable) == nil
            case #selector(openInNewTab(_:)): tree.clickedFolder() == nil || isTrash
            case #selector(emptyTrash): !isTrash
            default: tree.clickedFolder(.favorite) == nil
            }
        }
    }

    @objc func refreshPlaces() {
        let cloud = tree.ops.cloudDrive.map { [("iCloud Drive", $0, "icloud")] } ?? []
        let places = [("홈", home, "house")] + cloud + [("데스크탑", home.appendingPathComponent("Desktop"), "desktopcomputer"),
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
        guard !busy else { return alert("파일 작업이 남아 있습니다. 완료하거나 취소한 뒤 디스크를 꺼내십시오.") }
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

    func openTrash() {
        readProtected("휴지통", { try $0.trashedItems() }, then: { [weak self] _ in
            guard let self else { return }
            open(tree.ops.trashFolder)
        })
    }

    private func openCloudDrive(_ drive: URL) {
        readProtected("iCloud Drive", { _ in try FileManager.default.contentsOfDirectory(atPath: drive.path) }, then: { [weak self] _ in self?.open(drive) })
    }

    /// Counts first, then deletes only what was counted.
    @objc func emptyTrash() {
        readProtected("휴지통", { try $0.trashedItems() }, then: { [weak self] items in
            guard let self else { return }
            guard !items.isEmpty else { return alert("휴지통이 비어 있습니다.") }
            guard confirm(.emptyTrash(items.count)) else { return }
            let operation = FileOperation("휴지통 비우기", undo: nil) { ops, job, _ in ops.deleteTrashed(items, job: job) }
            (operation.items, operation.changesItems) = (items.map(\.url), true)
            run(operation)
        })
    }

    /// macOS keeps the Trash and iCloud Drive from apps without permission. Explains that instead of showing an empty folder.
    private func readProtected<T: Sendable>(_ name: String, _ read: @escaping @Sendable (FileOps) throws -> T, then use: @escaping (T) -> Void) {
        let ops = tree.ops
        background({ try read(ops) }, then: { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let found): use(found)
            case .failure(let error):
                paneChanged(focused)
                guard (error as? CocoaError)?.code == .fileReadNoPermission else {
                    return alert("\(name)을(를) 읽지 못했습니다.\n\(error.localizedDescription)")
                }
                if confirm(.fullDiskAccess(name)) { launch(.fullDiskAccess) }
            }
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
