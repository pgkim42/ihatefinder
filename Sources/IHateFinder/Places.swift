import AppKit
import IHateFinderCore

/// The sidebar's places: opening them, ejecting disks, and keeping favorites.
extension BrowserWindowController: NSMenuDelegate {
    typealias Place = (title: String, url: URL, symbol: String, role: TreeNode.Role)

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
            guard let self else { return }
            switch drop {
            case let .files(urls, folder, move): transfer(urls, to: folder, move: move)
            case let .promises(info, folder): receive(info, tree.drag, into: folder, move: false)
            case let .favorites(urls, index): placeFavorites(urls, at: index)
            }
        }
        tree.outline.menu = NSMenu()
        tree.outline.menu?.delegate = self
    }

    /// The menu of a sidebar row, or of the buttons that go back and forward.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu !== tree.outline.menu else { return Self.fill(menu, tree.clickedPlace.map { sidebarMenu($0.url, $0.role) } ?? []) }
        if let button = buttons.first(where: { $0.menu === menu }) { fillHistory(menu, back: button.action == #selector(goBack)) }
    }

    /// Shows the places that are known, and looks for disks off the main thread: a server that is gone takes long to say so.
    @objc func refreshPlaces() {
        guard isBuilt else { return }
        showPlaces()
        placesRevision += 1
        let (revision, findServices) = (placesRevision, tree.ops.cloudServices)
        background({ (Self.findDisks(), Self.cloudPlaces(findServices())) }, then: { [weak self] result in
            guard let self, revision == placesRevision, case let .success((disks, services)) = result else { return }
            let isSame = { (old: [Place], new: [Place]) in old.map(\.url) == new.map(\.url) && old.map(\.title) == new.map(\.title) }
            guard !isSame(self.disks, disks) || !isSame(self.services, services) else { return }
            (self.disks, self.services) = (disks, services)
            showPlaces()
        })
    }

    private func showPlaces() {
        var places: [Place] = Self.homePlaces(home).map { ($0.title, $0.url, $0.symbol, .folder) }
        // Clouds come right after the home folder.
        let cloud: [Place] = tree.ops.cloudDrive.map { [("iCloud Drive", $0, "icloud", .folder)] } ?? []
        places.insert(contentsOf: cloud + services, at: 1)
        places.append(("휴지통", tree.ops.trashFolder, "trash", .folder))
        let starred: [Place] = favorites.map { ($0.path == "/" ? "/" : tree.ops.name(of: $0), $0, "star", .favorite) }
        tree.setSections([("즐겨찾기", starred), ("위치", places)] + (disks.isEmpty ? [] : [("디스크", disks)]))
        tree.updateStorage()
        tree.highlight(focused.session.url)
    }

    static func homePlaces(_ home: URL) -> [(title: String, url: URL, symbol: String)] {
        [("홈", home, "house"), ("데스크탑", home.appendingPathComponent("Desktop", isDirectory: true), "desktopcomputer"),
         ("문서", home.appendingPathComponent("Documents", isDirectory: true), "doc.text"),
         ("다운로드", home.appendingPathComponent("Downloads", isDirectory: true), "arrow.down.circle"),
         ("응용 프로그램", URL(fileURLWithPath: "/Applications", isDirectory: true), "square.grid.2x2")]
    }

    nonisolated private static func cloudPlaces(_ folders: [URL]) -> [Place] {
        folders.map { (FileManager.default.displayName(atPath: $0.path), $0, "cloud", .folder) }
    }

    nonisolated private static func findDisks() -> [Place] {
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

    @objc func ejectDisk(_ sender: NSMenuItem) { place(of: sender).map(eject) }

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

    /// Any app can eject a disk. Panes showing it go back to where they were before, or home.
    @objc func volumesChanged(_ notification: Notification) {
        if notification.name == NSWorkspace.didUnmountNotification, let volume = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
            for pane in [left, right] where Self.isOn(volume, pane.session.url) { leave(volume, pane) }
        }
        refreshPlaces()
        // An open folder of the sidebar may list disks as well.
        tree.refresh()
    }

    nonisolated private static func isOn(_ volume: URL, _ url: URL) -> Bool {
        url.path == volume.path || url.path.pathBelow(volume.path) != nil
    }

    /// The places before may be on a server that went away as well, which takes long to say so.
    private func leave(_ volume: URL, _ pane: FilePaneController) {
        let (ops, visits, behind) = (tree.ops, pane.session.visits, pane.session.placesBehind)
        background({ behind.firstIndex { !Self.isOn(volume, $0) && ops.isFolder($0) } }, then: { [weak self, weak pane] result in
            guard let self, let pane, pane.session.visits == visits, Self.isOn(volume, pane.session.destination) else { return }
            if case .success(let earlier?) = result { pane.session.goBack(earlier + 1) } else { pane.navigate(to: home) }
        })
    }

    // MARK: Favorites

    /// What adding would add: the folder of the menu, else the selected folders, else the open one. Without those that are there already.
    func newFavorites(_ sender: Any?) -> [URL] {
        let folders = focused.selection.filter(\.isDirectory).map(\.url)
        return (place(of: sender).map { [$0] } ?? (folders.isEmpty ? [focused.session.url] : folders)).filter { !favorites.contains($0) }
    }

    @objc func addFavorite(_ sender: Any? = nil) { setFavorites(favorites + newFavorites(sender)) }
    @objc func removeFavorite(_ sender: NSMenuItem) { setFavorites(favorites.filter { $0 != place(of: sender) }) }
    @objc func moveFavoriteUp(_ sender: NSMenuItem) { moveFavorite(sender, by: -1) }
    @objc func moveFavoriteDown(_ sender: NSMenuItem) { moveFavorite(sender, by: 1) }

    private func moveFavorite(_ sender: NSMenuItem, by offset: Int) {
        guard let url = place(of: sender), let index = favorites.firstIndex(of: url), favorites.indices.contains(index + offset) else { return }
        var reordered = favorites
        reordered.swapAt(index, index + offset)
        setFavorites(reordered)
    }

    /// Puts folders at a position among the favorites; ones already there move.
    func placeFavorites(_ urls: [URL], at index: Int) {
        let placed = urls.map { URL(fileURLWithPath: $0.path, isDirectory: true).standardizedFileURL }
        let others = { (url: URL) in !placed.contains(url) }
        setFavorites(favorites.prefix(index).filter(others) + placed + favorites.dropFirst(index).filter(others))
    }
}
