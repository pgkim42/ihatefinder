import Foundation
import XCTest
@testable import IHateFinderCore

/// A temporary folder with a stand-in Trash. Tests never touch the real Trash or home folder.
class TempTestCase: XCTestCase {
    let fm = FileManager.default
    var root: URL!
    var bin: URL!

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("ihf-\(UUID())", isDirectory: true)
        bin = root.appendingPathComponent(".bin", isDirectory: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try fm.removeItem(at: root)
    }

    /// Ops whose only Trash is `bin`; `sameVolume` can pretend a move crosses volumes.
    func ops(sameVolume: Bool = true, failTrash: Set<String> = []) -> FileOps {
        var ops = FileOps(trash: binTrash(bin, failing: failTrash), sameVolume: { _, _ in sameVolume })
        ops.trashFolder = bin
        // Emptying it would take along what lies in the Trash of a connected disk.
        ops.otherTrashes = { [] }
        return ops
    }

    @discardableResult
    func file(_ path: String, _ text: String = "x") throws -> URL {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    @discardableResult
    func folder(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url.standardizedFileURL
    }

    func text(_ url: URL) -> String? {
        (try? Data(contentsOf: url)).flatMap { String(bytes: $0, encoding: .utf8) }
    }

    func names(_ url: URL) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).filter { $0 != ".bin" }.sorted()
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

    func denyWriting(_ item: URL) throws {
        try run(["/bin/chmod", "+a", "group:everyone deny write", item.path])
        XCTAssertFalse(fm.isWritableFile(atPath: item.path))
    }
}

/// Moves trashed items into their own folder under `bin`; names in `failing` refuse.
func binTrash(_ bin: URL, failing: Set<String> = []) -> @Sendable (URL) throws -> URL {
    { url in
        guard !failing.contains(url.lastPathComponent) else { throw CocoaError(.featureUnsupported) }
        let holder = bin.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: holder, withIntermediateDirectories: true)
        let trashed = holder.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: trashed)
        return trashed
    }
}

/// A value that another thread writes.
final class Held<Value>: @unchecked Sendable {
    var value: Value

    init(_ value: Value) { self.value = value }
}

/// Answers every conflict the same way and records the names asked about. Folders can get another answer than files.
final class Answer: @unchecked Sendable {
    let choice: Conflict
    let folders: Conflict
    private(set) var asked: [String] = []

    init(_ choice: Conflict, folders: Conflict? = nil) {
        self.choice = choice
        self.folders = folders ?? choice
    }

    var resolve: Resolve {
        { [self] _, existing in
            asked.append(existing.lastPathComponent)
            return FileOps().isFolder(existing) ? folders : choice
        }
    }
}

/// Preferences that nobody else sees. A suite of its own would leave a file in the library after every run.
final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]

    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
}
