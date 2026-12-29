import Foundation

/// What items add up to with everything inside them.
public struct Totals: Equatable, Sendable {
    public var files = 0
    public var folders = 0
    public var bytes: Int64 = 0
    /// The space they take on the disk: less for compressed and iCloud files, more for many small ones.
    public var allocated: Int64 = 0
    /// Folders whose contents could not be fully read, so the rest is the least there is.
    public var unreadable = 0

    public init() {}

    mutating func add(_ info: Stat) {
        if info.isDirectory { folders += 1 } else { files += 1 }
        guard !info.isDirectory else { return }
        bytes += Int64(info.raw.st_size)
        allocated += Int64(info.raw.st_blocks) * 512
    }

    static func += (sum: inout Totals, part: Totals) {
        sum.files += part.files
        sum.folders += part.folders
        sum.bytes += part.bytes
        sum.allocated += part.allocated
        sum.unreadable += part.unreadable
    }
}

/// Counts items and everything inside them, hidden files and the insides of packages too. Links count as themselves.
/// `soFar` gets the sum from time to time.
public func measure(_ urls: [URL], job: FileJob, soFar: @escaping @Sendable (Totals) -> Void = { _ in }) throws -> Totals {
    let sum = Sum(soFar)
    for url in FileOps.outermost(urls) {
        try job.check()
        let info = try Stat(url.path)
        var own = Totals()
        own.add(info)
        sum.add(own)
        guard info.isDirectory else { continue }
        FolderWalk(includeHidden: true, entersPackages: true, job: job).run(url.path, visit: { folder, items in
            var part = Totals()
            for item in items {
                if item.isFolder {
                    part.folders += 1
                } else if let info = try? Stat(folder + "/" + item.name) {
                    part.add(info)
                } else {
                    part.unreadable = 1
                }
            }
            sum.add(part)
        }, failed: { _, _ in
            var part = Totals()
            part.unreadable = 1
            sum.add(part)
        })
    }
    try job.check()
    return sum.value
}

/// A total that several threads add to.
private final class Sum: @unchecked Sendable {
    private let lock = NSLock()
    private let soFar: @Sendable (Totals) -> Void
    private var total = Totals()
    private var lastShown = ProcessInfo.processInfo.systemUptime

    init(_ soFar: @escaping @Sendable (Totals) -> Void) {
        self.soFar = soFar
    }

    var value: Totals { lock.withLock { total } }

    func add(_ part: Totals) {
        lock.withLock {
            total += part
            guard ProcessInfo.processInfo.systemUptime - lastShown > 0.2 else { return }
            lastShown = ProcessInfo.processInfo.systemUptime
            soFar(total)
        }
    }
}
