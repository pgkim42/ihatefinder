import Foundation

/// A command-line tool of the system, watched while it runs.
struct Tool {
    /// Writes a line. Nobody may be reading any more, and then the system would end this app as well.
    static func type(_ line: Data, into keyboard: Pipe) {
        let writer = keyboard.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { return }
        try? writer.write(contentsOf: line + [10])
    }

    let command: [String]
    /// Typed into the tool; the line stays open, so a tool that asks again waits instead of running wild.
    var input: Data?
    var output: URL?

    /// Runs to completion and returns the lines the tool said. `watch` gets the new ones and the unfinished last one from time to time,
    /// and may throw to stop the tool. `log` is a file for the text; a pipe could fill up and block.
    func run(log: URL, job: FileJob, watch: ([String], String) throws -> Void = { _, _ in }) throws -> (succeeded: Bool, said: [String]) {
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let (writer, reader) = (try FileHandle(forWritingTo: log), try FileHandle(forReadingFrom: log))
        defer { [writer, reader].forEach { try? $0.close() } }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        // The tools read and write names in the locale's encoding, and an app started from the Dock has none.
        process.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "en_US.UTF-8"]) { $1 }
        process.standardError = writer
        process.standardOutput = try output.map { url in
            FileManager.default.createFile(atPath: url.path, contents: nil)
            return try FileHandle(forWritingTo: url)
        } ?? FileHandle.nullDevice
        let keyboard = Pipe()
        process.standardInput = input == nil ? FileHandle.nullDevice : keyboard
        try process.run()
        input.map { Self.type($0, into: keyboard) }
        var (said, rest) = ([String](), Data())
        while true {
            let isRunning = process.isRunning
            var lines = (rest + ((try? reader.readToEnd()) ?? Data())).split(separator: 10, omittingEmptySubsequences: false)
            rest = lines.popLast().map { Data($0) } ?? Data()
            let new = lines.map { String(bytes: $0, encoding: .utf8) ?? "" }
            said += new
            do {
                try job.check()
                try watch(new, String(bytes: rest, encoding: .utf8) ?? "")
                try job.check()
            } catch {
                process.terminate()
                process.waitUntilExit()
                throw error
            }
            guard isRunning else { break }
            usleep(20_000)
        }
        return (process.terminationStatus == 0, said + (rest.isEmpty ? [] : [String(bytes: rest, encoding: .utf8) ?? ""]))
    }
}
