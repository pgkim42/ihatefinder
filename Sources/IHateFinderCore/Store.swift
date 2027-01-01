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
    /// Filled the whole screen. The frame is then the one it goes back to.
    public var fullScreen: Bool

    public init(frame: CGRect? = nil, tabs: [Workspace], selected: Int = 0, fullScreen: Bool = false) {
        self.frame = frame
        self.tabs = tabs
        self.selected = selected
        self.fullScreen = fullScreen
    }

    /// Older versions did not say whether a window filled the screen.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        frame = try values.decodeIfPresent(CGRect.self, forKey: .frame)
        tabs = try values.decode([Workspace].self, forKey: .tabs)
        selected = try values.decode(Int.self, forKey: .selected)
        fullScreen = try values.decodeIfPresent(Bool.self, forKey: .fullScreen) ?? false
    }
}

/// Choices that hold for every window. The key names are the stored format.
public struct Preferences: Codable, Equatable, Sendable {
    public static let pictureSizes = [48.0, 64, 96, 128, 176, 240]

    public var foldersFirst = true
    /// The list's columns after the name, in their order.
    public var columns: [SortColumn] = [.modified, .kind, .size]
    /// Widths someone chose, by column.
    public var widths: [String: Double] = [:]
    /// The edge of a picture in the grid.
    public var pictureSize = 96.0
    /// The bundle identifier of the app that opens as a terminal.
    public var terminal = "com.apple.Terminal"
    public var showsInspector = true
    public var showsSidebar = true
    /// Opens the tree down to every folder that is visited.
    public var sidebarFollows = false
    /// Adds up what is in every folder on screen.
    public var showsFolderSizes = false
    public var sidebarWidth = 202.0
    /// Paths of folders visited lately, newest first.
    public var recentFolders: [String] = []
    /// Addresses of servers connected to lately, newest first.
    public var recentServers: [String] = []

    public init() {}

    /// Takes a missing or unreadable value as not chosen, so an older or newer version never loses the others.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) { value = (try? values.decode(T.self, forKey: key)) ?? value }
        read(.foldersFirst, &foldersFirst)
        read(.columns, &columns)
        read(.widths, &widths)
        read(.pictureSize, &pictureSize)
        read(.terminal, &terminal)
        read(.showsInspector, &showsInspector)
        read(.showsSidebar, &showsSidebar)
        read(.sidebarFollows, &sidebarFollows)
        read(.showsFolderSizes, &showsFolderSizes)
        read(.sidebarWidth, &sidebarWidth)
        read(.recentFolders, &recentFolders)
        read(.recentServers, &recentServers)
    }

    /// Puts a folder in front of those visited before it.
    public mutating func visit(_ folder: URL) {
        recentFolders = Array(([folder.path] + recentFolders.filter { $0 != folder.path }).prefix(30))
    }
}

/// Saved windows, favorite places and preferences, as JSON in user defaults.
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
                let valid = window.tabs.indices.filter { index in
                    let tab = window.tabs[index]
                    return Self.isAbsolute(tab.left.path) && Self.isAbsolute(tab.right.path)
                }
                guard !valid.isEmpty else { return nil }
                // If the selected tab itself is invalid, prefer the next tab, then the last one left.
                let selected = valid.firstIndex { $0 >= window.selected } ?? valid.count - 1
                return WindowState(frame: window.frame, tabs: valid.map { window.tabs[$0] }, selected: selected, fullScreen: window.fullScreen)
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

    public var preferences: Preferences {
        get { decode(Preferences.self, "preferences.v1") ?? Preferences() }
        nonmutating set { encode(newValue, "preferences.v1") }
    }

    /// Hidden folders of copies that have not ended, with the process each one belongs to.
    var unfinishedCopies: [String: Int32] { copyRecords.mapValues(\.owner) }

    /// The app uses both the old path and the verified location of each unfinished copy.
    public func stageLog() -> StageLog {
        StageLog(records: copyRecords) { copyRecords = $0 }
    }

    private var copyRecords: [String: StageRecord] {
        get {
            decode([String: StageRecord].self, "unfinished-copies.v2")
                ?? (decode([String: Int32].self, "unfinished-copies.v1") ?? [:]).mapValues { StageRecord(owner: $0) }
        }
        nonmutating set { encode(newValue, "unfinished-copies.v2") }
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
