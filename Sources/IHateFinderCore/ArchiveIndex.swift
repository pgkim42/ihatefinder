import Foundation

/// A zip's own table of contents: how much is inside, and how names are written that are not in UTF-8.
struct ZipIndex {
    let total: Int64
    /// Nil when every name is in UTF-8.
    let charset: String?
    let isEncrypted: Bool
    /// bsdtar treats a literal Unix backslash as a Windows separator. ditto preserves it but logs no directory names.
    let literalPaths: [String]
    private let sums: [Int64]

    func bytes(through count: Int) -> Int64 { sums.isEmpty || count <= 0 ? 0 : sums[min(count, sums.count) - 1] }

    /// Nil for anything that is not a zip.
    init?(_ url: URL) {
        guard let file = try? FileHandle(forReadingFrom: url), let end = try? file.seekToEnd() else { return nil }
        defer { try? file.close() }
        let read = { (offset: UInt64, count: Int) -> Data? in
            guard offset <= end, (try? file.seek(toOffset: offset)) != nil else { return nil }
            return (try? file.read(upToCount: count)).map { Data($0) }
        }
        // The end record can be followed by a comment of up to 64 KB.
        let tailStart = end - min(end, 65_557)
        guard let tail = read(tailStart, 65_557), let mark = tail.range(of: Data([0x50, 0x4B, 5, 6]), options: .backwards)?.lowerBound,
              var size = tail.number(mark + 12, 4) else { return nil }
        var place = tailStart + UInt64(mark)
        // Large zips have a longer end record, and an extra one that says where that is.
        if size == 0xFFFF_FFFF || tail.number(mark + 10, 2) == 0xFFFF, mark >= 20, tail.number(mark - 20, 4) == 0x0706_4B50,
           let far = tail.number(mark - 12, 8), let record = read(UInt64(far), 56), record.number(0, 4) == 0x0606_4B50, let large = record.number(40, 8) {
            (size, place) = (large, UInt64(far))
        }
        guard size >= 0, size <= 1 << 30, UInt64(size) <= place, let table = read(place - UInt64(size), size) else { return nil }
        var entries: [(offset: Int, size: Int64, name: Range<Int>)] = []
        var foreign: [Data] = []
        var needsLiteralPaths = false
        var encrypted = false
        var at = 0
        while table.number(at, 4) == 0x0201_4B50, let flags = table.number(at + 8, 2), let bytes = table.number(at + 24, 4),
              let length = table.number(at + 28, 2), let extra = table.number(at + 30, 2), let comment = table.number(at + 32, 2),
              let offset = table.number(at + 42, 4), at + 46 + length <= table.count {
            let range = at + 46..<at + 46 + length
            let name = table.subdata(in: range)
            needsLiteralPaths = needsLiteralPaths || (table[at + 5] == 3 && name.contains(UInt8(ascii: "\\")))
            encrypted = encrypted || flags & 1 != 0
            if flags & 0x800 == 0, String(data: name, encoding: .utf8) == nil { foreign.append(name) }
            entries.append((offset, Int64(bytes), range))
            at += 46 + length + extra + comment
        }
        guard !entries.isEmpty || size == 0 else { return nil }
        // The tool goes through the items in the order of their data.
        var sum: Int64 = 0
        sums = entries.sorted { $0.offset < $1.offset }.map { sum += $0.size; return sum }
        total = sum
        charset = foreign.isEmpty ? nil : Self.charset(of: foreign)
        isEncrypted = encrypted
        // Only bsdtar can ask for a password through our pipe and decode legacy character sets.
        literalPaths = needsLiteralPaths && !encrypted && foreign.isEmpty
            ? entries.compactMap { String(bytes: table[$0.name], encoding: .utf8) } : []
    }

    /// Windows used to write names in the encoding of its language. Korean first: many names would pass as more than one.
    private static func charset(of names: [Data]) -> String {
        let candidates: [(String, CFStringEncodings)] = [("CP949", .dosKorean), ("CP932", .dosJapanese), ("CP936", .dosChineseSimplif)]
        return candidates.first { _, encoding in
            let known = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
            return names.allSatisfy { String(data: $0, encoding: known) != nil }
        }?.0 ?? "CP437"
    }
}

/// The headers of a rar, which say whether it takes a password. The system's tool has no way to ask for one: it leaves files
/// of the right size with nothing in them that can be read, and does not always say so.
enum RarIndex {
    private struct Block {
        let isLocked: Bool
        let length: Int
    }

    static func isLocked(_ url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        let read = { (place: Int, count: Int) -> Data in
            guard (try? file.seek(toOffset: UInt64(place))) != nil else { return Data() }
            return (try? file.read(upToCount: count)).flatMap { $0 }.map { Data($0) } ?? Data()
        }
        let start = read(0, 8)
        guard start.starts(with: Data("Rar!\u{1A}\u{07}".utf8)) else { return false }
        let isNew = start.number(6, 2) == 1
        var place = isNew ? 8 : 7
        while let block = isNew ? new(at: place, read) : old(read(place, 64)) {
            if block.isLocked { return true }
            place += block.length
        }
        return false
    }

    /// Up to version 4, a block has a type, flags, its size, and then the size of the data after it.
    private static func old(_ head: Data) -> Block? {
        guard let type = head.number(2, 1), let flags = head.number(3, 2), let size = head.number(5, 2), size >= 7, type != 0x7B else { return nil }
        let data = flags & 0x8000 == 0 ? 0 : head.number(7, 4) ?? 0
        let isFile = type == 0x74
        let far = isFile && flags & 0x100 != 0 ? min(head.number(32, 4) ?? 0, 1 << 20) << 32 : 0
        return Block(isLocked: isFile && flags & 4 != 0 || type == 0x73 && flags & 0x80 != 0, length: size + data + far)
    }

    /// From version 5 on, numbers have any length, and a header can end in records. The one of the first kind on a file is about its password.
    private static func new(at place: Int, _ read: (Int, Int) -> Data) -> Block? {
        var (head, at) = (read(place, 512), 4)
        guard let size = head.number(from: &at), (1...1 << 21).contains(size) else { return nil }
        let end = at + size
        if end > head.count { head = read(place, end) }
        guard let type = head.number(from: &at), let flags = head.number(from: &at), type != 5 else { return nil }
        let extra = flags & 1 == 0 ? 0 : head.number(from: &at) ?? 0
        let data = flags & 2 == 0 ? 0 : head.number(from: &at) ?? 0
        var (record, isLocked) = (end - extra, type == 4)
        while type == 2, record >= at, record < end, let length = head.number(from: &record), length > 0 {
            var kind = record
            isLocked = isLocked || head.number(from: &kind) == 1
            record += length
        }
        return Block(isLocked: isLocked, length: end + data)
    }
}

extension Data {
    /// A little-endian number at `offset`, or nil past the end.
    fileprivate func number(_ offset: Int, _ bytes: Int) -> Int? {
        guard offset >= 0, offset + bytes <= count else { return nil }
        let value = self[startIndex + offset..<startIndex + offset + bytes].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return Int(exactly: value)
    }

    /// The number at `offset`, seven bits in each byte while the eighth says that more follow. Moves on to what comes after it.
    fileprivate func number(from offset: inout Int) -> Int? {
        var value = 0
        for shift in stride(from: 0, to: 56, by: 7) {
            guard let byte = number(offset, 1) else { return nil }
            offset += 1
            value |= (byte & 0x7F) << shift
            if byte & 0x80 == 0 { return value }
        }
        return nil
    }
}
