import CoreServices
import Foundation

/// What to look for through Spotlight, on the whole Mac or in the open folder.
public struct SpotlightQuery: Equatable, Sendable {
    public enum Kind: Int, CaseIterable, Sendable {
        case any, folder, document, image, movie, audio, pdf, app, archive

        public var title: String {
            switch self {
            case .any: "종류 전체"
            case .folder: "폴더"
            case .document: "문서"
            case .image: "이미지"
            case .movie: "동영상"
            case .audio: "오디오"
            case .pdf: "PDF"
            case .app: "앱"
            case .archive: "압축 파일"
            }
        }

        /// Uniform types, any of which an item may conform to. Hancom documents have no common document type.
        var types: [String] {
            switch self {
            case .any: []
            case .folder: ["public.folder"]
            case .document: ["public.text", "public.composite-content", "public.presentation", "public.spreadsheet", "org.libreoffice.hwp-document"]
            case .image: ["public.image"]
            case .movie: ["public.movie"]
            case .audio: ["public.audio"]
            case .pdf: ["com.adobe.pdf"]
            case .app: ["com.apple.application-bundle"]
            case .archive: ["public.archive"]
            }
        }
    }

    /// When an item was last changed.
    public enum Age: Int, CaseIterable, Sendable {
        case any, today, week, month, year

        public var title: String {
            switch self {
            case .any: "날짜 전체"
            case .today: "오늘"
            case .week: "최근 7일"
            case .month: "최근 30일"
            case .year: "올해"
            }
        }

        var start: String? {
            switch self {
            case .any: nil
            case .today: "$time.today"
            case .week: "$time.today(-7)"
            case .month: "$time.today(-30)"
            case .year: "$time.this_year"
            }
        }
    }

    public var text: String
    public var namesOnly: Bool
    public var kind: Kind
    public var age: Age
    /// Only in the open folder and the folders in it.
    public var isInside: Bool

    public init(_ text: String, namesOnly: Bool = false, kind: Kind = .any, age: Age = .any, isInside: Bool = false) {
        self.text = text
        self.namesOnly = namesOnly
        self.kind = kind
        self.age = age
        self.isInside = isInside
    }

    /// The query in Spotlight's language; nil when nothing was asked for.
    var expression: String? {
        let words = text.split(whereSeparator: \.isWhitespace).map { word in
            let literal = word.unicodeScalars.reduce(into: "") { result, scalar in
                if ["\\", "\"", "*", "?"].contains(scalar) { result.append("\\") }
                result.unicodeScalars.append(scalar)
            }
            let name = "kMDItemFSName == \"*\(literal)*\"cd || kMDItemDisplayName == \"*\(literal)*\"cd"
            return "(\(name)" + (namesOnly ? ")" : " || kMDItemTextContent == \"\(literal)*\"cdw)")
        }
        var types = kind.types.map { "kMDItemContentTypeTree == \"\($0)\"" }
        if kind == .document { types += ["hwp", "hwpx"].map { "kMDItemFSName == \"*.\($0)\"c" } }
        let conditions = words + (types.isEmpty ? [] : ["(" + types.joined(separator: " || ") + ")"])
            + [age.start.map { "kMDItemFSContentChangeDate >= \($0)" }].compactMap { $0 }
        return conditions.isEmpty ? nil : conditions.joined(separator: " && ")
    }
}

/// Where a search looks, and for what.
public enum SearchQuery: Equatable, Sendable {
    /// Names in the folder and its subfolders, read from the disk.
    case subfolders(String)
    case mac(SpotlightQuery)

    public var text: String {
        switch self {
        case .subfolders(let text): text
        case .mac(let query): query.text
        }
    }

    public var isEmpty: Bool {
        switch self {
        case .subfolders(let text): text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .mac(let query): query.expression == nil
        }
    }
}

extension FileOps {
    static let spotlightLimit = 1000

    /// Runs a query to its end, in one folder or everywhere. It cannot be stopped, but is over in a second or so.
    public static let systemSpotlight: @Sendable (String, URL?, Int) throws -> [URL] = { expression, folder, limit in
        guard let query = MDQueryCreate(kCFAllocatorDefault, expression as CFString, nil, nil) else {
            throw Problem("Spotlight가 검색어를 이해하지 못했습니다.")
        }
        MDQuerySetSearchScope(query, [folder.map { $0.path as CFString } ?? kMDQueryScopeComputer as Any] as CFArray, 0)
        MDQuerySetMaxCount(query, limit)
        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { throw Problem("Spotlight 검색을 시작하지 못했습니다.") }
        return (0..<MDQueryGetResultCount(query)).compactMap { index in
            let item = unsafeBitCast(MDQueryGetResultAtIndex(query, index), to: MDItem.self)
            return (MDItemCopyAttribute(item, kMDItemPath) as? String).map { URL(fileURLWithPath: $0) }
        }
    }

    /// Finds items by what the index knows of them. Those it still lists but that are gone, or that cannot be read, are left out.
    public func searchMac(_ query: SpotlightQuery, from folder: URL, includeHidden: Bool, sort: Sort,
                          job: FileJob) throws -> (entries: [FileEntry], issues: [String]) {
        try job.check()
        guard let expression = query.expression else { return ([], []) }
        let scope = query.isInside ? folder.resolvingSymlinksInPath() : nil
        let found = try spotlight(expression, scope, Self.spotlightLimit)
        try job.check()
        let prefix = scope.map { $0.path == "/" ? "/" : $0.path + "/" }
        var known = Set<String>()
        let entries = found.compactMap { url -> FileEntry? in
            let item = url.standardizedFileURL
            guard prefix.map(item.path.hasPrefix) ?? true, known.insert(item.path).inserted, !Stage.contains(item) else { return nil }
            return try? FileEntry(item, includeHidden: includeHidden)
        }
        let limited = found.count >= Self.spotlightLimit
        return (entries.sorted(by: sort), limited ? ["결과가 많아 \(Self.spotlightLimit)개까지만 표시합니다. 낱말이나 조건을 더하십시오."] : [])
    }
}
