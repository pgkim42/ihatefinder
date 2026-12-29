import Darwin
import Foundation

/// What goes into a zip, written down for tar: composed names, so Hangul arrives in one piece on Windows, and no Mac-only files.
struct ZipContents {
    private(set) var text = "#mtree\n"
    private(set) var total: Int64 = 0
    /// The bytes up to and including each item.
    private var sums: [Int64] = []
    private var names = Set<String>()
    private var sources: [(path: String, info: Stat)] = []

    init(_ items: [Mark], job: FileJob) throws {
        for item in items {
            try job.check()
            guard item.isCurrent else { throw Problem("‘\(item.url.lastPathComponent)’이(가) 바뀌어 압축하지 않았습니다.") }
            guard !Stage.protects(item.url) else { throw Stage.unavailable }
            try add(item.url, job: job)
        }
    }

    func bytes(through count: Int) -> Int64 { sums.isEmpty || count <= 0 ? 0 : sums[min(count, sums.count) - 1] }

    /// The archiver reopens each path after the manifest is built. A replacement must not silently join the ZIP.
    func checkSources(job: FileJob) throws {
        for (path, info) in sources {
            try job.check()
            try info.checkUnchanged(URL(fileURLWithPath: path, isDirectory: info.isDirectory))
        }
    }

    /// Items picked from different folders can share a name; the later ones get a number.
    private mutating func add(_ item: URL, job: FileJob) throws {
        let type = try Stat(item.path).isDirectory ? "" : item.lastPathComponent.fileExtension
        let stem = type.isEmpty ? item.lastPathComponent : item.deletingPathExtension().lastPathComponent
        var (name, number) = (item.lastPathComponent, 1)
        while !names.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted {
            name = "\(stem) (\(number))" + (type.isEmpty ? "" : ".\(type)")
            number += 1
        }
        try add(item.path, as: name, job: job)
    }

    private mutating func add(_ path: String, as name: String, job: FileJob) throws {
        try job.check()
        let info = try Stat(path)
        sources.append((path, info))
        let common = "mode=\(String(info.raw.st_mode & 0o7777, radix: 8)) time=\(info.raw.st_mtimespec.tv_sec).0"
        let name = Self.escaped(name.precomposedStringWithCanonicalMapping)
        if info.isLink {
            let target = try FileManager.default.destinationOfSymbolicLink(atPath: path).precomposedStringWithCanonicalMapping
            append("\(name) type=link link=\(Self.escaped(target)) \(common)", 0)
        } else if info.isDirectory {
            append("\(name) type=dir \(common)", 0)
            for child in try FolderWalk.read(path).map(\.name).sorted() {
                let source = path + "/" + child
                if !Stage.isStage(at: source), !isFinderStore(child, in: path), !isAppleDouble(source) { try add(source, as: child, job: job) }
            }
            text += "..\n"
        } else if info.raw.st_mode & S_IFMT == S_IFREG {
            append("\(name) type=file \(common) size=\(info.raw.st_size) contents=\(Self.escaped(path))", Int64(info.raw.st_size))
        } else {
            throw Problem("ZIP으로 압축할 수 없는 항목이 있어 압축 파일을 만들지 않았습니다: \(path)")
        }
    }

    private mutating func append(_ line: String, _ bytes: Int64) {
        text += line + "\n"
        total += bytes
        sums.append(total)
    }

    private static func escaped(_ text: String) -> String {
        text.utf8.map { byte in
            (0x21...0x7E).contains(byte) && !["\\", "#", "="].contains(UnicodeScalar(byte)) ? String(UnicodeScalar(byte))
                : "\\" + String(repeating: "0", count: 3 - String(byte, radix: 8).count) + String(byte, radix: 8)
        }.joined()
    }
}
