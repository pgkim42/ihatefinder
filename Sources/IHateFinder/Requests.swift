import AppKit
import IHateFinderCore

/// What another app asked to show, with links resolved. Folders open; files, packages and whatever was pointed at are selected in their folder.
enum OpenRequest: Equatable {
    case folder(URL)
    /// Items of one folder.
    case reveal([URL])
    case failure(String)

    /// One request per folder. Reports the first item missing when none exists. `entersFolders` is off for what should be pointed at:
    /// "show in Finder" on a folder means the place it is in.
    static func all(_ urls: [URL], entersFolders: Bool = true) -> [OpenRequest] {
        guard let first = urls.first else { return [] }
        let found = urls.filter(\.isLocalFile).map { $0.resolvingSymlinksInPath() }.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !found.isEmpty else { return [.failure("‘\(first.lastPathComponent)’을(를) 찾을 수 없습니다.\n\(first.path)")] }
        var (requests, groups) = ([OpenRequest](), [(folder: String, items: [URL])]())
        for url in found {
            let folder = url.deletingLastPathComponent().path
            if url.path == "/" || (entersFolders && leadsToFolder(url)) {
                requests.append(.folder(url))
            } else if let index = groups.firstIndex(where: { $0.folder == folder }) {
                groups[index].items.append(url)
            } else {
                groups.append((folder, [url]))
            }
        }
        return requests + groups.map { .reveal($0.items) }
    }

    /// Where it leads.
    var place: URL? {
        switch self {
        case .folder(let url): url
        case .reveal(let urls): urls.first?.deletingLastPathComponent()
        case .failure: nil
        }
    }
}

/// What other apps offer to do with the selected files, in the Services menu.
extension BrowserWindowController: @preconcurrency NSServicesMenuRequestor {
    static let serviceTypes: [NSPasteboard.PasteboardType] = [.fileURL, .init("NSFilenamesPboardType")]

    @objc override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        let fits = sendType.map(Self.serviceTypes.contains) == true && returnType == nil && !focused.selection.isEmpty && !focused.isRenaming
        return fits ? self : super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        pasteboard.clearContents()
        return pasteboard.writeObjects(focused.selectedURLs.map { $0 as NSURL })
    }
}

/// Requests of other apps: opening folders, "show in Finder", and the Services menu.
extension AppDelegate {
    func application(_ application: NSApplication, open urls: [URL]) { receive(OpenRequest.all(urls)) }

    @objc func handleReveal(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let list = event.paramDescriptor(forKeyword: keyDirectObject) else { return }
        let items = list.descriptorType == typeAEList ? (1...max(1, list.numberOfItems)).compactMap(list.atIndex) : [list]
        receive(OpenRequest.all(items.compactMap { $0.fileURLValue ?? $0.coerce(toDescriptorType: typeFileURL)?.fileURLValue }, entersFolders: false))
    }

    /// `IHateFinder에서 열기` in the Services menu of other apps.
    @objc func openInIHateFinder(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        receive(OpenRequest.all(urls))
    }

    func receive(_ requests: [OpenRequest]) {
        guard isReady else { return waiting += requests }
        requests.forEach(show)
    }

    /// Where someone is working stays as it is: a tab that shows the folder already comes forward, and otherwise a new one opens.
    private func show(_ request: OpenRequest) {
        guard let place = request.place, let active else {
            if let active { return active.handle(request) }
            newWindow(nil)
            return browsers.last?.handle(request) ?? ()
        }
        for browser in [active] + browsers {
            // Giving either list the keyboard would commit an unfinished name in this tab.
            guard !browser.left.isRenaming, !browser.right.isRenaming else { continue }
            let panes = browser.dual ? [browser.focused, browser.other] : [browser.focused]
            // A pane on its way elsewhere still shows its old folder, but handling the request there would cancel the trip.
            guard let pane = panes.first(where: {
                $0.session.url.path == place.path && !$0.isSearching && !$0.session.isNavigating && !$0.way.isLooking
            }) else { continue }
            if pane !== browser.focused { browser.focus(pane) }
            return browser.handle(request)
        }
        let state = PaneState(path: place.path)
        addTab(Workspace(left: state, right: active.workspace.right, dual: false), to: active, isNext: true).handle(request)
    }

    // MARK: Dock

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let window = NSMenuItem(title: "새 창", action: #selector(newWindow(_:)), keyEquivalent: "")
        window.target = self
        let home = FileManager.default.homeDirectoryForCurrentUser
        let places = store.favorites.map { (ops.name(of: $0), $0) } + BrowserWindowController.homePlaces(home).map { ($0.title, $0.url) }
        BrowserWindowController.fill(menu, [[window], places.map { title, url in
            let item = BrowserWindowController.item(title, #selector(openDockPlace(_:)), url)
            item.target = self
            return item
        }])
        return menu
    }

    @objc func openDockPlace(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        receive([.folder(url)])
    }
}
