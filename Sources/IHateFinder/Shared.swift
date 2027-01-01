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
    /// Says which paths went to the Trash.
    static let trashed = Notification.Name("IHateFinder.itemsWereTrashed")
    let settings: Settings
    let history = History()
    /// When a key was last pressed, in whichever window.
    var lastKey: TimeInterval = 0
    /// What went wrong with files and waits to be said until it is not in the way.
    private(set) var reports: [Report] = []
    /// The running and waiting operations of each tab, in the order they were asked for.
    private var operations: [ObjectIdentifier: [FileOperation]] = [:]

    init(_ store: Store? = nil) {
        settings = Settings(store)
    }

    /// A dialog, and what its answer does.
    struct Report {
        let dialog: NSAlert
        let answer: (NSApplication.ModalResponse) -> Void
    }

    func keep(_ report: Report) { reports.append(report) }

    /// The one with this dialog, or else the first. Nobody else gets it after that.
    func takeReport(_ dialog: NSAlert? = nil) -> Report? {
        guard let index = reports.firstIndex(where: { dialog == nil || $0.dialog === dialog }) else { return nil }
        return reports.remove(at: index)
    }

    var allOperations: [FileOperation] { operations.values.flatMap { $0 } }

    func operations(of tab: BrowserWindowController) -> [FileOperation] { operations[ObjectIdentifier(tab)] ?? [] }

    func add(_ operation: FileOperation, of tab: BrowserWindowController) { operations[ObjectIdentifier(tab), default: []].append(operation) }

    func remove(_ operation: FileOperation, of tab: BrowserWindowController) {
        let left = operations(of: tab).filter { $0 !== operation }
        operations[ObjectIdentifier(tab)] = left.isEmpty ? nil : left
    }

    /// The first item that `operation` and one that was asked for earlier would take from each other. Another tab's run at the same time.
    func clash(with operation: FileOperation, of tab: BrowserWindowController) -> URL? {
        let own = ObjectIdentifier(tab)
        return operations.lazy.flatMap { id, others in
            others.lazy.filter { $0 !== operation }.compactMap { $0.clash(with: operation, sideBySide: id != own) }
        }.first
    }

    /// Undoing means the last thing the user asked for, so it has to wait while that is still under way.
    func entry(_ direction: History.Direction) -> History.Entry? {
        guard let entry = history.last(direction), allOperations.allSatisfy({ $0.id < entry.id }) else { return nil }
        return entry
    }
}

extension FileOperation {
    /// Moves reserve their sources even while queued. A replacement can also take an item from a concurrent reader.
    func clash(with other: FileOperation, sideBySide: Bool) -> URL? {
        let concurrent = other.isQuick || sideBySide
        let held = (changesItems ? reservedItems : []) + (concurrent && canReplace ? transferTargets : [])
        if !held.isEmpty {
            let mine = Set(held.map(\.standardizedFileURL.path))
            if let taken = (other.reservedItems + other.folders).first(where: { Self.isInside($0, mine) }) { return taken }
            // A concurrent reader of a folder also reads the entries being moved or replaced inside it.
            if concurrent {
                let reading = Set(other.reservedItems.map(\.standardizedFileURL.path))
                if let taken = held.first(where: { Self.isInside($0, reading) }) { return taken }
            }
        }
        guard concurrent, other.changesItems || other.canReplace else { return nil }
        let changing = (other.changesItems ? other.reservedItems : []) + other.transferTargets
        guard !changing.isEmpty else { return nil }
        let theirs = Set(changing.map(\.standardizedFileURL.path))
        let protected = reservedItems + transferTargets
        let paths = Set(protected.map(\.standardizedFileURL.path))
        return (protected + folders).first { Self.isInside($0, theirs) }
            ?? changing.first { Self.isInside($0, paths) }
    }

    private var folders: [URL] {
        guard let destination else { return [] }
        return [destination, destination.resolvingSymlinksInPath()]
    }

    private var transferTargets: [URL] {
        guard let destination else { return [] }
        let folder = destination.resolvingSymlinksInPath()
        return items.compactMap { item in
            let target = folder.appendingPathComponent(item.lastPathComponent, isDirectory: false)
            // A copy in place gets a free name. Elsewhere, reserve the spelling of the existing directory entry.
            guard target.path != item.standardizedFileURL.path else { return nil }
            return Address.listed(target, in: folder)
        }
    }
}
