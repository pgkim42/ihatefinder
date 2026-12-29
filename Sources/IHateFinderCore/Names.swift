import Foundation

extension String {
    /// Reserve room for the generated suffix without splitting a character or dropping the number.
    func appendingNameSuffix(_ suffix: String, in folder: URL, beforeExtension: Bool = false) -> String {
        let type = beforeExtension ? fileExtension : ""
        var stem = type.isEmpty ? self : (self as NSString).deletingPathExtension
        var tail = type.isEmpty ? suffix : suffix + "." + type
        // APFS accepts multibyte names that exceed NAME_MAX bytes.
        var info = stat()
        while !stem.isEmpty, stem.utf8.count + tail.utf8.count > Int(NAME_MAX),
              lstat(folder.appendingPathComponent(stem + tail).path, &info) != 0, errno == ENAMETOOLONG {
            if stem.count == 1, tail != suffix {
                stem = self
                tail = suffix
            }
            stem.removeLast()
        }
        return stem + tail
    }

    /// The end of a file's name that says what it is. `보고서 1.2 최종` and `메모 v1.3` have none, although there is a dot in them.
    public var fileExtension: String {
        let type = (self as NSString).pathExtension
        return type.contains(where: \.isWhitespace) || (type.count < 3 && type.allSatisfy(\.isNumber)) ? "" : type
    }
}

/// What someone typed to find names. Every word has to match, in any order: one with `*` or `?` the whole name,
/// any other a part of it. Quotes keep spaces in a word, and `ext:pdf` is the end of a name. A name matches without its spaces too:
/// people write 최종 보고서 and 최종보고서.
public struct NamePattern: Equatable, Sendable {
    private enum Word: Equatable, Sendable {
        case part(String)
        case glob([Character])
        case fileExtension([Character])
        /// With what was typed for its last character, which may still grow into another syllable.
        case hangul([UInt16], last: [UInt16], ignoresSpaces: Bool)

        var ignoresSpaces: Bool {
            switch self {
            case .part(let text): !text.contains(where: \.isWhitespace)
            case .hangul(_, _, let ignoresSpaces): ignoresSpaces
            case .glob, .fileExtension: false
            }
        }
    }

    private let words: [Word]

    public init(_ query: String) {
        words = Self.split(query).map { word in
            let units = word.plainUnits
            if word.lowercased().hasPrefix("ext:"), word.count > 4 {
                let suffix = word.dropFirst(4)
                let pattern = suffix.hasPrefix("*.") ? suffix.dropFirst(2) : suffix.drop { $0 == "." }
                return .fileExtension(String(pattern).bareUnits)
            }
            if word.contains(where: { $0 == "*" || $0 == "?" }) { return .glob(word.bareUnits) }
            guard units.contains(where: { Hangul.isSyllable($0) || Hangul.isLetter($0) }) else { return .part(word) }
            let typed = units.flatMap { Hangul.isSyllable($0) ? [$0] : Hangul.letters($0) }
            return .hangul(typed, last: typed.last.map(Hangul.letters) ?? [], ignoresSpaces: !word.contains(where: \.isWhitespace))
        }
    }

    public var isEmpty: Bool { words.isEmpty }

    public func matches(_ name: String) -> Bool {
        words.allSatisfy { word in
            if Self.matches(name, word) { return true }
            return name.utf8.contains(32) && word.ignoresSpaces && Self.matches(name.replacingOccurrences(of: " ", with: ""), word)
        }
    }

    private static func matches(_ name: String, _ word: Word) -> Bool {
        switch word {
        case .part(let text): return name.localizedStandardContains(text)
        case .glob(let pattern): return glob(pattern, name.bareUnits)
        case .fileExtension(let pattern):
            let type = name.fileExtension
            return !type.isEmpty && glob(pattern, type.bareUnits)
        case let .hangul(typed, last, _): return contains(name, typed, last)
        }
    }

    private static func split(_ query: String) -> [String] {
        var (words, word, quoted) = ([String](), "", false)
        for character in query {
            if character == "\"" {
                quoted.toggle()
            } else if character.isWhitespace, !quoted {
                words.append(word)
                word = ""
            } else {
                word.append(character)
            }
        }
        return (words + [word]).filter { !$0.isEmpty }
    }

    /// `*` stands for any run of characters and `?` for one.
    private static func glob(_ pattern: [Character], _ name: [Character]) -> Bool {
        var (place, position) = (0, 0)
        var retry: (place: Int, position: Int)?
        while position < name.count {
            if place < pattern.count, pattern[place] == "*" {
                retry = (place, position)
                place += 1
            } else if place < pattern.count, pattern[place] == "?" || pattern[place] == name[position] {
                (place, position) = (place + 1, position + 1)
            } else if let back = retry {
                (place, position) = (back.place + 1, back.position + 1)
                retry = (back.place, position)
            } else {
                return false
            }
        }
        return pattern[place...].allSatisfy { $0 == "*" }
    }

    /// A lone consonant stands for any syllable it begins, so ㅎㄱ finds 한글. The last syllable may be unfinished:
    /// 하 finds 한글, and 한 finds 하나.
    private static func contains(_ name: String, _ word: [UInt16], _ last: [UInt16]) -> Bool {
        // Most names on a developer's disk have no Hangul at all.
        guard !name.utf8.allSatisfy({ $0 < 0x80 }) else { return false }
        let units = name.plainUnits
        guard units.count >= word.count, let end = word.last else { return false }
        return (0...(units.count - word.count)).contains { start in
            for offset in 0..<(word.count - 1) where !isSame(units[start + offset], word[offset]) { return false }
            let place = start + word.count - 1
            guard Hangul.isSyllable(end) else { return isSame(units[place], end) }
            guard Hangul.initial(units[place]) == last.first else { return false }
            return units[place..<min(units.count, place + 2)].flatMap(Hangul.letters).starts(with: last)
        }
    }

    private static func isSame(_ unit: UInt16, _ typed: UInt16) -> Bool {
        unit == typed || (Hangul.isConsonant(typed) && Hangul.initial(unit) == typed)
    }
}

/// Finds an item by the first letters of its name, typed in a row. A Hangul name is found before a syllable is complete,
/// by its initial consonants alone, and with the other input source on.
public struct TypeSelection: Sendable {
    private var typed = ""
    private var last = -Double.infinity

    public init() {}

    /// Whether another key would still belong to the same name.
    public func isTyping(at time: Double) -> Bool { !typed.isEmpty && time - last < 1 }

    /// The row for `text` added to what was typed within the last second. The same key again goes on to the next match.
    public mutating func type(_ text: String, at time: Double, in names: [String], from selected: Int?) -> Int? {
        typed = time - last < 1 ? typed + text : text
        last = time
        let repeats = Set(typed).count == 1 && typed.count > 1
        let (query, start) = (repeats ? String(typed.prefix(1)) : typed, (selected ?? 0) + (repeats || typed.count == 1 && selected != nil ? 1 : 0))
        guard !names.isEmpty else { return nil }
        let rows = names.indices.map { ($0 + start) % names.count }
        // One key makes at most one character, so the beginning of a name is enough.
        let beginning = { (row: Int) in String(names[row].prefix(query.count)).plainUnits }
        let strokes = Hangul.strokes(query.plainUnits)
        return rows.first { names[$0].range(of: query, options: [.anchored, .caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil }
            ?? rows.first { Hangul.strokes(beginning($0)).starts(with: strokes) }
            ?? rows.first { Hangul.strokes(beginning($0).map(Hangul.initial)).starts(with: strokes) }
    }
}
