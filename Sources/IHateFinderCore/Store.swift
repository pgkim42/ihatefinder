import CoreGraphics
import Foundation

/// What one pane restores at the next launch. The key names are the stored format.
public struct PaneState: Codable, Equatable, Sendable {
    public var path: String
    public var sortColumn: SortColumn
    public var ascending: Bool
    public var includeHidden: Bool
    public var grid: Bool

    public init(path: String, sortColumn: SortColumn = .name, ascending: Bool = true, includeHidden: Bool = false, grid: Bool = false) {
        self.path = path
        self.sortColumn = sortColumn
        self.ascending = ascending
        self.includeHidden = includeHidden
        self.grid = grid
    }

    /// Panes saved before the grid existed have no value for it.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        path = try values.decode(String.self, forKey: .path)
        sortColumn = try values.decode(SortColumn.self, forKey: .sortColumn)
        ascending = try values.decode(Bool.self, forKey: .ascending)
        includeHidden = try values.decode(Bool.self, forKey: .includeHidden)
        grid = try values.decodeIfPresent(Bool.self, forKey: .grid) ?? false
    }
}

public struct Workspace: Codable, Equatable, Sendable {
    public var left: PaneState
    public var right: PaneState
    public var dual: Bool

    public init(left: PaneState, right: PaneState, dual: Bool) {
        self.left = left
        self.right = right
        self.dual = dual
    }
}

/// A window as it was last seen: where it was, its tabs in order, and the tab in front.
public struct WindowState: Codable, Equatable, Sendable {
    /// Nil opens the window in the middle of the screen.
    public var frame: CGRect?
    public var tabs: [Workspace]
    public var selected: Int

    public init(frame: CGRect? = nil, tabs: [Workspace], selected: Int = 0) {
        self.frame = frame
        self.tabs = tabs
        self.selected = selected
    }
}

/// Saved windows and favorite places, as JSON in user defaults.
public struct Store: @unchecked Sendable {
    public static let favoritesChanged = Notification.Name("IHateFinder.favoritePlacesDidChange")
    private let defaults: UserDefaults

    public init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Front window first; empty when nothing valid was saved. Versions without tabs saved a single workspace.
    public var windows: [WindowState] {
        get {
            let saved = decode([WindowState].self, "windows.v1") ?? decode(Workspace.self, "workspace.v1").map { [WindowState(tabs: [$0])] } ?? []
            return saved.compactMap { window in
                let tabs = window.tabs.filter { [$0.left.path, $0.right.path].allSatisfy(Self.isAbsolute) }
                guard !tabs.isEmpty else { return nil }
                return WindowState(frame: window.frame, tabs: tabs, selected: min(max(0, window.selected), tabs.count - 1))
            }
        }
        nonmutating set { encode(newValue, "windows.v1") }
    }

    /// Absolute local folders, each once, in the user's order.
    public var favorites: [URL] {
        get {
            let paths = decode([String].self, "favorite-places.v1") ?? []
            return Self.unique(paths.filter(Self.isAbsolute))
        }
        nonmutating set {
            encode(Self.unique(newValue.filter(\.isFileURL).map(\.path).filter(Self.isAbsolute)).map(\.path), "favorite-places.v1")
            NotificationCenter.default.post(name: Self.favoritesChanged, object: nil)
        }
    }

    /// Hidden folders of copies that have not ended, with the process each one belongs to.
    public var unfinishedCopies: [String: Int32] {
        get { decode([String: Int32].self, "unfinished-copies.v1") ?? [:] }
        nonmutating set { encode(newValue, "unfinished-copies.v1") }
    }

    private static func isAbsolute(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("\0")
    }

    private static func unique(_ paths: [String]) -> [URL] {
        var seen = Set<String>()
        return paths.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }.filter { seen.insert($0.path).inserted }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private func encode(_ value: (some Encodable)?, _ key: String) {
        defaults.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }
}
