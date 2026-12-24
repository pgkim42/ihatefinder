import CoreServices
import Foundation
import UniformTypeIdentifiers

public enum SortColumn: String, Codable, CaseIterable, Sendable {
    case name, modified, kind, size
}

public struct Sort: Equatable, Sendable {
    public var column: SortColumn
    public var ascending: Bool

    public init(_ column: SortColumn = .name, ascending: Bool = true) {
        self.column = column
        self.ascending = ascending
    }
}

/// One item in a folder. Packages count as files.
public struct FileEntry: Equatable, Sendable {
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    /// A symbolic link or a Finder alias.
    public let isLink: Bool
    /// Nil for a folder, and for a package Spotlight has no size for.
    public let size: Int64?
    public let modified: Date
    public let kind: String
    /// Nil outside iCloud, and in search results.
    public let cloud: CloudStatus?

    static let keys: Set<URLResourceKey> = [
        .nameKey, .isDirectoryKey, .isPackageKey, .isHiddenKey, .isAliasFileKey, .fileSizeKey, .contentTypeKey,
        .contentModificationDateKey,
    ]

    /// Nil for a hidden item when `includeHidden` is false. `folder` is the item's folder in standard form, when that is known.
    public init?(_ url: URL, includeHidden: Bool, inCloud: Bool = false, in folder: URL? = nil) throws {
        let values = try url.resourceValues(forKeys: inCloud ? Self.keys.union(CloudStatus.keys) : Self.keys)
        name = values.name ?? url.lastPathComponent
        guard includeHidden || !(values.isHidden == true || name.hasPrefix(".")) else { return nil }
        isDirectory = values.isDirectory == true && values.isPackage != true
        isLink = values.isAliasFile == true
        // Standardizing looks at the disk again, which takes longer than reading the folder. Only links can differ from their folder.
        self.url = if let folder, !isLink {
            folder.appendingPathComponent(url.lastPathComponent, isDirectory: values.isDirectory == true)
        } else {
            url.standardizedFileURL
        }
        size = values.isDirectory == true ? (isDirectory ? nil : Self.packageSize(url)) : values.fileSize.map(Int64.init)
        modified = values.contentModificationDate ?? .distantPast
        kind = KindNames.shared.name(url, values) ?? (isDirectory ? "폴더" : "파일")
        cloud = inCloud ? CloudStatus(values) : nil
    }

    public init(url: URL, name: String, isDirectory: Bool, size: Int64? = nil,
                modified: Date = .distantPast, kind: String = "파일", cloud: CloudStatus? = nil) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        isLink = false
        self.size = size
        self.modified = modified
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
        let values = try? target.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        guard values?.isDirectory == true, values?.isPackage != true else { return self }
        return FileEntry(url: target, name: name, isDirectory: true, modified: modified, kind: kind)
    }

    /// The UTF-16 range selected when renaming starts: the stem of a file, or the whole name.
    public var renameRange: NSRange {
        let ns = name as NSString
        let stem = ns.length - ns.pathExtension.utf16.count - 1
        return NSRange(location: 0, length: !isDirectory && stem > 0 && stem < ns.length - 1 ? stem : ns.length)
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
    /// Folders first when sorting by name; ties break by name.
    public func sorted(by sort: Sort) -> [FileEntry] {
        sorted { lhs, rhs in
            if sort.column == .name, lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            let order = Self.order(lhs, rhs, sort.column)
            let result = order == .orderedSame ? lhs.name.localizedStandardCompare(rhs.name) : order
            return result == (sort.ascending ? .orderedAscending : .orderedDescending)
        }
    }

    /// Case-, diacritic- and width-insensitive name match; a blank query keeps everything.
    public func filtered(_ query: String) -> [FileEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? self : filter { $0.name.localizedStandardContains(trimmed) }
    }

    /// The files' total size, without folders; nil when any of them has no known size.
    public var fileBytes: Int64? {
        let sizes = filter { !$0.isDirectory }.map(\.size)
        return sizes.contains(nil) ? nil : sizes.compactMap { $0 }.reduce(0, +)
    }

    private static func order(_ lhs: FileEntry, _ rhs: FileEntry, _ column: SortColumn) -> ComparisonResult {
        switch column {
        case .name: .orderedSame
        case .modified: lhs.modified.compare(rhs.modified)
        case .kind: lhs.kind.localizedStandardCompare(rhs.kind)
        case .size: NSNumber(value: lhs.size ?? 0).compare(NSNumber(value: rhs.size ?? 0))
        }
    }
}

/// What Enter or a double click does with the selection.
public enum OpenPlan: Equatable, Sendable {
    case enter(URL)
    case open([URL], confirm: Bool)
    case refuse(String)

    /// Files open whenever any are selected; one folder alone is entered; several folders are refused.
    public init?(_ entries: [FileEntry]) {
        let files = entries.filter { !$0.isDirectory }.map(\.url)
        switch (files.isEmpty, entries.count) {
        case (_, 0): return nil
        case (false, _): self = .open(files, confirm: files.count > 20)
        case (true, 1): self = .enter(entries[0].url)
        case (true, _): self = .refuse("폴더는 한 번에 하나만 열 수 있습니다. 폴더를 하나만 고르십시오.")
        }
    }
}

/// `rwxr-xr-x (755)`.
public func permissionText(_ mode: Int) -> String {
    let letters = [6, 3, 0].map { shift in
        zip("rwx", [4, 2, 1]).map { mode >> shift & $1 != 0 ? String($0) : "-" }.joined()
    }.joined()
    return "\(letters) (\(String(format: "%03o", mode & 0o777)))"
}

/// Label/value rows for the info sheet. Lists a folder, so call it off the main thread.
public func infoRows(_ url: URL) -> [(String, String)] {
    guard let entry = try? FileEntry(url, includeHidden: true) else { return [("경로", url.path), ("상태", "정보를 읽지 못했습니다.")] }
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    let date = { (value: Any?) in (value as? Date).map { $0.formatted(date: .long, time: .shortened) } ?? "—" }
    let count = try? FileManager.default.contentsOfDirectory(atPath: url.path).count
    let size = entry.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) + " (\($0)바이트)" }
    let rows: [(String, String?)] = [
        ("이름", entry.name), ("종류", entry.kind), ("크기", size),
        ("항목 수", entry.isDirectory ? count.map { "\($0)개" } ?? "—" : nil),
        ("만든 날짜", date(attributes?[.creationDate])), ("수정한 날짜", date(attributes?[.modificationDate])),
        ("경로", url.path), ("권한", ((attributes?[.posixPermissions] as? NSNumber)?.intValue).map(permissionText) ?? "—"),
    ]
    return rows.compactMap { label, value in value.map { (label, $0) } }
}
