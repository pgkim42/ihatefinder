import Foundation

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
    public let size: Int64
    public let modified: Date
    public let kind: String

    static let keys: Set<URLResourceKey> = [
        .nameKey, .isDirectoryKey, .isPackageKey, .isHiddenKey,
        .fileSizeKey, .contentModificationDateKey, .localizedTypeDescriptionKey,
    ]

    /// Nil for a hidden item when `includeHidden` is false.
    public init?(_ url: URL, includeHidden: Bool) throws {
        let values = try url.resourceValues(forKeys: Self.keys)
        name = values.name ?? url.lastPathComponent
        guard includeHidden || !(values.isHidden == true || name.hasPrefix(".")) else { return nil }
        self.url = url.standardizedFileURL
        isDirectory = values.isDirectory == true && values.isPackage != true
        size = isDirectory ? 0 : Int64(values.fileSize ?? 0)
        modified = values.contentModificationDate ?? .distantPast
        kind = values.localizedTypeDescription ?? (isDirectory ? "폴더" : "파일")
    }

    public init(url: URL, name: String, isDirectory: Bool, size: Int64 = 0,
                modified: Date = .distantPast, kind: String = "파일") {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modified = modified
        self.kind = kind
    }

    /// The UTF-16 range selected when renaming starts: the stem of a file, or the whole name.
    public var renameRange: NSRange {
        let ns = name as NSString
        let stem = ns.length - ns.pathExtension.utf16.count - 1
        return NSRange(location: 0, length: !isDirectory && stem > 0 && stem < ns.length - 1 ? stem : ns.length)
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

    private static func order(_ lhs: FileEntry, _ rhs: FileEntry, _ column: SortColumn) -> ComparisonResult {
        switch column {
        case .name: .orderedSame
        case .modified: lhs.modified.compare(rhs.modified)
        case .kind: lhs.kind.localizedStandardCompare(rhs.kind)
        case .size: NSNumber(value: lhs.size).compare(NSNumber(value: rhs.size))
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
    let size = entry.isDirectory ? nil : ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file) + " (\(entry.size)바이트)"
    let rows: [(String, String?)] = [
        ("이름", entry.name), ("종류", entry.kind), ("크기", size),
        ("항목 수", entry.isDirectory ? count.map { "\($0)개" } ?? "—" : nil),
        ("만든 날짜", date(attributes?[.creationDate])), ("수정한 날짜", date(attributes?[.modificationDate])),
        ("경로", url.path), ("권한", ((attributes?[.posixPermissions] as? NSNumber)?.intValue).map(permissionText) ?? "—"),
    ]
    return rows.compactMap { label, value in value.map { (label, $0) } }
}
