import Darwin
import Foundation

/// Reads a folder and everything below it on several threads, since the disk answers faster than one thread can ask.
/// Near folders come first. Never follows links.
struct FolderWalk: Sendable {
    struct Item: Sendable {
        let name: String
        let isFolder: Bool
    }

    let includeHidden: Bool
    let entersPackages: Bool
    let job: FileJob

    /// Calls `visit` with each folder and what it holds, and `failed` with each folder that cannot be read, from any of the threads.
    func run(_ root: String, visit: @Sendable (String, [Item]) -> Void, failed: @Sendable (String, Error) -> Void) {
        let queue = FolderQueue(root)
        DispatchQueue.concurrentPerform(iterations: min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))) { _ in
            while let folder = queue.next(unless: job) {
                var found: [String] = []
                do {
                    let items = try Self.read(folder).filter { item in
                        guard item.name.hasPrefix(".") else { return true }
                        return includeHidden && !(item.isFolder && Stage.isStage(at: folder + "/" + item.name))
                    }
                    visit(folder, items)
                    found = items.filter(\.isFolder).map { folder == "/" ? "/" + $0.name : folder + "/" + $0.name }.filter(enters)
                } catch {
                    failed(folder, error)
                }
                queue.finish(adding: found)
            }
        }
    }

    private func enters(_ folder: String) -> Bool {
        // The data volume shows the same folders as the root.
        guard folder != "/System/Volumes/Data" else { return false }
        if !includeHidden, let info = try? Stat(folder).raw, info.st_flags & UInt32(UF_HIDDEN) != 0 { return false }
        guard !entersPackages else { return true }
        return (try? URL(fileURLWithPath: folder, isDirectory: true).resourceValues(forKeys: [.isPackageKey]).isPackage) != true
    }

    static func read(_ folder: String) throws -> [Item] {
        guard let stream = opendir(folder) else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            // Foundation explains the failure in the user's language.
            _ = try FileManager.default.contentsOfDirectory(atPath: folder)
            throw POSIXError(code)
        }
        defer { closedir(stream) }
        return try items(in: stream, of: folder)
    }

    static func items(in stream: UnsafeMutablePointer<DIR>, of folder: String) throws -> [Item] {
        var items: [Item] = []
        while true {
            // Nothing comes at the end of a folder, and nothing comes when it cannot be read any further.
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                return items
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) { field in
                field.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            guard name != ".", name != ".." else { continue }
            // Some network and external disks leave the type out.
            let type = Int32(entry.pointee.d_type)
            let isFolder = type == DT_UNKNOWN ? (try? Stat(folder + "/" + name))?.isDirectory == true : type == DT_DIR
            items.append(Item(name: name, isFolder: isFolder))
        }
    }
}

/// Folders still to read, shared by the threads of a walk.
private final class FolderQueue: @unchecked Sendable {
    private let condition = NSCondition()
    private var folders: [String]
    private var position = 0
    private var busy = 0

    init(_ root: String) {
        folders = [root]
    }

    /// Waits while another thread may still add folders; nil when there is nothing left to do.
    func next(unless job: FileJob) -> String? {
        condition.lock()
        defer { condition.unlock() }
        while position == folders.count, busy > 0 { condition.wait() }
        guard position < folders.count, !job.isCancelled else { return nil }
        position += 1
        busy += 1
        return folders[position - 1]
    }

    func finish(adding found: [String]) {
        condition.lock()
        defer { condition.unlock() }
        folders += found
        busy -= 1
        condition.broadcast()
    }
}
