import Foundation

/// A hidden folder next to a destination: the incoming copy, and the item it replaces under its own name,
/// which is the name it will have in the Trash.
struct Stage {
    private static let prefix = ".ihatefinder-transfer-"
    static func isStage(_ name: String) -> Bool { name.hasPrefix(prefix) }
    /// Where it was made.
    let url: URL
    private let name: String
    private let log: StageLog?
    /// The folder it was made in. A disk that is pulled takes both along, and another folder can be in that place later.
    private let home: Stat?
    /// Finds the stage when another app gives a folder above it another name.
    var handle: FolderHandle?
    /// What a copy had to leave out.
    var missing: Problem?

    /// Where it is now, even after another app has given a folder above it another name.
    var place: URL { isHome ? url : found ?? url }
    var incoming: URL { place.appendingPathComponent("new") }
    var old: URL { closet.appendingPathComponent(name) }
    fileprivate var closet: URL { Self.closet(in: place) }

    init(beside target: URL, in log: StageLog) throws {
        let folder = target.deletingLastPathComponent()
        url = folder.appendingPathComponent(Self.prefix + UUID().uuidString, isDirectory: true)
        name = target.lastPathComponent
        self.log = log
        home = try? Stat(folder.path)
        log.open(url)
        do {
            // One by one, so that a folder that has been renamed or thrown away in the meantime does not come back.
            for new in [url, Self.closet(in: url)] { try FileManager.default.createDirectory(at: new, withIntermediateDirectories: false) }
            handle = FolderHandle(url)
        } catch {
            discard()
            throw Problem("‘\(folder.lastPathComponent)’ 폴더에 쓰지 못했습니다. \(Problem.reason(error))", endsAll: Problem(error).endsAll)
        }
    }

    /// One that an earlier run left behind.
    fileprivate init?(leftover path: String) {
        guard Self.isStage((path as NSString).lastPathComponent) else { return nil }
        (url, name, log, home) = (URL(fileURLWithPath: path, isDirectory: true), "", nil, nil)
    }

    private static func closet(in place: URL) -> URL { place.appendingPathComponent("old", isDirectory: true) }

    private var isHome: Bool {
        let now = try? Stat(url.deletingLastPathComponent().path).raw
        return now?.st_dev == home?.raw.st_dev && now?.st_ino == home?.raw.st_ino
    }

    private var found: URL? { handle?.url.flatMap { $0.lastPathComponent == url.lastPathComponent ? $0 : nil } }

    /// Where an item next to it is now.
    func beside(_ item: URL) -> URL {
        isHome ? item : place.deletingLastPathComponent().appendingPathComponent(item.lastPathComponent)
    }

    /// Removes the stage, even with locked items and read-only folders in it. False when something of it is still there.
    /// Never deletes an item that was to be replaced: that one waits in here until it can go to the Trash or back to its place.
    @discardableResult
    func discard() -> Bool {
        let (place, isKnown) = (place, isHome || found != nil)
        if !Self.holdsOld(place) { Self.remove(place) }
        let last = found ?? place
        let isGone = (try? Stat(last.path)) == nil
        if isGone, isKnown { log?.close(url) } else { log?.release(url, at: last) }
        return isGone
    }

    /// Foundation would not mention an item whose name begins with `._`.
    private static func holdsOld(_ place: URL) -> Bool {
        do { return try !FolderWalk.read(closet(in: place).path).isEmpty } catch { return (try? Stat(closet(in: place).path)) != nil }
    }

    /// Where an item that went to the Trash out of a stage belongs. The system notes the hidden folder it lay in at that moment.
    static func home(of place: URL) -> URL {
        let parts = place.pathComponents
        guard let index = parts.firstIndex(where: isStage), parts.count > index + 2, parts[index + 1] == "old" else { return place }
        return URL(fileURLWithPath: NSString.path(withComponents: Array(parts[..<index] + parts[(index + 2)...])))
    }

    /// Throws away a copy to make another one.
    func empty() { Self.remove(incoming) }

    /// Deletes something that was only made for an operation.
    static func remove(_ stage: URL) {
        guard (try? FileManager.default.removeItem(at: stage)) == nil else { return }
        loosen(stage)
        try? FileManager.default.removeItem(at: stage)
    }
}

/// Whether the disk an item was on is not connected.
func isDiskGone(_ url: URL) -> Bool {
    let parts = url.pathComponents
    return parts.count > 2 && parts[1] == "Volumes" && (try? Stat("/Volumes/" + parts[2])) == nil
}

/// The stages of copies under way, written down where they outlive a crash, a pulled disk or a dead battery.
public final class StageLog: @unchecked Sendable {
    private let lock = NSLock()
    private let save: @Sendable ([String: Int32]) -> Void
    /// The process each one belongs to.
    private var owners: [String: Int32]
    private var active = Set<String>()

    public init(_ saved: [String: Int32] = [:], save: @escaping @Sendable ([String: Int32]) -> Void = { _ in }) {
        owners = saved
        self.save = save
    }

    func open(_ stage: URL) {
        lock.withLock {
            active.insert(stage.path)
            owners[stage.path] = getpid()
            save(owners)
        }
    }

    func close(_ stage: URL) {
        lock.withLock {
            active.remove(stage.path)
            guard owners.removeValue(forKey: stage.path) != nil else { return }
            save(owners)
        }
    }

    /// Its copy has ended, but it is still there or cannot be seen now.
    func release(_ stage: URL, at place: URL) {
        lock.withLock {
            active.remove(stage.path)
            guard place.path != stage.path, let owner = owners.removeValue(forKey: stage.path) else { return }
            owners[place.path] = owner
            save(owners)
        }
    }

    /// Numbers are given out again, and after a restart soon. The name decides and not the path: a new version runs beside
    /// the old one when it is started from another place, and must leave alone what that one is copying.
    private static func isThisApp(_ process: Int32) -> Bool {
        let name = { (process: Int32) -> String? in
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = Int(proc_pidpath(process, &buffer, 4096))
            return count > 0 ? (String(bytes: buffer.prefix(count), encoding: .utf8) as NSString?)?.lastPathComponent : nil
        }
        return name(process).map { $0 == name(getpid()) } == true
    }

    /// Those whose copy cannot be going on any more.
    fileprivate var leftovers: [String] {
        lock.withLock { owners.filter { path, owner in !active.contains(path) && (owner == getpid() || !Self.isThisApp(owner)) }.keys.sorted() }
    }
}

extension FileOps {
    /// Cleans up after copies that were cut off, on the disks that are connected now.
    public func cleanUp() {
        for path in stages.leftovers {
            guard let stage = Stage(leftover: path) else { continue }
            guard !isDiskGone(stage.url) else { continue }
            // Another disk can have the same name, so not finding it there says nothing.
            if exists(stage.url) { recover(stage) } else if stage.url.pathComponents[1] == "Volumes" { continue }
            if !exists(stage.url) { stages.close(stage.url) }
        }
    }

    /// An item that was about to be replaced goes back to its place, or to the Trash when that is taken. The unfinished copy goes.
    private func recover(_ stage: Stage) {
        let folder = stage.url.deletingLastPathComponent()
        // What cannot be read now stays for another time.
        guard let held = exists(stage.closet) ? try? names(in: stage.closet) : [] else { return }
        for name in held {
            let (old, place) = (stage.closet.appendingPathComponent(name), folder.appendingPathComponent(name))
            if !exists(place) { try? moveItem(old, to: place) } else if (try? putInTrash(old)) == nil { _ = keep(old, in: folder) }
            guard !exists(old) else { return }
        }
        stage.discard()
    }
}
