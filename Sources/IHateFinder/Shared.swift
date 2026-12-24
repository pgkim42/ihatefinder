import AppKit
import IHateFinderCore

/// The preferences in use. Every window follows a change at once.
@MainActor
final class Settings {
    static let changed = Notification.Name("IHateFinder.settingsDidChange")
    private let store: Store?
    private(set) var current: Preferences

    init(_ store: Store?) {
        self.store = store
        current = store?.preferences ?? Preferences()
    }

    func change(_ edit: (inout Preferences) -> Void) {
        if keep(edit) { NotificationCenter.default.post(name: Self.changed, object: self) }
    }

    /// Writes down something that nothing on screen depends on. False when it was so already.
    @discardableResult
    func keep(_ edit: (inout Preferences) -> Void) -> Bool {
        var next = current
        edit(&next)
        guard next != current else { return false }
        current = next
        store?.preferences = next
        return true
    }
}

/// What all windows and tabs have in common, besides the clipboard.
@MainActor
final class Shared {
    let settings: Settings
    /// The running and waiting operations of each tab.
    private var operations: [ObjectIdentifier: [FileOperation]] = [:]

    init(_ store: Store? = nil) {
        settings = Settings(store)
    }

    var allOperations: [FileOperation] { operations.values.flatMap { $0 } }

    func update(_ operations: [FileOperation], of tab: BrowserWindowController) {
        self.operations[ObjectIdentifier(tab)] = operations.isEmpty ? nil : operations
    }

    /// The first item that `operation` and one that was asked for earlier would take from each other. Another tab's run at the same time.
    func clash(with operation: FileOperation, of tab: BrowserWindowController) -> URL? {
        let own = ObjectIdentifier(tab)
        return operations.lazy.flatMap { id, others in
            others.lazy.filter { $0 !== operation }.compactMap { $0.clash(with: operation, sideBySide: id != own) }
        }.first
    }
}
