import XCTest
@testable import IHateFinderCore

/// Makes archives as other programs write them, and opens them.
class ArchiveTestCase: TempTestCase {
    func extract(_ archive: URL, passwords: [String] = []) -> (outcome: Outcome, asked: [Bool]) {
        let answers = Passwords(passwords)
        let outcomes = ops().extract([archive], job: FileJob(), password: answers.next)
        return (outcomes[0], answers.asked)
    }

    func tree(_ url: URL?) -> [String] {
        url.flatMap { try? fm.subpathsOfDirectory(atPath: $0.path).map(\.precomposedStringWithCanonicalMapping).sorted() } ?? []
    }

    /// A zip as Windows used to write it: names in its own encoding, and nothing that says so.
    func oldZip(_ name: String, _ items: [(Data, String)]) throws -> URL {
        var (data, table) = (Data(), Data())
        func put(_ target: inout Data, _ values: [(UInt64, Int)]) {
            for (value, bytes) in values { target += (0..<bytes).map { UInt8(value >> UInt64($0 * 8) & 0xFF) } }
        }
        for (name, content) in items {
            let (content, start) = (Data(content.utf8), UInt64(data.count))
            let common: [(UInt64, Int)] = [(20, 2), (0, 2), (0, 2), (0, 4), (UInt64(crc(content)), 4), (UInt64(content.count), 4), (UInt64(content.count), 4),
                                           (UInt64(name.count), 2), (0, 2)]
            put(&data, [(0x0403_4B50, 4)] + common)
            data += name + content
            put(&table, [(0x0201_4B50, 4), (20, 2)] + common + [(0, 2), (0, 2), (0, 2), (0, 4), (start, 4)])
            table += name
        }
        var end = Data()
        put(&end, [(0x0605_4B50, 4), (0, 4), (UInt64(items.count), 2), (UInt64(items.count), 2), (UInt64(table.count), 4), (UInt64(data.count), 4), (0, 2)])
        let url = try file(name)
        try (data + table + end).write(to: url)
        return url
    }

    func crc(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { sum, byte in (0..<8).reduce(sum ^ UInt32(byte)) { value, _ in value >> 1 ^ (value & 1 == 1 ? 0xEDB8_8320 : 0) } }
    }

    func korean(_ text: String) throws -> Data {
        let encoding = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosKorean.rawValue))
        return try XCTUnwrap(text.data(using: String.Encoding(rawValue: encoding)))
    }

    func run(_ command: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        process.currentDirectoryURL = root
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, command.joined(separator: " "))
    }

    /// A rar with files that are stored as they are, and a folder where there is no text. Up to version 4 a number has a fixed length;
    /// here every number of version 5 is small enough for one byte.
    func rar(_ name: String, _ items: [(name: String, text: String?)], isNew: Bool, isLocked: Bool = false) throws -> URL {
        var bytes: [UInt8] = Array("Rar!\u{1A}\u{07}".utf8)
        bytes += isNew ? [1, 0] + newBlock([1, 0, 0]) : [0] + oldBlock([0x73, 0, 0, 13, 0, 0, 0, 0, 0, 0, 0])
        for (name, text) in items {
            let (name, isFolder) = (Array(name.utf8), text == nil)
            let content = Array((text ?? "").utf8) + [UInt8](repeating: 0, count: isLocked && !isFolder ? 16 - (text ?? "").utf8.count : 0)
            bytes += isNew ? newFile(name, content, isFolder: isFolder, isLocked) : oldFile(name, content, isFolder: isFolder, isLocked)
            bytes += content
        }
        bytes += isNew ? newBlock([5, 0, 0]) : oldBlock([0x7B, 0, 0x40, 7, 0])
        let url = try file(name)
        try Data(bytes).write(to: url)
        return url
    }

    private func newFile(_ name: [UInt8], _ content: [UInt8], isFolder: Bool, _ isLocked: Bool) -> [UInt8] {
        let lock: [UInt8] = isLocked ? [48, 1, 0, 0] + [UInt8](repeating: 15, count: 45) : []
        let size = UInt8(content.count)
        var body: [UInt8] = isLocked ? [2, 3, UInt8(lock.count), size] : [2, 2, size]
        body += isFolder ? [1, size, 0x10] : [4, size, 0x20] + little(crc(Data(content)))
        return newBlock(body + [0, 0, UInt8(name.count)] + name + lock)
    }

    private func oldFile(_ name: [UInt8], _ content: [UInt8], isFolder: Bool, _ isLocked: Bool) -> [UInt8] {
        let size: [UInt8] = [UInt8(content.count), 0, 0, 0]
        var body: [UInt8] = [0x74, (isFolder ? 0xE0 : 0) + (isLocked ? 4 : 0), 0x80, UInt8(32 + name.count), 0]
        body += size + size + [3] + little(crc(Data(content)))
        body += [0, 0, 0x21, 0x5A, 29, 0x30, UInt8(name.count), 0]
        return oldBlock(body + (isFolder ? [0xED, 0x41, 0, 0] : [0xA4, 0x81, 0, 0]) + name)
    }

    private func little(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.littleEndian) { Array($0) } }
    private func oldBlock(_ body: [UInt8]) -> [UInt8] { little(crc(Data(body))).prefix(2) + body }

    private func newBlock(_ body: [UInt8]) -> [UInt8] {
        let sized = [UInt8(body.count)] + body
        return little(crc(Data(sized))) + sized
    }
}

/// Gives one password after another, then none, and remembers whether each question said that the last one was wrong.
private final class Passwords: @unchecked Sendable {
    private var left: [String]
    private(set) var asked: [Bool] = []

    init(_ passwords: [String]) {
        left = passwords
    }

    var next: AskPassword {
        { [self] _, wasWrong in
            asked.append(wasWrong)
            return left.isEmpty ? nil : left.removeFirst()
        }
    }
}
