import Foundation

/// Putting trashed items back where they came from.
extension FileOps {
    /// Moves items out of the Trash to where they were, making folders that are gone. `known` places come first: the system
    /// writes its own record a moment after an item was trashed. Goes on after a failure, since the items do not depend on each other.
    public func putBack(_ items: [URL], known: [UndoStep] = [], job: FileJob, resolve: Resolve) -> [Outcome] {
        var records: [URL: [String: String]] = [:]
        return items.enumerated().flatMap { index, item -> [Outcome] in
            guard !job.isCancelled else { return [.unprocessed(item)] }
            job.start(item, item: index, of: items.count)
            return attemptAll(item) {
                let (bin, name) = (item.deletingLastPathComponent(), item.lastPathComponent.precomposedStringWithCanonicalMapping)
                let places = records[bin] ?? Self.places(in: bin)
                records[bin] = places
                guard let target = Self.place(of: item, known) ?? places[name].map(Self.volume(of: bin).appendingPathComponent).map(Stage.home) else {
                    return [.skipped(item, reason: "‘\(item.lastPathComponent)’: 원래 위치 기록이 없습니다. 잘라두기나 드래그로 원하는 폴더에 꺼내십시오.")]
                }
                guard exists(item) else { throw Problem("원본 항목이 없습니다.") }
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                // Only the system can put something into the Trash, so undoing does not simply move it there.
                return try place(item, at: target, move: true, job: job, resolve: resolve).map { outcome in
                    guard case let .done(source, place, steps, warning) = outcome else { return outcome }
                    let undo = steps.map { $0.mark.url == place ? .trash($0.mark, ifEmpty: isEmptyFolder(place)) : $0 }
                    return .done(source, to: place, undo: undo, warning: warning)
                }
            }
        }
    }

    /// Where an operation of this session took the item from. Something else can have its name in the Trash by now.
    private static func place(of item: URL, _ steps: [UndoStep]) -> URL? {
        let id = FileID(item)
        return steps.compactMap { step -> (Mark, URL)? in
            switch step {
            case .trash: nil
            case let .move(mark, back), let .restore(_, mark, back): (mark, back)
            }
        }.last { $0.0.url.path == item.path && $0.0.id != nil && $0.0.id == id }?.1
    }

    /// Where the items of a Trash folder were, by name, relative to their disk.
    private static func places(in bin: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: bin.appendingPathComponent(".DS_Store")) else { return [:] }
        return (try? FolderRecords(data))?.places ?? [:]
    }

    private static func volume(of bin: URL) -> URL {
        let parts = bin.pathComponents
        guard let index = parts.firstIndex(of: ".Trashes") else { return URL(fileURLWithPath: "/", isDirectory: true) }
        return URL(fileURLWithPath: NSString.path(withComponents: Array(parts[..<index])), isDirectory: true)
    }
}

/// The records of a `.DS_Store`: a tree of blocks, each holding properties of items by name.
/// https://metacpan.org/dist/Mac-Finder-DSStore/view/DSStoreFormat.pod
struct FolderRecords {
    private struct Damaged: Error {}
    /// Reads big-endian values one after another, never past the end.
    private struct Reader {
        let data: Data
        var place: Int

        mutating func bytes(_ count: Int) throws -> Data {
            guard count >= 0, place >= 0, count <= data.count - place else { throw Damaged() }
            defer { place += count }
            return data.subdata(in: data.startIndex + place..<data.startIndex + place + count)
        }

        mutating func number() throws -> Int { try bytes(4).reduce(0) { $0 << 8 | Int($1) } }
        mutating func word() throws -> String { String(bytes: try bytes(4), encoding: .isoLatin1) ?? "" }
        mutating func text() throws -> String { String(data: try bytes(try number() * 2), encoding: .utf16BigEndian) ?? "" }
    }

    private let data: Data
    private var blocks: [Int] = []
    private var folders: [String: String] = [:]
    private var names: [String: String] = [:]

    /// The original paths of trashed items, by the names they have now.
    var places: [String: String] {
        folders.reduce(into: [:]) { places, folder in
            places[folder.key] = (folder.value as NSString).appendingPathComponent(names[folder.key] ?? folder.key)
        }
    }

    init(_ data: Data) throws {
        self.data = data
        var header = Reader(data: data, place: 4)
        guard try header.word() == "Bud1" else { throw Damaged() }
        var root = Reader(data: data, place: try header.number() + 4)
        let count = try root.number()
        _ = try root.number()
        guard count <= data.count / 4 else { throw Damaged() }
        blocks = try (0..<count).map { _ in try root.number() }
        // The table of blocks takes whole pages of 256.
        _ = try root.bytes((256 - count % 256) % 256 * 4)
        for _ in 0..<(try root.number()) {
            let name = String(bytes: try root.bytes(Int(try root.bytes(1).first ?? 0)), encoding: .isoLatin1)
            let block = try root.number()
            guard name == "DSDB" else { continue }
            var tree = try reader(block)
            var visited = Set<Int>()
            try visit(try tree.number(), &visited)
        }
    }

    private func reader(_ block: Int) throws -> Reader {
        guard blocks.indices.contains(block) else { throw Damaged() }
        return Reader(data: data, place: blocks[block] & ~0x1F + 4)
    }

    private mutating func visit(_ block: Int, _ visited: inout Set<Int>) throws {
        guard visited.insert(block).inserted else { throw Damaged() }
        var node = try reader(block)
        let last = try node.number()
        for _ in 0..<(try node.number()) {
            if last != 0 { try visit(try node.number(), &visited) }
            try readRecord(&node)
        }
        if last != 0 { try visit(last, &visited) }
    }

    private mutating func readRecord(_ node: inout Reader) throws {
        let name = try node.text().precomposedStringWithCanonicalMapping
        let property = try node.word()
        switch try node.word() {
        case "bool": _ = try node.bytes(1)
        case "long", "shor", "type": _ = try node.bytes(4)
        case "comp", "dutc": _ = try node.bytes(8)
        case "blob": _ = try node.bytes(try node.number())
        case "ustr":
            let text = try node.text()
            if property == "ptbL" { folders[name] = text }
            if property == "ptbN" { names[name] = text }
        default: throw Damaged()
        }
    }
}
