import Darwin
import Foundation

/// What keeps an item from being put into another folder: a lock, a rule against deleting it, or a folder that cannot be written to.
/// A copy brings them along from its original.
final class Restraints {
    private let info: Stat
    private let rules: acl_t?

    /// Takes them off. Nil when the item has none.
    init?(takenOff item: URL) {
        guard let info = try? Stat(item.path) else { return nil }
        let rules = acl_get_link_np(item.path, ACL_TYPE_EXTENDED)
        let isReadOnly = info.isDirectory && info.raw.st_mode & S_IRWXU != S_IRWXU
        guard info.isLocked || isReadOnly || rules != nil else { return nil }
        (self.info, self.rules) = (info, rules)
        if info.isLocked { lchflags(item.path, info.raw.st_flags & ~Stat.locks) }
        if rules != nil { Self.setRules(nil, on: item) }
        if isReadOnly { chmod(item.path, info.raw.st_mode & 0o7777 | S_IRWXU) }
    }

    func putBack(on item: URL) {
        if info.isDirectory { chmod(item.path, info.raw.st_mode & 0o7777) }
        if let rules { Self.setRules(rules, on: item) }
        if info.isLocked { lchflags(item.path, info.raw.st_flags) }
    }

    deinit { rules.map { _ = acl_free(UnsafeMutableRawPointer($0)) } }

    private static func setRules(_ rules: acl_t?, on item: URL) {
        guard let new = rules ?? acl_init(0) else { return }
        acl_set_link_np(item.path, ACL_TYPE_EXTENDED, new)
        if rules == nil { acl_free(UnsafeMutableRawPointer(new)) }
    }
}

/// Takes off everything that keeps an item and what is in it from being removed by their owner.
public func loosen(_ item: URL) {
    _ = Restraints(takenOff: item)
    guard (try? Stat(item.path))?.isDirectory == true else { return }
    for child in (try? FolderWalk.read(item.path)) ?? [] { loosen(item.appendingPathComponent(child.name)) }
}

extension FileOps {
    /// A folder notes its new place inside itself, so a read-only one, as package managers make them, has to be writable while it moves.
    /// `move` says where the item went.
    func whileWritable(_ item: URL, _ move: () throws -> URL) throws -> URL {
        guard let info = try? Stat(item.path), info.isDirectory else { return try move() }
        try stages.checkMoving(item)
        guard info.raw.st_mode & S_IWUSR == 0, chmod(item.path, info.raw.st_mode & 0o7777 | S_IWUSR) == 0 else { return try move() }
        var place = item
        defer { chmod(place.path, info.raw.st_mode & 0o7777) }
        place = try move()
        return place
    }

    func putInTrash(_ item: URL, from origin: URL? = nil) throws -> URL {
        let trashed = try whileWritable(item) { try trash(item) }
        trashOrigins.remember(trashed, from: origin ?? item)
        return trashed
    }
}
