import AppKit
import IHateFinderCore

/// Handing files and folders to other programs.
extension BrowserWindowController {
    /// What this window asks of the rest of the system.
    enum Launch: Equatable {
        case files([URL])
        case app(URL, [URL])
        case terminal(URL)
        case finder(URL)
        case fullDiskAccess
        case share([URL])
        case airDrop([URL])
    }

    @objc func openSelection() { openChosen(behind: false) }

    /// `behind` leaves the pane where it is and opens a folder in a tab for later.
    func openChosen(behind: Bool) {
        let (pane, selection) = (focused, focused.selection)
        // Words that led to something here were about this folder.
        if !behind { pane.way.end() }
        guard selection.contains(where: \.isLink) else { return carryOut(OpenPlan(selection), in: pane, behind: behind) }
        // Following a link can wait on a slow disk. What opens somewhere else does so even when the pane is in another folder by then.
        let arrive = behind ? { $0() } : pane.setOut()
        background({ selection.map(\.followed) }, then: { [weak self] result in
            guard case .success(let entries) = result else { return }
            let plan = OpenPlan(entries)
            if case .enter(let url) = plan, !behind { return arrive { pane.navigate(to: url) } }
            arrive {}
            self?.carryOut(plan, in: pane, behind: behind)
        })
    }

    /// Files open in their apps, archives are unpacked here, and folders beside them get tabs.
    private func carryOut(_ plan: OpenPlan?, in pane: FilePaneController, behind: Bool) {
        guard case let .open(urls, folders, ask) = plan else {
            guard case .enter(let url) = plan else { return }
            return behind ? openTab(at: url, inFront: false) : pane.navigate(to: url)
        }
        if ask, urls.count > 20, !confirm(.openFiles(urls.count)) { return }
        if ask, folders.count > 10, !confirm(.openTabs(folders.count)) { return }
        let archives = urls.filter(unpacks)
        let files = urls.filter { !archives.contains($0) }
        if !files.isEmpty { launch(.files(files)) }
        folders.forEach { openTab(at: $0, inFront: false) }
        guard !archives.isEmpty else { return }
        // What comes out of an archive would be in the Trash as well, and gone when that is emptied.
        if pane.isInTrash { alert("휴지통에 든 압축 파일은 풀지 않습니다. 원래 위치로 되돌리거나 다른 폴더로 꺼낸 뒤 여십시오.") } else { extract(archives) }
    }

    @objc func openWith(_ sender: NSMenuItem) {
        if let app = place(of: sender) { launch(.app(app, focused.selectedURLs)) }
    }

    /// At the one selected folder, else at the folder shown.
    @objc func openInTerminal(_ sender: Any? = nil) { launch(.terminal(folder(for: sender))) }
    @objc func openInFinder(_ sender: Any? = nil) { launch(.finder(folder(for: sender))) }

    /// The folder of the menu, the only selected one, or the one shown.
    func folder(for sender: Any?) -> URL {
        let selection = focused.selection
        return place(of: sender) ?? (selection.count == 1 && selection[0].isDirectory ? selection[0].url : focused.session.url)
    }

    func systemLaunch(_ launch: Launch) {
        switch launch {
        case .files(let urls): Self.byApp(urls).forEach { open($0.urls, in: $0.app) }
        case let .app(app, urls): open(urls, in: app)
        case .fullDiskAccess:
            let settings = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")
            settings.map { open([$0], in: nil) }
        case .share(let urls):
            let picker = NSSharingServicePicker(items: urls)
            sharing = picker
            picker.show(relativeTo: focused.selectionFrame, of: focused.list, preferredEdge: .maxY)
        case .airDrop(let urls):
            guard let airDrop = NSSharingService(named: .sendViaAirDrop), airDrop.canPerform(withItems: urls) else {
                return alert("AirDrop을 쓸 수 없습니다. Wi-Fi와 Bluetooth가 켜져 있는지 확인하십시오.")
            }
            airDrop.perform(withItems: urls)
        case .terminal(let folder):
            let choices = [shared.settings.current.terminal, "com.apple.Terminal"]
            guard let terminal = choices.lazy.compactMap(NSWorkspace.shared.urlForApplication(withBundleIdentifier:)).first else {
                return alert("터미널 앱을 찾을 수 없습니다. /System/Applications/Utilities/Terminal.app을 확인해 주세요.")
            }
            open([folder], in: terminal)
        case .finder(let folder): open([folder], in: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
        }
    }

    /// Files of one app go there together, so that a viewer or a player gets them as a set.
    private static func byApp(_ urls: [URL]) -> [(app: URL?, urls: [URL])] {
        // Programs start by themselves, and a file alone goes the usual way.
        let groups = Dictionary(grouping: urls) { $0.pathExtension == "app" ? nil : NSWorkspace.shared.urlForApplication(toOpen: $0) }
        return groups.flatMap { app, urls in app == nil || urls.count == 1 ? urls.map { (nil, [$0]) } : [(app, urls)] }
    }

    private func open(_ urls: [URL], in app: URL?) {
        guard let first = urls.first else { return }
        let subject = app ?? first
        let report: @Sendable (NSRunningApplication?, Error?) -> Void = { [weak self] _, error in
            guard let error else { return }
            DispatchQueue.main.async { self?.alert("‘\(subject.lastPathComponent)’을(를) 열지 못했습니다.\n\(first.path)\n\(error.localizedDescription)") }
        }
        let configuration = NSWorkspace.OpenConfiguration()
        if let app {
            NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: configuration, completionHandler: report)
        } else {
            NSWorkspace.shared.open(first, configuration: configuration, completionHandler: report)
        }
    }
}

/// The apps that can open the selection, and which of them opens it by itself.
extension BrowserWindowController {
    /// Fills the submenu when it opens: asking for the apps takes a moment.
    func fillOpenWith(_ menu: NSMenu) {
        menu.removeAllItems()
        // Files of one type have the same apps, so one of them speaks for the others.
        let samples = Dictionary(grouping: focused.selection) { "\($0.isDirectory) \($0.url.pathExtension.lowercased())" }.values.compactMap(\.first?.url)
        let workspace = NSWorkspace.shared
        var apps = samples.first.map(workspace.urlsForApplications(toOpen:)) ?? []
        for url in samples.dropFirst() {
            let allowed = Set(workspace.urlsForApplications(toOpen: url).map(\.path))
            apps.removeAll { !allowed.contains($0.path) }
        }
        // The default app leads, and is marked, only when every item shares it.
        let defaults = Set(samples.map { workspace.urlForApplication(toOpen: $0)?.path })
        let standard = defaults.count == 1 ? defaults.first.flatMap { $0 } : nil
        // Copies of one app count once, and there is no need to go to another app to come back here.
        var seen = Set([Bundle.main.bundleIdentifier].compactMap { $0 })
        apps = (apps.filter { $0.path == standard } + apps.filter { $0.path != standard })
            .filter { seen.insert(Bundle(url: $0)?.bundleIdentifier ?? $0.path).inserted }
        for app in apps { menu.addItem(appItem(app, isStandard: app.path == standard, action: #selector(openWith(_:)))) }
        if apps.isEmpty { menu.addItem(withTitle: "없음", action: nil, keyEquivalent: "").isEnabled = false }
        menu.addItem(.separator())
        menu.addItem(withTitle: "다른 앱 고르기…", action: #selector(chooseApp), keyEquivalent: "")
        guard samples.count == 1, !focused.selection.contains(where: \.isDirectory), apps.count > 1 else { return }
        let always = NSMenu()
        apps.forEach { always.addItem(appItem($0, isStandard: $0.path == standard, action: #selector(alwaysOpenWith(_:)))) }
        menu.addItem(withTitle: "항상 이 앱으로 열기", action: nil, keyEquivalent: "").submenu = always
    }

    private func appItem(_ app: URL, isStandard: Bool, action: Selector) -> NSMenuItem {
        let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
        let item = NSMenuItem(title: isStandard ? "\(name) (기본)" : name, action: action, keyEquivalent: "")
        item.representedObject = app
        item.image = NSWorkspace.shared.icon(forFile: app.path)
        item.image?.size = NSSize(width: 16, height: 16)
        return item
    }

    @objc func chooseApp() {
        // For a key of the preview this is one item, but only until the dialog is up.
        let urls = focused.selectedURLs
        guard let app = Self.pickApp("고른 항목을 열 앱을 고르십시오.") else { return }
        launch(.app(app, urls))
    }

    static func pickApp(_ message: String) -> URL? {
        let panel = NSOpenPanel()
        (panel.message, panel.prompt) = (message, "선택")
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Makes an app the default for every file of the selected one's type. The system may ask once more.
    @objc func alwaysOpenWith(_ sender: NSMenuItem) {
        guard let app = place(of: sender), let file = focused.selectedURLs.first,
              let type = (try? file.resourceValues(forKeys: [.contentTypeKey]))?.contentType else { return }
        NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type) { [weak self] error in
            let problem = error?.localizedDescription
            DispatchQueue.main.async { if let problem { self?.alert("기본 앱을 바꾸지 못했습니다.\n\(problem)") } }
        }
    }
}
