import CoreServices
import Foundation
import UniformTypeIdentifiers

public enum SortColumn: String, Codable, CaseIterable, Sendable {
    case name, modified, created, added, kind, size

    /// Names and kinds are looked for from the beginning; of dates and sizes the newest and the largest matter.
    public var startsAscending: Bool { self == .name || self == .kind }
}

public struct Sort: Equatable, Sendable {
    public var column: SortColumn
    public var ascending: Bool
    /// Folders stay on top whatever the column and direction.
    public var foldersFirst: Bool

    public init(_ column: SortColumn = .name, ascending: Bool = true, foldersFirst: Bool = true) {
        self.column = column
        self.ascending = ascending
        self.foldersFirst = foldersFirst
    }
}

/// One item in a folder. Packages count as files.
public struct FileEntry: Equatable, Sendable {
    public let url: URL
    public let name: String
    /// What the system calls it for people: `계산기` for `Calculator.app`, and otherwise its name.
    public let title: String
    public let isDirectory: Bool
    /// A folder that acts as one file, such as an app.
    public let isPackage: Bool
    /// A symbolic link or a Finder alias.
    public let isLink: Bool
    /// Nil for a folder, and for a package Spotlight has no size for.
    public let size: Int64?
    public let modified: Date
    public let created: Date
    /// When it came into its folder, as with a download.
    public let added: Date
    public let kind: String
    public let isHidden: Bool
    /// Nil outside iCloud, and in search results.
    public let cloud: CloudStatus?

    static let keys: Set<URLResourceKey> = [
        .nameKey, .isDirectoryKey, .isPackageKey, .isHiddenKey, .isAliasFileKey, .fileSizeKey, .contentTypeKey,
        .contentModificationDateKey, .creationDateKey, .addedToDirectoryDateKey,
    ]

    /// Nil for a hidden item when `includeHidden` is false. `folder` is the item's folder in standard form, when that is known.
    public init?(_ url: URL, includeHidden: Bool, inCloud: Bool = false, in folder: URL? = nil) throws {
        let values = try url.resourceValues(forKeys: inCloud ? Self.keys.union(CloudStatus.keys) : Self.keys)
        name = values.name ?? url.lastPathComponent
        isHidden = values.isHidden == true || name.hasPrefix(".")
        guard includeHidden || !isHidden else { return nil }
        isDirectory = values.isDirectory == true && values.isPackage != true
        isPackage = values.isPackage == true
        isLink = values.isAliasFile == true
        title = translatedName(url) ?? name
        // Standardizing looks at the disk again, which takes longer than reading the folder. Only links can differ from their folder.
        self.url = if let folder, !isLink {
            folder.appendingPathComponent(url.lastPathComponent, isDirectory: values.isDirectory == true)
        } else {
            url.standardizedFileURL
        }
        size = values.isDirectory == true ? (isDirectory ? nil : Self.packageSize(url)) : values.fileSize.map(Int64.init)
        modified = values.contentModificationDate ?? .distantPast
        created = values.creationDate ?? .distantPast
        added = values.addedToDirectoryDate ?? .distantPast
        kind = KindNames.shared.name(url, values) ?? (isDirectory ? "폴더" : "파일")
        cloud = inCloud ? CloudStatus(values) : nil
    }

    public init(url: URL, name: String, isDirectory: Bool, size: Int64? = nil,
                modified: Date = .distantPast, kind: String = "파일", cloud: CloudStatus? = nil) {
        self.url = url
        (self.name, title) = (name, name)
        self.isDirectory = isDirectory
        (isLink, isHidden, isPackage) = (false, false, false)
        self.size = size
        self.modified = modified
        (created, added) = (modified, modified)
        self.kind = kind
        self.cloud = cloud
    }

    /// Spotlight's record, since adding up the files inside a large app takes seconds.
    /// For an item it has not indexed, Spotlight gives the number of items inside as the size and lists no logical size.
    private static func packageSize(_ url: URL) -> Int64? {
        guard let item = MDItemCreateWithURL(nil, url as CFURL),
              (MDItemCopyAttributeNames(item) as? [String])?.contains("kMDItemLogicalSize") == true else { return nil }
        return (MDItemCopyAttribute(item, kMDItemFSSize) as? NSNumber)?.int64Value
    }

    /// For a link or alias to a folder, that folder; otherwise the item itself, including a link whose target is gone.
    /// Can wait on a slow disk, so call it off the main thread.
    public var followed: FileEntry {
        guard isLink else { return self }
        let original = (try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting])) ?? url
        let target = original.resolvingSymlinksInPath()
        guard leadsToFolder(target) else { return self }
        return FileEntry(url: target, name: name, isDirectory: true, modified: modified, kind: kind)
    }

    /// The UTF-16 range selected when renaming starts: the stem of a file, or the whole name.
    public var renameRange: NSRange {
        let (length, type) = ((name as NSString).length, name.fileExtension)
        return NSRange(location: 0, length: isDirectory || type.isEmpty ? length : length - type.utf16.count - 1)
    }
}

extension URL {
    /// Where it leads in the end. Foundation takes `/private` off again after following links, and without it `/tmp` is a link itself.
    var real: URL {
        guard let path = realpath(path, nil) else { return self }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path))
    }
}

/// Whether an address is a folder or leads to one, other than a package, which acts as a file.
public func leadsToFolder(_ url: URL) -> Bool {
    let folder = url.real
    guard !Stage.contains(folder) else { return false }
    let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
    return values?.isDirectory == true && values?.isPackage != true
}

/// The system's own word for one of its apps or standard folders; nil when it has none. The file keeps its name whatever this says.
func translatedName(_ url: URL) -> String? {
    let name = url.lastPathComponent
    guard name.hasSuffix(".app") || translatedFolders.contains(name),
          let title = try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName else { return nil }
    let bare = title.hasSuffix(".app") ? String(title.dropLast(4)) : title
    return bare.isEmpty || bare + ".app" == name || bare == name ? nil : bare
}

/// Asking for every folder would take longer than listing them.
private let translatedFolders: Set = [
    "Applications", "Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public", "Shared", "System", "Users", "Utilities",
]

/// The system's words for kinds of files. Asking for every file takes most of the time a listing needs, so each type is asked once.
private final class KindNames: @unchecked Sendable {
    static let shared = KindNames()
    private let lock = NSLock()
    private var names: [String: String] = [:]

    func name(_ url: URL, _ values: URLResourceValues) -> String? {
        // Apps can name extensions of one type apart.
        let key = "\(values.contentType?.identifier ?? "")/\(url.pathExtension.lowercased())/\(values.isAliasFile == true)"
        if let known = lock.withLock({ names[key] }) { return known }
        let name = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]).localizedTypeDescription
        lock.withLock { names[key] = name }
        return name
    }
}

extension Array where Element == FileEntry {
    /// Items that are equal go by name, from its beginning in both directions. `sums` says what folders add up to, where that is known.
    public func sorted(by sort: Sort, sums: [URL: Int64] = [:]) -> [FileEntry] {
        sorted { lhs, rhs in
            if sort.foldersFirst, lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            let order = Self.order(lhs, rhs, sort.column, sums)
            guard order != .orderedSame else { return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending }
            return order == (sort.ascending ? .orderedAscending : .orderedDescending)
        }
    }

    /// By the folder each one is in, for search results. Those of one folder go by name.
    public func sortedByFolder(ascending: Bool, foldersFirst: Bool = true) -> [FileEntry] {
        map { (entry: $0, folder: $0.url.deletingLastPathComponent().path) }.sorted { lhs, rhs in
            if foldersFirst, lhs.entry.isDirectory != rhs.entry.isDirectory { return lhs.entry.isDirectory }
            let order = lhs.folder.localizedStandardCompare(rhs.folder)
            guard order != .orderedSame else { return lhs.entry.title.localizedStandardCompare(rhs.entry.title) == .orderedAscending }
            return order == (ascending ? .orderedAscending : .orderedDescending)
        }.map(\.entry)
    }

    /// A blank query keeps everything.
    public func filtered(_ query: String) -> [FileEntry] {
        let pattern = NamePattern(query)
        return pattern.isEmpty ? self : filter { pattern.matches($0.name) || ($0.title != $0.name && pattern.matches($0.title)) }
    }

    /// The files' total size, without folders; nil when any of them has no known size.
    public var fileBytes: Int64? {
        let sizes = filter { !$0.isDirectory }.map(\.size)
        return sizes.contains(nil) ? nil : sizes.compactMap { $0 }.reduce(0, +)
    }

    private static func order(_ lhs: FileEntry, _ rhs: FileEntry, _ column: SortColumn, _ sums: [URL: Int64]) -> ComparisonResult {
        switch column {
        case .name: lhs.title.localizedStandardCompare(rhs.title)
        case .modified: lhs.modified.compare(rhs.modified)
        case .created: lhs.created.compare(rhs.created)
        case .added: lhs.added.compare(rhs.added)
        case .kind: lhs.kind.localizedStandardCompare(rhs.kind)
        case .size: NSNumber(value: lhs.size ?? sums[lhs.url] ?? 0).compare(NSNumber(value: rhs.size ?? sums[rhs.url] ?? 0))
        }
    }
}

/// What Enter or a double click does with the selection.
public enum OpenPlan: Equatable, Sendable {
    /// One folder alone is entered.
    case enter(URL)
    /// Files open in their apps, and folders next to them in tabs of their own.
    case open([URL], folders: [URL], confirm: Bool)

    public init?(_ entries: [FileEntry]) {
        let (folders, files) = (entries.filter(\.isDirectory).map(\.url), entries.filter { !$0.isDirectory }.map(\.url))
        guard let first = entries.first else { return nil }
        self = entries.count == 1 && first.isDirectory ? .enter(first.url)
            : .open(files, folders: folders, confirm: files.count > 20 || folders.count > 10)
    }
}

/// `rwxr-xr-x (755)`.
public func permissionText(_ mode: Int) -> String {
    let letters = [6, 3, 0].map { shift in
        zip("rwx", [4, 2, 1]).map { mode >> shift & $1 != 0 ? String($0) : "-" }.joined()
    }.joined()
    return "\(letters) (\(String(format: "%03o", mode & 0o777)))"
}
