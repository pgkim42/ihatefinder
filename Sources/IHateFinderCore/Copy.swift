import Darwin
import Foundation

/// Tells an item from another one that has taken its place, read fresh. FAT and some network disks keep no lasting identifiers,
/// so there an item that was changed counts as another one.
public struct FileID: Equatable, Sendable {
    private let disk: String
    private let marks: [Int64]

    public init?(_ url: URL) {
        let keys: Set<URLResourceKey> = [.volumeSupportsPersistentIDsKey, .volumeUUIDStringKey]
        guard let info = try? Stat(url.path).raw, let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: keys) else { return nil }
        // The number of a disk changes each time it is connected.
        disk = values.volumeUUIDString ?? String(info.st_dev)
        var marks = [Int64(bitPattern: info.st_ino)]
        if values.volumeSupportsPersistentIDs != true {
            marks.append(Int64(info.st_birthtimespec.tv_sec))
            // Putting something into a folder changes its times, but not the folder.
            if info.st_mode & S_IFMT != S_IFDIR { marks += [info.st_size, Int64(info.st_mtimespec.tv_sec)] }
        }
        self.marks = marks
    }

}

/// `lstat` of one path with the access time cleared, since reading a file changes it.
struct Stat {
    let raw: stat

    var bytes: Data { withUnsafeBytes(of: raw) { Data($0) } }
    /// Reading what is only in the cloud fetches it, which changes how the disk keeps it but not what it is.
    var isAway: Bool { raw.st_flags & UInt32(SF_DATALESS) != 0 }
    var content: Data {
        var info = raw
        info.st_flags &= ~UInt32(SF_DATALESS | UF_COMPRESSED)
        (info.st_blocks, info.st_ctimespec) = (0, timespec())
        // How much is in a folder is only known once it has been fetched.
        if isDirectory { (info.st_size, info.st_nlink, info.st_mtimespec) = (0, 0, timespec()) }
        return withUnsafeBytes(of: info) { Data($0) }
    }
    func isSame(as later: Stat) -> Bool { isAway ? content == later.content : bytes == later.bytes }

    /// The same directory may have gained or lost children since we started.
    func identifies(_ item: URL) -> Bool {
        guard let now = try? Stat(item.path).raw else { return false }
        return raw.st_dev == now.st_dev && raw.st_ino == now.st_ino
    }

    func checkUnchanged(_ item: URL) throws {
        guard let now = try? Stat(item.path), isSame(as: now) else {
            throw Problem("‘\(item.lastPathComponent)’이(가) 작업 중에 바뀌어 그대로 두었습니다.")
        }
    }

    var isDirectory: Bool { raw.st_mode & S_IFMT == S_IFDIR }
    var isLink: Bool { raw.st_mode & S_IFMT == S_IFLNK }
    /// Protected from changes by its owner, like a read-only file from a PC.
    var isLocked: Bool { raw.st_flags & Self.locks != 0 }
    static let locks = UInt32(UF_IMMUTABLE | UF_APPEND)
}

extension Stat {
    init(_ path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        info.st_atimespec = timespec()
        raw = info
    }
}

/// A no-follow metadata inventory of an item about to be moved across volumes. Optimistic, not a lock.
struct Snapshot {
    var stamps: [String: Stat] = [:]

    /// Not the same both ways round: an item may have been fetched since this was taken.
    func isSame(as later: Snapshot) -> Bool {
        stamps.count == later.stamps.count && stamps.allSatisfy { path, old in later.stamps[path].map { old.isSame(as: $0) } == true }
    }

    init(_ root: URL, job: FileJob? = nil) throws {
        try visit(root, key: "", job: job)
    }

    private mutating func visit(_ url: URL, key: String, job: FileJob?) throws {
        try job?.check()
        let info = try Stat(url.path)
        stamps[key] = info
        guard info.isDirectory else { return }
        // A copy omits stages. Moving their parent to the Trash would strand any displaced originals.
        guard !Stage.isStage(at: url.path) else { throw Stage.unavailable }
        // Foundation omits ordinary ._ files that copyfile carries along.
        for child in try FolderWalk.read(url.path) {
            try visit(url.appendingPathComponent(child.name, isDirectory: child.isFolder), key: key + "/" + child.name, job: job)
        }
        guard info.isSame(as: try Stat(url.path)) else { throw Problem("원본 폴더가 상태를 확인하는 동안 변경되었습니다.") }
    }
}

/// True when `folder` is `item` itself or lies inside it, comparing real identities, not path strings.
func isInside(_ folder: URL, _ item: URL) throws -> Bool {
    let source = try Stat(item.path).raw
    guard source.st_mode & S_IFMT == S_IFDIR,
          let resolved = realpath(folder.path, nil) else { return false }
    defer { free(resolved) }
    var path = String(cString: resolved)
    while true {
        let info = try Stat(path).raw
        if info.st_dev == source.st_dev, info.st_ino == source.st_ino { return true }
        guard path != "/" else { return false }
        path = (path as NSString).deletingLastPathComponent
    }
}

/// `copyfile` with ACLs, xattrs and links kept as links. Byte progress and cancellation work inside one
/// file; a clone (`COPYFILE_CLONE`, same volume) finishes at once and cannot be interrupted.
/// Holes in a file stay holes where the disk can keep them, or a virtual machine would take all the space it could ever use.
/// Goes on without anything inside a folder that cannot be read, and tells the job.
func nativeCopy(_ source: URL, _ destination: URL, clone: Bool, job: FileJob) throws {
    try job.check()
    let limit = Volume(destination.deletingLastPathComponent()).largestFile
    if let info = try? Stat(source.path), !info.isDirectory, info.raw.st_size > limit { throw Problem(Problem.text(EFBIG)) }
    guard let state = copyfile_state_alloc() else { throw POSIXError(.ENOMEM) }
    defer { copyfile_state_free(state) }
    let context = CopyContext(root: source.path, limit: limit, job: job)
    var blockSize: UInt32 = 1 << 20
    copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(copyCallback, to: UnsafeRawPointer.self))
    copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque())
    copyfile_state_set(state, UInt32(COPYFILE_STATE_BSIZE), &blockSize)
    let flags = COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW | COPYFILE_EXCL | (clone ? COPYFILE_CLONE : COPYFILE_DATA_SPARSE)
    let result = withExtendedLifetime(context) { copyfile(source.path, destination.path, state, copyfile_flags_t(flags)) }
    let code = errno
    try job.check()
    if let code = context.end ?? (result == 0 ? nil : code) { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
    context.finishFolders()
}

final class CopyContext {
    let root: String
    /// The size of the largest file the destination can hold.
    let limit: Int64
    let job: FileJob
    private(set) var path = ""
    var total: Int64?
    /// Whether the item at `path` has come into being where it is copied to.
    private var isBegun = false
    /// The first failure that ended the copy. The system reports the end itself as another one.
    private(set) var end: Int32?
    /// Links that a folder did not take any more, and the folders that got one, each with its original.
    private var links: [(copy: String, source: String)] = []
    private var folders: [String: String] = [:]

    init(root: String, limit: Int64, job: FileJob) {
        self.root = root
        self.limit = limit
        self.job = job
    }

    /// Notes which item the copy is at. Its contents only come once it is there.
    func follow(_ source: String, _ what: Int32) {
        if source != path { (path, total, isBegun) = (source, nil, false) }
        if what == COPYFILE_COPY_DATA || what == COPYFILE_COPY_XATTR { isBegun = true }
    }

    /// One thing that cannot be read does not cost the rest of its folder. The item itself, or a disk that is full or gone, ends the copy.
    func leaveOut(_ code: Int32, _ copy: String?) -> Int32 {
        if end == nil, path == root || Problem.endsAll(code) { end = code }
        guard end == nil else { return COPYFILE_QUIT }
        if let copy, (try? Stat(path))?.isLink == true {
            links.append((copy, path))
        } else if code != ENOENT || !Stage.hasStageName((path as NSString).lastPathComponent, includingNumbers: true) {
            // What another tab was copying can be done by now, and gone from here.
            job.miss(path, .init(code: code, isHalf: isBegun))
        }
        return COPYFILE_SKIP
    }

    /// The system makes links last, when the folders for them have been closed and have their dates.
    func finishFolders() {
        for link in links {
            whileOpen(folder(of: link.copy)) {
                if copyfile(link.source, link.copy, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_NOFOLLOW | COPYFILE_EXCL)) == 0 {
                    finish(link.source, link.copy)
                } else {
                    job.miss(link.source, .init(code: errno, isHalf: false))
                }
            }
        }
        for (copy, source) in folders {
            guard var changed = try? Stat(source).raw.st_mtimespec else { continue }
            whileOpen(copy) { set(attrgroup_t(ATTR_CMN_MODTIME), &changed, on: copy) }
        }
    }

    private func folder(of path: String) -> String { (path as NSString).deletingLastPathComponent }

    private func whileOpen(_ folder: String, _ body: () -> Void) {
        let restraints = Restraints(takenOff: URL(fileURLWithPath: folder))
        body()
        restraints?.putBack(on: URL(fileURLWithPath: folder))
    }

    private func set(_ attribute: attrgroup_t, _ date: inout timespec, on copy: String) {
        var attributes = attrlist()
        (attributes.bitmapcount, attributes.commonattr) = (UInt16(ATTR_BIT_MAP_COUNT), attribute)
        setattrlist(copy, &attributes, &date, MemoryLayout<timespec>.size, UInt32(FSOPT_NOFOLLOW))
    }

    var isTooLarge: Bool { path != root && (try? Stat(path)).map { Int64($0.raw.st_size) > limit } == true }

    /// What does not come along by itself: what the system keeps beside a file for it, and what another tab is copying into a folder right now.
    func skips(_ what: Int32) -> Bool {
        switch what {
        case COPYFILE_RECURSE_FILE: path != root && isSidecar(path)
        case COPYFILE_RECURSE_DIR: Stage.isStage(at: path)
        default: false
        }
    }

    /// The system's copy gives an item a new creation date.
    func finish(_ source: String, _ copy: String) {
        guard let info = try? Stat(source) else { return }
        if !info.isDirectory { job.endFile(Int64(info.raw.st_size)) }
        if info.isLink, source != root { folders[folder(of: copy)] = folder(of: source) }
        var created = info.raw.st_birthtimespec
        set(attrgroup_t(ATTR_CMN_CRTIME), &created, on: copy)
    }
}

private let copyCallback: copyfile_callback_t = { what, stage, state, source, copy, opaque in
    let code = errno
    guard let opaque else { return COPYFILE_QUIT }
    let context = Unmanaged<CopyContext>.fromOpaque(opaque).takeUnretainedValue()
    guard !context.job.isCancelled else { return COPYFILE_QUIT }
    if let source { context.follow(String(cString: source), what) }
    if stage == COPYFILE_ERR || what == COPYFILE_RECURSE_ERROR { return context.leaveOut(code, copy.map { String(cString: $0) }) }
    if stage == COPYFILE_FINISH, [COPYFILE_RECURSE_FILE, COPYFILE_RECURSE_DIR_CLEANUP].contains(what), let source, let copy {
        if what == COPYFILE_RECURSE_DIR_CLEANUP, Stage.isStage(at: context.path) { rmdir(copy) }
        context.finish(String(cString: source), String(cString: copy))
        return COPYFILE_CONTINUE
    }
    if stage == COPYFILE_START, context.skips(what) { return COPYFILE_SKIP }
    if what == COPYFILE_RECURSE_FILE, stage == COPYFILE_START, context.limit < .max, context.isTooLarge { return context.leaveOut(EFBIG, nil) }
    var copied: off_t = 0
    if what == COPYFILE_COPY_DATA, let state {
        copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
        context.total = context.total ?? (try? Stat(context.path)).map { Int64($0.raw.st_size) }
    }
    context.job.phase(.copying(Int64(copied), of: what == COPYFILE_COPY_DATA ? context.total : nil),
                      file: URL(fileURLWithPath: context.path))
    return context.job.isCancelled ? COPYFILE_QUIT : COPYFILE_CONTINUE
}

/// A disk that keeps no attributes shows the `._name` AppleDouble files that hold them for `name`. COPYFILE_ALL already
/// copies that metadata with its owner, so copying the sidecar again would collide. Fails closed: anything
/// that is not a well-formed sidecar next to its owner on such a volume is copied as an ordinary file.
func isSidecar(_ path: String) -> Bool { isAppleDouble(path) && Volume.hasSidecars(path) }

extension String {
    /// A combining mark on the first letter of the owner's name can join the underscore.
    var hasAppleDoublePrefix: Bool { utf8.starts(with: "._".utf8) }
}

func isAppleDouble(_ path: String) -> Bool { appleDoubleOwner(path) != nil }

/// ZIP archives can keep the sidecar in a separate tree instead of next to its owner.
func appleDoubleOwner(_ path: String, in ownerFolder: String? = nil) -> String? {
    let name = (path as NSString).lastPathComponent
    guard name.hasAppleDoublePrefix else { return nil }
    let base = String(name.unicodeScalars.dropFirst(2))
    guard !base.isEmpty, base != ".", base != ".." else { return nil }
    let folder = ownerFolder ?? (path as NSString).deletingLastPathComponent
    let owner = (folder as NSString).appendingPathComponent(base)
    guard let ownerInfo = try? Stat(owner), ownerInfo.isDirectory || ownerInfo.isLink || ownerInfo.raw.st_mode & S_IFMT == S_IFREG else { return nil }
    let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard descriptor >= 0 else { return nil }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
    var header = [UInt8](repeating: 0, count: 50)
    guard read(descriptor, &header, 50) == 50, isAppleDoubleHeader(header, size: UInt64(info.st_size)) else { return nil }
    return owner
}

/// A version 2 AppleDouble header with FinderInfo/xattrs and an optional resource fork, all inside the file.
func isAppleDoubleHeader(_ header: [UInt8], size: UInt64) -> Bool {
    func word(_ offset: Int) -> UInt64 { header[offset..<offset + 4].reduce(0) { $0 << 8 | UInt64($1) } }
    let entries = header[25]
    let finderEnd = 50 + word(34)
    guard word(0) == 0x0005_1607, word(4) == 0x0002_0000, header[24] == 0, (1...2).contains(entries),
          word(26) == 9, word(30) == 50, word(34) >= 32, finderEnd <= size else { return false }
    return entries == 1 || (word(38) == 2 && word(42) >= finderEnd && word(42) + word(46) <= size)
}
