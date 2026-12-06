import Darwin
import Foundation

/// A file's `fileResourceIdentifier`, read fresh. Nil where the volume cannot prove identity (FAT, some network disks).
public struct FileID: Equatable, @unchecked Sendable {
    let raw: NSObject

    public init?(_ url: URL) {
        let keys: Set<URLResourceKey> = [.volumeSupportsPersistentIDsKey, .fileResourceIdentifierKey]
        guard let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: keys),
              values.volumeSupportsPersistentIDs == true,
              let raw = values.fileResourceIdentifier as? NSObject else { return nil }
        self.raw = raw
    }

    public static func == (lhs: FileID, rhs: FileID) -> Bool { lhs.raw.isEqual(rhs.raw) }
}

/// `lstat` of one path with the access time cleared, since reading a file changes it.
struct Stat {
    let raw: stat

    init(_ path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        info.st_atimespec = timespec()
        raw = info
    }

    var bytes: Data { withUnsafeBytes(of: raw) { Data($0) } }
    var isDirectory: Bool { raw.st_mode & S_IFMT == S_IFDIR }
    var isLink: Bool { raw.st_mode & S_IFMT == S_IFLNK }
}

/// A no-follow metadata inventory of an item about to be moved across volumes. Optimistic, not a lock.
struct Snapshot: Equatable {
    private var stamps: [String: Data] = [:]

    init(_ root: URL, job: FileJob? = nil) throws {
        var volumes = Set<dev_t>()
        try visit(root, key: "", job: job, volumes: &volumes)
    }

    private mutating func visit(_ url: URL, key: String, job: FileJob?, volumes: inout Set<dev_t>) throws {
        try job?.check()
        let info = try Stat(url.path)
        // A link belongs to the volume of its folder, not of its target.
        let volume = info.isLink ? url.deletingLastPathComponent() : url
        if volumes.insert(info.raw.st_dev).inserted, FileID(volume) == nil {
            throw Problem("원본 디스크에서 안정적인 파일 식별 정보를 확인할 수 없습니다. 대신 복사를 사용하고, 복사본을 확인한 뒤 원본을 직접 정리하십시오.")
        }
        stamps[key] = info.bytes
        guard info.isDirectory else { return }
        for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
            try visit(child, key: key + "/" + child.lastPathComponent, job: job, volumes: &volumes)
        }
        guard try Stat(url.path).bytes == info.bytes else { throw Problem("원본 폴더가 상태를 확인하는 동안 변경되었습니다.") }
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
func nativeCopy(_ source: URL, _ destination: URL, clone: Bool, job: FileJob) throws {
    try job.check()
    guard let state = copyfile_state_alloc() else { throw POSIXError(.ENOMEM) }
    defer { copyfile_state_free(state) }
    let context = CopyContext(root: source.path, job: job)
    var blockSize: UInt32 = 1 << 20
    copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(copyCallback, to: UnsafeRawPointer.self))
    copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque())
    copyfile_state_set(state, UInt32(COPYFILE_STATE_BSIZE), &blockSize)
    let flags = COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW | COPYFILE_EXCL | (clone ? COPYFILE_CLONE : 0)
    let result = withExtendedLifetime(context) { copyfile(source.path, destination.path, state, copyfile_flags_t(flags)) }
    let code = errno
    try job.check()
    if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
}

private final class CopyContext {
    let root: String
    let job: FileJob
    var path = ""
    var total: Int64?

    init(root: String, job: FileJob) {
        self.root = root
        self.job = job
    }
}

private let copyCallback: copyfile_callback_t = { what, stage, state, source, _, opaque in
    guard let opaque else { return COPYFILE_QUIT }
    let context = Unmanaged<CopyContext>.fromOpaque(opaque).takeUnretainedValue()
    // Stop on errors so copyfile reports the original one.
    guard !context.job.isCancelled, stage != COPYFILE_ERR, what != COPYFILE_RECURSE_ERROR else { return COPYFILE_QUIT }
    if let source, String(cString: source) != context.path {
        context.path = String(cString: source)
        context.total = nil
    }
    if what == COPYFILE_RECURSE_FILE, stage == COPYFILE_START, context.path != context.root, isFATAppleDouble(context.path) {
        return COPYFILE_SKIP
    }
    var copied: off_t = 0
    if what == COPYFILE_COPY_DATA, let state {
        copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
        context.total = context.total ?? (try? Stat(context.path)).map { Int64($0.raw.st_size) }
    }
    context.job.phase(.copying(Int64(copied), of: what == COPYFILE_COPY_DATA ? context.total : nil),
                      file: URL(fileURLWithPath: context.path))
    return context.job.isCancelled ? COPYFILE_QUIT : COPYFILE_CONTINUE
}

/// FAT and exFAT expose the `._name` AppleDouble files that hold `name`'s metadata. COPYFILE_ALL already
/// copies that metadata with its owner, so copying the sidecar again would collide. Fails closed: anything
/// that is not a well-formed sidecar next to its owner on such a volume is copied as an ordinary file.
private func isFATAppleDouble(_ path: String) -> Bool {
    let name = (path as NSString).lastPathComponent
    let owner = ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(String(name.dropFirst(2)))
    guard name.hasPrefix("._"), ![".", ".."].contains(name.dropFirst(2)), name.count > 2,
          let ownerInfo = try? Stat(owner), ownerInfo.isDirectory || ownerInfo.raw.st_mode & S_IFMT == S_IFREG else { return false }
    let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard descriptor >= 0 else { return false }
    defer { close(descriptor) }
    var info = stat()
    var volume = statfs()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, fstatfs(descriptor, &volume) == 0,
          ["exfat", "msdos"].contains(withUnsafeBytes(of: volume.f_fstypename) { String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8) })
    else { return false }
    var header = [UInt8](repeating: 0, count: 50)
    guard read(descriptor, &header, 50) == 50 else { return false }
    return isAppleDoubleHeader(header, size: UInt64(info.st_size))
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
