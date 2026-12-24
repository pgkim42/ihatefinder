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
        self = leadsToFolder(url) ? .folder(url) : .reveal(url)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let clipboard: FileClipboard
    let store: Store
    let ops: FileOps
    let shared: Shared
    var browsers: [BrowserWindowController] = []
    /// Tabs that were closed, the last one at the end.
    var closed: [Workspace] = []
    /// The windows last written to the store.
    var saved: [WindowState] = []
    var savePending = false
    private var waiting: [OpenRequest] = []
    /// Test seam: a dialog that belongs to no window.
    var ask: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }

    init(clipboard: FileClipboard = FileClipboard(), store: Store = Store(), ops: FileOps = FileOps(clone: true)) {
        self.clipboard = clipboard
        self.store = store
        var ops = ops
        // A copy that is cut off by a crash or a pulled disk is cleaned up later.
        ops.stages = StageLog(store.unfinishedCopies) { store.unfinishedCopies = $0 }
        self.ops = ops
        shared = Shared(store)
    }

    var active: BrowserWindowController? {
        browsers.first { $0.window == NSApp.keyWindow } ?? browsers.first { $0.window == NSApp.mainWindow } ?? browsers.last
    }

    /// Registered early so a cold launch by "Show in Finder" is not lost.
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleReveal(_:reply:)),
                                                     forEventClass: AEEventClass(kAEMiscStandards), andEventID: AEEventID(kAEMakeObjectsVisible))
        let menu = Self.mainMenu(target: self)
        NSApp.mainMenu = menu
        // The system lists the open windows in it.
        NSApp.windowsMenu = menu.items.last?.submenu
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        restoreWindows()
        waiting.forEach { active?.handle($0) }
        waiting = []
        NSApp.activate()
        cleanUp()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(cleanUp), name: NSWorkspace.didMountNotification, object: nil)
        // It can come on any thread.
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dayChanged() }
        }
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

    /// What was changed today was changed yesterday now.
    func dayChanged() {
        for browser in browsers { [browser.left, browser.right].forEach { $0.redrawDates() } }
    }

    @objc private func cleanUp() {
        let ops = ops
        DispatchQueue.global(qos: .utility).async { ops.cleanUp() }
    }

    /// Clicking the Dock icon while every window is minimized brings one back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool { true }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let busy = browsers.first(where: \.busy) else {
            // The app also ends with its last window, so these do not come up in one.
            while let report = shared.takeReport() { report.answer(ask(report.dialog)) }
            return .terminateNow
        }
        busy.window?.makeKeyAndOrderFront(nil)
        // A question that is open there says as much.
        if busy.window?.attachedSheet == nil { busy.refuse("파일 작업이 남아 있습니다. 작업을 완료하거나 취소한 뒤 다시 종료하십시오.") }
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        save()
    }
}
