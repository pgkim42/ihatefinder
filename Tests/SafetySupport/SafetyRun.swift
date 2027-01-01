import Foundation

package struct SafetyFailure: Codable {
    package let rule: String
    package let expected: String
    package let actual: String

    package init(rule: String, expected: String, actual: String) {
        self.rule = rule
        self.expected = expected
        self.actual = actual
    }
}

/// A recording describes the test's inputs. It never supplies the expected values for a later run.
package enum SafetyRun {
    private struct Recording<Input: Codable>: Codable {
        let version: Int
        let suite: String
        let seed: String
        let environment: Environment
        let input: Input
        let failure: SafetyFailure
    }

    private struct Environment: Codable {
        let os: String
        let architecture: String
        let volumeCapabilities: [String: Bool]

        init() throws {
            os = ProcessInfo.processInfo.operatingSystemVersionString
            #if arch(arm64)
            architecture = "arm64"
            #else
            architecture = "x86_64"
            #endif
            let volume = try FileManager.default.temporaryDirectory.resourceValues(forKeys: [
                .volumeSupportsCaseSensitiveNamesKey, .volumeSupportsFileCloningKey
            ])
            volumeCapabilities = ["caseSensitive": volume.volumeSupportsCaseSensitiveNames,
                                  "cloning": volume.volumeSupportsFileCloning].compactMapValues { $0 }
        }
    }

    private static let maxBytes = 2 * 1024 * 1024

    package static func save(suite: String, seed: UInt64, input: some Codable, failure: SafetyFailure) throws -> URL {
        let record = try Recording(version: 1, suite: suite, seed: String(seed), environment: Environment(), input: input, failure: failure)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(record)
        guard data.count <= maxBytes else { throw CocoaError(.fileReadTooLarge) }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let directory = root.appendingPathComponent(".build/safety-failures", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("\(suite)-\(seed)-\(UUID()).json")
        try data.write(to: file, options: .atomic)
        FileHandle.standardError.write(Data("make safety-replay CASE='.build/safety-failures/\(file.lastPathComponent)'\n".utf8))
        return file
    }

    package static func load<Input: Codable>(_ type: Input.Type, suite: String) throws -> Input? {
        guard let path = ProcessInfo.processInfo.environment["IHF_SAFETY_REPLAY"] else { return nil }
        let file = URL(fileURLWithPath: path)
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, size <= maxBytes else { throw CocoaError(.fileReadCorruptFile) }
        let data = try Data(contentsOf: file)
        guard data.count <= maxBytes else { throw CocoaError(.fileReadTooLarge) }
        let record = try JSONDecoder().decode(Recording<Input>.self, from: data)
        guard record.version == 1, record.suite == suite, UInt64(record.seed) != nil else { throw CocoaError(.fileReadCorruptFile) }
        FileHandle.standardError.write(Data("Replaying \(suite), seed=\(record.seed)\n".utf8))
        return record.input
    }
}
