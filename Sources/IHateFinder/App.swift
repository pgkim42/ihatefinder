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
    /// What other apps asked for before the windows were back.
    var waiting: [OpenRequest] = []
    private(set) var isReady = false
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

    /// The window in use. None of them has the keyboard while another app is in front; then it is the one that lies in front of the others.
    var active: BrowserWindowController? {
        let windows = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 } + NSApp.orderedWindows
        return windows.lazy.compactMap { window in self.browsers.first { $0.window === window } }.first ?? browsers.last
    }

    /// Registered early so a cold launch by "Show in Finder" is not lost.
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleReveal(_:reply:)),
                                                     forEventClass: AEEventClass(kAEMiscStandards), andEventID: AEEventID(kAEMakeObjectsVisible))
        NSApp.registerServicesMenuSendTypes(BrowserWindowController.serviceTypes, returnTypes: [])
        let menu = Self.mainMenu(target: self)
        NSApp.mainMenu = menu
        // The system fills one with what other apps offer and lists the open windows in the other.
        NSApp.servicesMenu = menu.items.first?.submenu?.item(withTitle: Self.services)?.submenu
        NSApp.windowsMenu = menu.items.last?.submenu
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        restoreWindows()
        isReady = true
        receive(waiting)
        waiting = []
        NSApp.servicesProvider = self
        NSApp.activate()
        cleanUp()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(cleanUp), name: NSWorkspace.didMountNotification, object: nil)
        // It can come on any thread.
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dayChanged() }
        }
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
