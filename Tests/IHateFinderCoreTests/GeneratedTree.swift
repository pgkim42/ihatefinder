import Darwin
import Foundation

struct GeneratedTree: Codable {
    fileprivate enum Kind: Codable {
        case empty, nested(depth: Int), file(immutable: Bool), symbolicLink, hardLink

        func payloadName(topLevel: String) -> String? {
            switch self {
            case .empty: nil
            case .file: topLevel
            case .nested: "details.txt"
            case .symbolicLink, .hardLink: "target.txt"
            }
        }
    }

    /// Owns one top-level entry and all the items it needs, so shrinking cannot break links.
    struct Leaf: Codable, CustomStringConvertible {
        private enum CodingKeys: String, CodingKey { case nameBytes, kind, mode, payload }

        let name: String
        private let kind: Kind
        private let mode: Int
        private let payload: Data

        var description: String {
            "\(String(reflecting: name)) (\(kind), mode \(String(mode, radix: 8)))"
        }

        fileprivate init(name: String, kind: Kind, mode: Int, payload: Data) {
            self.name = name
            self.kind = kind
            self.mode = mode
            self.payload = payload
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let bytes = try Self.decodeBytes(.nameBytes, max: 255, from: values)
            guard let name = String(data: bytes, encoding: .utf8), name.utf8.elementsEqual(bytes), Self.isComponent(name) else {
                throw DecodingError.dataCorruptedError(forKey: .nameBytes, in: values, debugDescription: "Invalid filename component")
            }
            let mode = try values.decode(Int.self, forKey: .mode)
            guard mode & 0o400 != 0, mode & ~0o755 == 0 else {
                throw DecodingError.dataCorruptedError(forKey: .mode, in: values, debugDescription: "Unsafe file permissions")
            }
            let kind = try values.decode(Kind.self, forKey: .kind)
            if case .nested(let depth) = kind, !(1...8).contains(depth) {
                throw DecodingError.dataCorruptedError(forKey: .kind, in: values, debugDescription: "Invalid directory depth")
            }
            let payload = try Self.decodeBytes(.payload, max: 4_096, from: values)
            if case .empty = kind {
                guard payload.isEmpty else {
                    throw DecodingError.dataCorruptedError(forKey: .payload, in: values, debugDescription: "Empty directories have no payload")
                }
                guard mode & 0o100 != 0 else {
                    throw DecodingError.dataCorruptedError(forKey: .mode, in: values, debugDescription: "Directory must be searchable")
                }
            }
            self.init(name: name, kind: kind, mode: mode, payload: payload)
        }

        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(Data(name.utf8).base64EncodedString(), forKey: .nameBytes)
            try values.encode(kind, forKey: .kind)
            try values.encode(mode, forKey: .mode)
            try values.encode(payload.base64EncodedString(), forKey: .payload)
        }

        private static func decodeBytes(
            _ key: CodingKeys, max: Int, from values: KeyedDecodingContainer<CodingKeys>
        ) throws -> Data {
            let base64 = try values.decode(String.self, forKey: key)
            guard base64.utf8.count <= (max + 2) / 3 * 4, let bytes = Data(base64Encoded: base64), bytes.count <= max else {
                throw DecodingError.dataCorruptedError(forKey: key, in: values, debugDescription: "Invalid or oversized Base64 data")
            }
            return bytes
        }

        private static func isComponent(_ name: String) -> Bool {
            !name.isEmpty && name != "." && name != ".." && !name.utf8.contains(0) && !name.utf8.contains(47)
                && !name.unicodeScalars.contains { $0.properties.isDefaultIgnorableCodePoint }
        }

        fileprivate func create(at folder: Int32) throws {
            switch kind {
            case .file(let immutable):
                try writeFile(name, at: folder, immutable: immutable)
            case .empty:
                try withDirectory(name, at: folder, mode: mode_t(mode)) { _ in }
            case .nested(let depth):
                try withDirectory(name, at: folder) { try createNested(at: $0, level: 0, depth: depth) }
            case .symbolicLink, .hardLink:
                try withDirectory(name, at: folder) { directory in
                    try writeFile("target.txt", at: directory)
                    if case .symbolicLink = kind {
                        guard symlinkat("target.txt", directory, "link.txt") == 0 else { throw treePOSIXError() }
                    } else {
                        guard linkat(directory, "target.txt", directory, "link.txt", 0) == 0 else { throw treePOSIXError() }
                    }
                }
            }
        }

        private func createNested(at folder: Int32, level: Int, depth: Int) throws {
            if level == depth {
                try writeFile("details.txt", at: folder)
            } else {
                try withDirectory("level-\(level)", at: folder) { try createNested(at: $0, level: level + 1, depth: depth) }
            }
        }

        private func withDirectory(
            _ component: String, at folder: Int32, mode: mode_t = 0o755, create: (Int32) throws -> Void
        ) throws {
            guard mkdirat(folder, component, 0o700) == 0 else { throw treePOSIXError() }
            let directory = openat(folder, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard directory >= 0 else { throw treePOSIXError() }
            defer { _ = close(directory) }
            try create(directory)
            guard fchmod(directory, mode) == 0 else { throw treePOSIXError() }
        }

        private func writeFile(_ component: String, at folder: Int32, immutable: Bool = false) throws {
            // Pass UTF-8 directly to Darwin, not through Foundation's path normalization.
            let descriptor = openat(folder, component, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw treePOSIXError() }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: payload)
            guard fchmod(descriptor, mode_t(mode)) == 0 else { throw treePOSIXError() }
            if immutable, fchflags(descriptor, UInt32(UF_IMMUTABLE)) != 0 { throw treePOSIXError() }
            try handle.close()
        }
    }

    private enum CodingKeys: String, CodingKey { case leaves }

    var leaves: [Leaf]

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        var groups = try values.nestedUnkeyedContainer(forKey: .leaves)
        var leaves: [Leaf] = []
        var aliases: Set<String> = []
        while !groups.isAtEnd {
            guard leaves.count < 24 else {
                throw DecodingError.dataCorruptedError(in: groups, debugDescription: "Too many tree groups")
            }
            let leaf = try groups.decode(Leaf.self)
            let alias = leaf.name.precomposedStringWithCanonicalMapping.folding(
                options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX")
            )
            guard aliases.insert(alias).inserted else {
                throw DecodingError.dataCorruptedError(in: groups, debugDescription: "Duplicate or aliased filename")
            }
            leaves.append(leaf)
        }
        self.leaves = leaves
    }

    init(seed: UInt64) {
        let id = String(seed, radix: 16)
        let regular = Kind.file(immutable: false)
        // Use distinct suffixes even when APFS folds case or equates canonical spellings.
        let entries: [(String, Kind)] = [
            ("empty-\(id)", .empty),
            ("nested-\(id)", .nested(depth: 1 + Int(seed % 3))),
            ("보고서-nfc-\(id).txt", regular),
            ("보고서".decomposedStringWithCanonicalMapping + "-nfd-\(id).txt", regular),
            ("cafe\u{0301}-accent-\(id).txt", regular),
            ("REPORT-\(id).TXT", regular),
            ("report-draft-\(id).txt", regular),
            ("symbolic-link-\(id)", .symbolicLink),
            ("hard-link-\(id)", .hardLink),
            ("locked-\(id).txt", .file(immutable: true))
        ]
        let modes = [0o600, 0o640, 0o644, 0o444, 0o751]
        if seed >= 24 {
            var random = TreeRandom(state: seed)
            leaves = Self.stressLeaves(entries, random: &random)
            return
        }
        let offset = Int(seed % UInt64(entries.count))
        // Seed zero covers everything; other seeds omit a rotating slice of the groups.
        let omitted = seed == 0 ? 0 : 1 + Int(seed % 4)
        leaves = entries.enumerated().compactMap { index, entry in
            guard (index + offset) % entries.count >= omitted else { return nil }
            let (name, kind) = entry
            guard let file = kind.payloadName(topLevel: name) else {
                return Leaf(name: name, kind: kind, mode: 0o755, payload: Data())
            }
            let payload = Data("\(name)/\(file)\n".utf8)
            return Leaf(name: name, kind: kind, mode: modes[(index + offset) % modes.count], payload: payload)
        }
    }

    private static func stressLeaves(_ entries: [(String, Kind)], random: inout TreeRandom) -> [Leaf] {
        let subset = random.next()
        return entries.enumerated().compactMap { index, entry in
            guard subset & (1 << index) != 0 else { return nil }
            let (name, template) = entry
            let kind: Kind
            if case .nested = template { kind = .nested(depth: 1 + Int(random.next() % 8)) } else { kind = template }
            let mode = 0o400 | Int(random.next() & 0o355)
            if case .empty = kind {
                return Leaf(name: name, kind: kind, mode: mode | 0o100, payload: Data())
            }
            let length = Int(random.next() % 129)
            let payload = Data((0..<length).map { _ in UInt8(truncatingIfNeeded: random.next()) })
            return Leaf(name: name, kind: kind, mode: mode, payload: payload)
        }
    }

    /// Creates the current subset inside an existing empty directory without changing its permissions.
    func create(at folder: URL) throws {
        let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw treePOSIXError() }
        defer { _ = close(directory) }
        for leaf in leaves { try leaf.create(at: directory) }
    }
}

private func treePOSIXError() -> NSError {
    NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
}

private struct TreeRandom {
    var state: UInt64

    mutating func next() -> UInt64 {
        // SplitMix64 gives independent fixture choices even for consecutive seeds.
        state &+= 0x9e3779b97f4a7c15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xbf58476d1ce4e5b9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94d049bb133111eb
        return mixed ^ (mixed >> 31)
    }
}
