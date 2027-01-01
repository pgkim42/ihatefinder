import Foundation

/// A command-line tool of the system, watched while it runs.
struct Tool {
    struct InputNeeded: Error {}

    /// Writes a line. Nobody may be reading any more, and then the system would end this app as well.
    @discardableResult
    static func type(_ line: Data, into keyboard: Pipe, ending: [UInt8] = [10]) -> Bool {
        let writer = keyboard.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { return false }
        return (try? writer.write(contentsOf: line + ending)) != nil
    }

    let command: [String]
    /// A passphrase for bsdtar's byte-at-a-time reader, or empty when waiting for its first request.
    var input: Data?
    var output: URL?

    private func keyboard() throws -> Pipe? {
        guard let input else { return nil }
        let keyboard = Pipe()
        // A non-newline byte remains after the answer. If bsdtar consumes it, it is reading another
        // answer (or its first one, if we had none). Keep the write end open so that read waits.
        // bsdtar stores at most 1023 passphrase bytes; the framed input fits in the pipe before launch.
        guard Self.type(Data(input.prefix(1023)), into: keyboard, ending: input.isEmpty ? [1] : [10, 1]) else {
            throw POSIXError(.EIO)
        }
        return keyboard
    }

    private static func checkInput(_ reader: FileHandle) throws {
        var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
        if poll(&descriptor, 1, 0) == 0 { throw InputNeeded() }
    }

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
        let keyboard = try keyboard()
        // Passing a FileHandle keeps our read end available for polling; passing Pipe would close it.
        process.standardInput = keyboard?.fileHandleForReading ?? FileHandle.nullDevice
        try process.run()
        var (said, rest) = ([String](), Data())
        while true {
            let isRunning = process.isRunning
            var lines = (rest + ((try? reader.readToEnd()) ?? Data())).split(separator: 10, omittingEmptySubsequences: false)
            rest = lines.popLast().map { Data($0) } ?? Data()
            let new = lines.map { String(bytes: $0, encoding: .utf8) ?? "" }
            said += new
            do {
                try job.check()
                if isRunning, let keyboard { try Self.checkInput(keyboard.fileHandleForReading) }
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
