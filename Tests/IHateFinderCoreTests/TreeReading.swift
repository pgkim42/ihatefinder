import Darwin
import Foundation

/// Reads a quiescent fixture tree without interpreting symbolic links as directories or files.
struct TreeReading: Equatable {
    private struct Entry: Equatable {
        let mode: mode_t
        let lockFlags: UInt32
        let device: dev_t
        let inode: ino_t
        let payload: Data

        func difference(from expected: Entry, preservingIdentity: Bool) -> String? {
            if mode != expected.mode {
                return "type/mode: expected \(String(expected.mode, radix: 8)), actual \(String(mode, radix: 8))"
            }
            if lockFlags != expected.lockFlags {
                return "lock flags: expected \(expected.lockFlags), actual \(lockFlags)"
            }
            if payload != expected.payload {
                let offset = zip(expected.payload, payload).prefix { $0.0 == $0.1 }.count
                let want = expected.payload.dropFirst(offset).first.map(String.init) ?? "end of data"
                let got = payload.dropFirst(offset).first.map(String.init) ?? "end of data"
                let field = mode & S_IFMT == S_IFLNK ? "link destination" : "file contents"
                return "\(field) at byte \(offset): expected \(want), actual \(got)"
            }
            if preservingIdentity, (device, inode) != (expected.device, expected.inode) {
                return "device/inode: expected \(expected.device)/\(expected.inode), actual \(device)/\(inode)"
            }
            return nil
        }
    }

    // Swift String equality considers canonically equivalent Unicode spellings equal; disk names are bytes.
    private var entries: [Data: Entry] = [:]

    init(_ root: URL) throws {
        try visit(root.path, relative: ".")
    }

    func difference(from expected: TreeReading, preservingIdentity: Bool) -> String? {
        let paths = Set(entries.keys).union(expected.entries.keys).sorted { $0.lexicographicallyPrecedes($1) }
        for path in paths {
            let name = String(bytes: path, encoding: .utf8).debugDescription
            guard let want = expected.entries[path] else { return "\(name): expected absent, actual present" }
            guard let got = entries[path] else { return "\(name): expected present, actual absent" }
            if let difference = got.difference(from: want, preservingIdentity: preservingIdentity) {
                return "\(name): \(difference)"
            }
        }
        return nil
    }

    private mutating func visit(_ path: String, relative: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw Self.ioError(errno, path) }
        let payload: Data
        switch info.st_mode & S_IFMT {
        case S_IFREG:
            let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard descriptor >= 0 else { throw Self.ioError(errno, path) }
            payload = try FileHandle(fileDescriptor: descriptor, closeOnDealloc: true).readToEnd() ?? Data()
        case S_IFLNK:
            let capacity = Int(MAXPATHLEN)
            var bytes = [CChar](repeating: 0, count: capacity)
            let length = readlink(path, &bytes, capacity)
            guard length >= 0 else { throw Self.ioError(errno, path) }
            guard length < capacity else { throw Self.ioError(ENAMETOOLONG, path) }
            payload = Data(bytes.prefix(length).map { UInt8(bitPattern: $0) })
        default:
            payload = Data()
        }
        entries[Data(relative.utf8)] = Entry(mode: info.st_mode, lockFlags: info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND),
                                             device: info.st_dev, inode: info.st_ino, payload: payload)
        if info.st_mode & S_IFMT == S_IFDIR {
            for name in try Self.childNames(in: path) {
                try visit("\(path)/\(name)", relative: relative == "." ? name : "\(relative)/\(name)")
            }
        }
    }

    private static func childNames(in path: String) throws -> [String] {
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw ioError(errno, path) }
        guard let directory = fdopendir(descriptor) else {
            let code = errno
            close(descriptor)
            throw ioError(code, path)
        }
        defer { closedir(directory) }
        var names: [String] = []
        while true {
            errno = 0
            guard let item = readdir(directory) else {
                if errno != 0 { throw ioError(errno, path) }
                return names
            }
            let length = Int(item.pointee.d_namlen)
            let bytes = withUnsafeBytes(of: item.pointee.d_name) { Array($0.prefix(length)) }
            guard let name = String(bytes: bytes, encoding: .utf8) else { throw ioError(EILSEQ, path) }
            if name != ".", name != ".." { names.append(name) }
        }
    }

    private static func ioError(_ code: Int32, _ path: String) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: path])
    }
}
