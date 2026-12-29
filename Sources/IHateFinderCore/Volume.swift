import Darwin
import Foundation

/// The disk a folder is on: what fits there, and how it keeps what a Mac knows about a file.
struct Volume {
    let free: Int64
    let largestFile: Int64
    let clones: Bool
    /// Whether the system keeps what a Mac knows about a file in a hidden `._name` next to it, because the disk cannot.
    let hasSidecars: Bool

    init(_ folder: URL) {
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeMaximumFileSizeKey, .volumeSupportsFileCloningKey,
        ]
        // A link says something about the disk it is on, not about the one it leads to.
        let values = try? folder.real.resourceValues(forKeys: keys)
        // The system drops caches to make room, so the larger number counts. A disk that says nothing is taken to be large enough.
        free = values?.volumeAvailableCapacity.map { max(Int64($0), values?.volumeAvailableCapacityForImportantUsage ?? 0) } ?? .max
        largestFile = values?.volumeMaximumFileSize.map(Int64.init) ?? .max
        clones = values?.volumeSupportsFileCloning == true
        hasSidecars = Self.hasSidecars(folder.path)
    }

    /// FAT, exFAT and some servers have no place for attributes.
    static func hasSidecars(_ path: String) -> Bool {
        var (request, answer) = (attrlist(), (length: UInt32(0), abilities: vol_capabilities_attr_t()))
        (request.bitmapcount, request.volattr) = (UInt16(ATTR_BIT_MAP_COUNT), attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_CAPABILITIES))
        guard getattrlist(path, &request, &answer, MemoryLayout.size(ofValue: answer), 0) == 0 else { return false }
        let attributes = UInt32(VOL_CAP_INT_EXTENDED_ATTR)
        return answer.abilities.valid.1 & attributes != 0 && answer.abilities.capabilities.1 & attributes == 0
    }
}

/// Only the regular file belongs to Finder. A directory or link of the same name can hold user data.
func isFinderStore(_ name: String, in folder: String) -> Bool {
    guard name == ".DS_Store", let info = try? Stat(folder + "/" + name) else { return false }
    return info.raw.st_mode & S_IFMT == S_IFREG
}

extension FileOps {
    /// The names in a folder, with those that begin with `._`. Foundation never mentions them, although they are items like any other,
    /// except where the system keeps something about another item in them.
    func names(in folder: URL) throws -> [String] {
        try FolderWalk.read(folder.path).map(\.name).filter { !($0.hasPrefix("._") && isSidecar(folder.path + "/" + $0)) }
    }

    func userNames(in folder: URL) throws -> [String] {
        try names(in: folder).filter { !isFinderStore($0, in: folder.path) }
    }

    /// Moves an item within its disk under a composed name.
    func moveItem(_ source: URL, to target: URL) throws {
        _ = try whileWritable(source) {
            try FileManager.default.moveItem(at: source, to: target)
            return target
        }
        trashOrigins.forget(source)
        compose(target)
    }

    /// Whether a name is stored as single letters: ㅎㅏㄴㄱㅡㄹ.
    public static func isInPieces(_ name: String) -> Bool { !name.utf8.elementsEqual(name.precomposedStringWithCanonicalMapping.utf8) }

    /// Writes a name in whole syllables. Foundation hands every name to the disk in pieces, which Windows and the web show as ㅎㅏㄴㄱㅡㄹ.
    func compose(_ url: URL) {
        let name = url.lastPathComponent.precomposedStringWithCanonicalMapping
        guard name.utf8.contains(where: { $0 >= 0x80 }) else { return }
        // Never takes a name from another item, on a disk where the two spellings are two names.
        renamex_np(url.path, url.deletingLastPathComponent().path + "/" + name, UInt32(RENAME_EXCL))
    }

    /// Leaves an item that was just made without `._name` files, on a disk that has them.
    func tidy(_ item: URL) {
        if Volume(item.deletingLastPathComponent()).hasSidecars { dropSidecars(in: item) }
    }

    /// Removes the `._name` files that say nothing worth keeping, which litter a disk meant for a PC, a TV or a car.
    /// What can run keeps the mark that it was downloaded: macOS checks it before it is opened for the first time.
    /// A copy that is not in its place yet goes by the name of its original.
    func dropSidecars(in copy: URL, of original: URL? = nil) {
        let isProgram = Self.canRun((original ?? copy).path)
        let inside = (FileManager.default.enumerator(atPath: copy.path)?.compactMap { $0 as? String } ?? []).map { copy.path + "/" + $0 }
        for path in [copy.path] + inside where !(path as NSString).lastPathComponent.hasPrefix("._") {
            let sidecar = (path as NSString).deletingLastPathComponent + "/._" + (path as NSString).lastPathComponent
            guard isSidecar(sidecar) else { continue }
            guard let said = try? Self.attributes(of: path) else { continue }
            let isMarked = said.contains("com.apple.quarantine") && (isProgram || Self.canRun(String(path.dropFirst(copy.path.count))))
            if !isMarked, said.isSubset(of: Self.passingAttributes) { unlink(sidecar) }
        }
    }

    /// Whether a file is a program, part of one, or something programs are installed from.
    static func canRun(_ path: String) -> Bool {
        path.split(separator: "/").contains { programs.contains((String($0) as NSString).pathExtension.lowercased()) }
    }

    private static let programs: Set = [
        "action", "app", "command", "dmg", "iso", "jar", "mobileconfig", "mpkg", "pkg", "prefpane", "saver", "scpt", "scptd", "terminal", "tool",
        "workflow", "xip",
    ]

    /// Where a file came from and when it was opened. Tags, comments and resource forks are worth a file of their own.
    private static let passingAttributes: Set = [
        "com.apple.provenance", "com.apple.quarantine", "com.apple.metadata:kMDItemWhereFroms", "com.apple.metadata:kMDItemDownloadedDate",
        "com.apple.lastuseddate#PS", "com.apple.macl",
    ]

    static func attributes(of path: String) throws -> Set<String> {
        let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard size >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if size == 0 { return [] }
        var names = [UInt8](repeating: 0, count: size)
        let length = names.withUnsafeMutableBytes { listxattr(path, $0.bindMemory(to: CChar.self).baseAddress, size, XATTR_NOFOLLOW) }
        guard length == size else { throw POSIXError(.EIO) }
        return try Set(names.split(separator: 0).map {
            guard let name = String(bytes: $0, encoding: .utf8) else { throw POSIXError(.EILSEQ) }
            return name
        })
    }
}
