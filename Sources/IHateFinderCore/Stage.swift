import Foundation

/// A hidden folder next to a destination: the incoming copy, and the item it replaces under its own name,
/// which is the name it will have in the Trash.
struct Stage {
    private static let prefix = ".ihatefinder-transfer-"
    private static let current = prefix + "v2-"

    /// A vanished stage can also have an older, numbered name.
    static func hasStageName(_ name: String, includingNumbers: Bool = false) -> Bool {
        guard name.hasPrefix(prefix) else { return false }
        let suffix = String(name.dropFirst(name.hasPrefix(current) ? current.count : prefix.count))
        return UUID(uuidString: suffix) != nil || (includingNumbers && UInt(suffix) != nil)
    }

    /// Pair the two directory names. A user's backup with an ordinary `old` folder must not disappear from copies.
    private static func closetName(_ name: String) -> String {
        name.hasPrefix(current) ? "old-" + name.dropFirst(current.count) : "old"
    }

    static func isStage(at path: String) -> Bool {
        guard path.contains(current) else { return false }
        let name = (path as NSString).lastPathComponent
        return name.hasPrefix(current) && hasStageName(name) && (try? Stat(path).isDirectory) == true
            && (try? Stat(path + "/" + closetName(name)).isDirectory) == true
    }

    /// Already-resolved parents matter too: a destination may be a link into a copy under way.
    static func contains(_ item: URL) -> Bool {
        guard item.path.contains(current) else { return false }
        var path = item.path
        while path.contains(current) {
            if isStage(at: path) { return true }
            path = (path as NSString).deletingLastPathComponent
        }
        return false
    }

    static let unavailable = Problem("작업 중인 임시 폴더는 사용할 수 없습니다.")

    static func check(_ folder: URL) throws {
        if contains(folder.real) { throw unavailable }
    }

    /// Do not follow the last link: a link chosen by the user is not the file it points to.
    static func protects(_ item: URL) -> Bool {
        isStage(at: item.path) || contains(item.deletingLastPathComponent().real)
    }

    /// Where it was made.
    let url: URL
    private let name: String
    private let log: StageLog?
    /// The folder it was made in. A disk that is pulled takes both along, and another folder can be in that place later.
    private let home: Stat?
    private let identity: Stat
    /// Finds the stage when another app gives a folder above it another name.
    var handle: FolderHandle?
    /// What a copy had to leave out.
    var missing: Problem?

    /// Where it is now, even after another app has given a folder above it another name.
    var place: URL { isHome ? url : found ?? url }
    var incoming: URL { place.appendingPathComponent("new") }
    var old: URL { closet.appendingPathComponent(name) }
    /// The displaced entry may differ in case from the name of the incoming item.
    var original: URL { place.deletingLastPathComponent().appendingPathComponent(name) }
    fileprivate var closet: URL { Self.closet(in: place) }

    init(beside target: URL, in log: StageLog) throws {
        let folder = target.deletingLastPathComponent()
        try Self.check(folder)
        url = folder.appendingPathComponent(Self.current + UUID().uuidString, isDirectory: true)
        name = target.lastPathComponent
        self.log = log
        home = try Stat(folder.real.path)
        log.open(url)
        do {
            // One by one, so that a folder that has been renamed or thrown away in the meantime does not come back.
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            identity = try Stat(url.path)
            do {
                try FileManager.default.createDirectory(at: Self.closet(in: url), withIntermediateDirectories: false)
            } catch {
                if identity.identifies(url) { rmdir(url.path) }
                throw error
            }
            handle = FolderHandle(url)
        } catch {
            // A failed mkdir did not give us ownership of what was at that path.
            log.close(url)
            throw Problem("‘\(folder.lastPathComponent)’ 폴더에 쓰지 못했습니다. \(Problem.reason(error))", endsAll: Problem(error).endsAll)
        }
    }

    /// One that an earlier run left behind.
    fileprivate init?(leftover path: String) {
        guard Self.hasStageName((path as NSString).lastPathComponent), let info = try? Stat(path), info.isDirectory else { return nil }
        identity = info
        (url, name, log, home) = (URL(fileURLWithPath: path, isDirectory: true), "", nil, nil)
    }

    private static func closet(in place: URL) -> URL { place.appendingPathComponent(closetName(place.lastPathComponent), isDirectory: true) }

    var isHome: Bool {
        home?.identifies(url.deletingLastPathComponent().real) == true && identity.identifies(url) && Self.isStage(at: url.path)
    }

    private var found: URL? { handle?.url.flatMap { $0.lastPathComponent == url.lastPathComponent && identity.identifies($0) ? $0 : nil } }

    func checkHome() throws {
        guard isHome else { throw Problem("작업 중 대상 폴더나 임시 폴더가 바뀌었습니다.") }
    }

    /// Where an item next to it is now.
    func beside(_ item: URL) -> URL {
        isHome ? item : place.deletingLastPathComponent().appendingPathComponent(item.lastPathComponent)
    }

    /// Removes the stage, even with locked items and read-only folders in it. False when something of it is still there.
    /// Never deletes an item that was to be replaced: that one waits in here until it can go to the Trash or back to its place.
    @discardableResult
    func discard() -> Bool {
        let place = self.place
        guard canClean(place), (try? FolderWalk.read(Self.closet(in: place).path).isEmpty) == true else {
            log?.release(url, at: place)
            return Self.isGone(place)
        }
        Self.remove(place)
        let removed = Self.isGone(place)
        if removed { log?.close(url) } else { log?.release(url, at: place) }
        return removed
    }

    /// Losing read permission on a parent is not proof that a recovery record can be forgotten.
    fileprivate static func isGone(_ place: URL) -> Bool {
        var info = stat()
        return lstat(place.path, &info) != 0 && errno == ENOENT
    }

    /// Older runs used `old`. Only recovery from a saved record may recognize that layout.
    fileprivate func canClean(_ place: URL) -> Bool {
        guard identity.identifies(place), let items = try? FolderWalk.read(place.path) else { return false }
        let holder = Self.closet(in: place)
        guard (try? Stat(holder.path).isDirectory) == true else { return false }
        let names = Set(items.map(\.name))
        return names.allSatisfy { name in
            name == holder.lastPathComponent || name == "new" || name == "log" || name == "list"
                || (names.contains("list") && name.hasSuffix(".zip")) || UUID(uuidString: name) != nil
        }
    }

    /// Where an item that went to the Trash out of a stage belongs. The system notes the hidden folder it lay in at that moment.
    static func home(of place: URL) -> URL {
        let parts = place.pathComponents
        let index = parts.count - 3
        guard index > 0, hasStageName(parts[index], includingNumbers: true), parts[index + 1] == closetName(parts[index]) else { return place }
        return URL(fileURLWithPath: NSString.path(withComponents: Array(parts[..<index] + parts[(index + 2)...])))
    }

    /// Throws away a copy to make another one.
    func empty() throws {
        try checkHome()
        Self.remove(incoming)
    }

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

    /// Recovery needs the recorded path even after the operation that made the stage has ended.
    func checkMoving(_ folder: URL) throws {
        let paths = lock.withLock { Array(owners.keys) }
        guard !paths.isEmpty else { return }
        let parent = folder.real.path
        for path in paths {
            let stage = URL(fileURLWithPath: path, isDirectory: true)
            guard Stage.hasStageName(stage.lastPathComponent), stage.real.path.pathBelow(parent) != nil, !Stage.isGone(stage) else { continue }
            throw Problem("‘\(folder.lastPathComponent)’ 안에 끝나지 않은 파일 작업이 있어 폴더를 남겨 두었습니다.")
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
            let url = URL(fileURLWithPath: path, isDirectory: true)
            guard Stage.hasStageName(url.lastPathComponent), !isDiskGone(url) else { continue }
            // Another disk can have the same name, so not finding it there says nothing.
            if let stage = Stage(leftover: path) { recover(stage) } else if url.pathComponents[1] == "Volumes" { continue }
            if Stage.isGone(url) { stages.close(url) }
        }
    }

    /// An item that was about to be replaced goes back to its place, or to the Trash when that is taken. The unfinished copy goes.
    private func recover(_ stage: Stage) {
        let folder = stage.url.deletingLastPathComponent()
        // What cannot be read now stays for another time.
        guard stage.canClean(stage.url), let held = try? names(in: stage.closet) else { return }
        for name in held {
            let (old, place) = (stage.closet.appendingPathComponent(name), folder.appendingPathComponent(name))
            if !exists(place) { try? moveItem(old, to: place) } else if (try? putInTrash(old, from: place)) == nil { _ = keep(old, in: folder) }
            guard !exists(old) else { return }
        }
        stage.discard()
    }
}
