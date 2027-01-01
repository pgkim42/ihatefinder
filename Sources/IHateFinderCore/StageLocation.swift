import Darwin
import Foundation

struct StageRecord: Codable {
    let owner: Int32
    let location: StageLocation?

    init(owner: Int32, location: StageLocation? = nil) {
        self.owner = owner
        self.location = location
    }

    func find(at path: String) -> (url: URL, info: Stat)? {
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard Stage.hasStageName(url.lastPathComponent) else { return nil }
        if let location { return location.find(url) }
        // Older logs only knew the path. A volume with the same name need not be the original one.
        guard !isDiskGone(url), let info = try? Stat(path), info.isDirectory else { return nil }
        return (url, info)
    }
}

/// Finds a stage without walking the user's files. Both it and its parent must still be the directories we used.
struct StageLocation: Codable {
    private struct Stamp: Codable, Equatable {
        let inode: UInt64
        let born: Int
        let nanos: Int

        init(_ info: Stat) {
            inode = info.raw.st_ino
            born = info.raw.st_birthtimespec.tv_sec
            nanos = info.raw.st_birthtimespec.tv_nsec
        }
    }

    private struct Mount: Codable {
        let first: Int32
        let second: Int32

        init?(_ url: URL) {
            var info = statfs()
            guard statfs(url.path, &info) == 0 else { return nil }
            (first, second) = info.f_fsid.val
        }

        func path(for inode: UInt64) -> URL? {
            var id = fsid_t(val: (first, second))
            var bytes = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
            guard fsgetpath(&bytes, bytes.count, &id, inode) > 0,
                  let path = String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8) else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    private let stage: Stamp
    private let parent: Stamp
    private let disk: String
    private let mount: Mount?
    private let bookmark: Data?

    init(_ url: URL, stage: Stat, parent: Stat) {
        self.stage = Stamp(stage)
        self.parent = Stamp(parent)
        disk = Self.disk(at: url, device: stage.raw.st_dev)
        mount = Mount(url)
        bookmark = try? url.bookmarkData(options: [.withoutImplicitSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func find(_ original: URL) -> (url: URL, info: Stat)? {
        if let found = matches(original, named: original.lastPathComponent) { return (original, found) }
        // A bookmark can resolve to a replacement at the old path. Prefer the mounted volume's exact file ID.
        if let url = mount?.path(for: stage.inode), let found = matches(url, named: original.lastPathComponent) { return (url, found) }
        // The mount ID can change after ejecting or restarting. The bookmark can find the volume again once it is mounted.
        guard let bookmark else { return nil }
        var stale = false
        let options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting, .withoutImplicitStartAccessing]
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: options, relativeTo: nil, bookmarkDataIsStale: &stale),
              let found = matches(url, named: original.lastPathComponent) else { return nil }
        return (url, found)
    }

    private func matches(_ url: URL, named name: String) -> Stat? {
        guard url.isFileURL, url.lastPathComponent == name, let info = try? Stat(url.path), info.isDirectory, Stamp(info) == stage else {
            return nil
        }
        let folder = url.deletingLastPathComponent().real
        guard let home = try? Stat(folder.path), home.isDirectory, Stamp(home) == parent, home.raw.st_dev == info.raw.st_dev,
              Self.disk(at: url, device: info.raw.st_dev) == disk else { return nil }
        return info
    }

    private static func disk(at url: URL, device: dev_t) -> String {
        (try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) ?? "device:\(device)"
    }
}
