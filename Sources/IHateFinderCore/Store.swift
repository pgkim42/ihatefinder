import Foundation

/// What one pane restores at the next launch. The key names are the stored format.
public struct PaneState: Codable, Equatable, Sendable {
    public var path: String
    public var sortColumn: SortColumn
    public var ascending: Bool
    public var includeHidden: Bool

    public init(path: String, sortColumn: SortColumn = .name, ascending: Bool = true, includeHidden: Bool = false) {
        self.path = path
        self.sortColumn = sortColumn
        self.ascending = ascending
        self.includeHidden = includeHidden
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

/// Saved workspace and favorite places, as JSON in user defaults.
public struct Store: @unchecked Sendable {
    public static let favoritesChanged = Notification.Name("IHateFinder.favoritePlacesDidChange")
    private let defaults: UserDefaults

    public init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Nil when nothing valid was saved.
    public var workspace: Workspace? {
        get {
            let saved = decode(Workspace.self, "workspace.v1")
            return saved.flatMap { [$0.left.path, $0.right.path].allSatisfy(Self.isAbsolute) ? $0 : nil }
        }
        nonmutating set { encode(newValue, "workspace.v1") }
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
