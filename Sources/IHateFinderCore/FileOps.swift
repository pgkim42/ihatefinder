import Foundation

public enum Conflict: Equatable, Sendable {
    case replace, skip, keepBoth
    /// Puts what is in the folder into the one that is there. Only for two folders.
    case merge
}

/// Asked on the worker thread for `(source, existing item)`. To stop the whole batch, cancel the job.
public typealias Resolve = @Sendable (URL, URL) -> Conflict

/// File system operations. Everything here runs off the main thread and reports per item.
public struct FileOps: Sendable {
    /// Every trip to the Trash goes through this seam. Returns where the item went.
    public var trash: @Sendable (URL) throws -> URL
    public var sameVolume: @Sendable (URL, URL) -> Bool
    /// The user's Trash, and the folders where other disks and cloud services keep their trashed items.
    public var trashFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
    public var otherTrashes: @Sendable () -> [URL] = { FileOps.mountedTrashes() + FileOps.cloudTrashes() }
    public var cloudDrive = FileOps.systemCloudDrive
    /// The folders of other services, such as OneDrive and Google Drive.
    public var cloudServices = FileOps.systemCloudServices
    public var freeSpace: @Sendable (URL) -> Int64 = { Volume($0).free }
    public var download: @Sendable (URL) throws -> Void = { try FileManager.default.startDownloadingUbiquitousItem(at: $0) }
    public var evict: @Sendable (URL) throws -> Void = { try FileManager.default.evictUbiquitousItem(at: $0) }
    /// Paths matching a Spotlight expression, at most so many.
    public var spotlight: @Sendable (String, URL?, Int) throws -> [URL] = FileOps.systemSpotlight
    /// Same-volume copies use an APFS clone when true.
    public var clone: Bool
    public var stages = StageLog()
    let trashOrigins = TrashOrigins()
    var copy: @Sendable (URL, URL, Bool, FileJob) throws -> Void = { try nativeCopy($0, $1, clone: $2, job: $3) }

    public init(trash: @escaping @Sendable (URL) throws -> URL = FileOps.systemTrash,
                sameVolume: @escaping @Sendable (URL, URL) -> Bool = FileOps.volumesMatch,
                clone: Bool = false) {
        self.trash = trash
        self.sameVolume = sameVolume
        self.clone = clone
    }

    public static let systemTrash: @Sendable (URL) throws -> URL = { url in
        var trashed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
        return trashed as URL? ?? url
    }

    /// Whether an item and a folder are on one disk. A link belongs to the folder it is in, but a folder is where its link leads.
    public static let volumesMatch: @Sendable (URL, URL) -> Bool = { item, folder in
        let ids = [item, folder.real].map { try? $0.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject }
        return ids[0] != nil && ids[0] == ids[1]
    }

    private static func mountedTrashes() -> [URL] {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? [])
            .filter { $0.path != "/" }
            .map { $0.appendingPathComponent(".Trashes/\(getuid())", isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// A folder's items. As in Finder, Applications includes the apps macOS keeps apart, and the Trash includes that of other disks and of clouds.
    public func list(_ folder: URL, includeHidden: Bool) throws -> [FileEntry] {
        try Stage.check(folder)
        // Asking every file about iCloud is only worth it where iCloud is.
        let inCloud = (try? folder.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true
        let read = { (place: URL) in try read(place, includeHidden: includeHidden, inCloud: inCloud) }
        let isTrash = folder.path == trashFolder.path
        if isTrash { try checkHomeTrash() }
        var entries = try read(folder)
        if let system = Self.systemApplications(for: folder) {
            let names = Set(entries.map(\.name))
            entries += try read(system).filter { !names.contains($0.name) }
        }
        // A disk from another Mac may keep its Trash to itself.
        if isTrash { entries += otherTrashFolders.flatMap { (try? read($0)) ?? [] } }
        return entries
    }

    private func read(_ place: URL, includeHidden: Bool, inCloud: Bool) throws -> [FileEntry] {
        let (standard, keys) = (place.standardizedFileURL, Array(FileEntry.keys.union(inCloud ? CloudStatus.keys : [])))
        var unknown: [URL] = []
        let unmentioned = includeHidden ? try names(in: place).filter { $0.hasPrefix("._") }.map(place.appendingPathComponent) : []
        let items = try FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: keys) + unmentioned
        let entries = items.compactMap { item -> FileEntry? in
            if Stage.isStage(at: item.path) { return nil }
            do {
                return try FileEntry(item, includeHidden: includeHidden, inCloud: inCloud, in: standard)
            } catch {
                unknown.append(item)
                return nil
            }
        }
        guard !unknown.isEmpty else { return entries }
        // It may be gone by now. One that the system cannot describe, such as a name that is too long for it, does not hide the rest.
        let there = Set(try names(in: place))
        return entries + unknown.filter { there.contains($0.lastPathComponent) }.map { FileEntry(url: $0, name: $0.lastPathComponent, isDirectory: false) }
    }

    /// Where macOS keeps its own apps for an applications folder.
    static func systemApplications(for folder: URL) -> URL? {
        guard ["/Applications", "/Applications/Utilities"].contains(folder.path) else { return nil }
        return URL(fileURLWithPath: "/System" + folder.path, isDirectory: true)
    }

    /// A backup can have a .Trashes or CloudStorage folder of its own.
    public func isInTrash(_ url: URL) -> Bool {
        let path = url.path
        if path == trashFolder.path || path.hasPrefix(trashFolder.path + "/") { return true }
        guard path.contains("/.Trash"), url.pathComponents.contains(where: { $0 == ".Trashes" || $0 == ".Trash" }) else { return false }
        let standard = url.standardizedFileURL.path
        return ([trashFolder] + otherTrashFolders).contains { folder in
            let root = folder.standardizedFileURL.path
            return standard == root || standard.hasPrefix(root + "/")
        }
    }

    /// `새 폴더` or `새 텍스트 문서.txt`, numbered from (2) when taken.
    public func create(folder: Bool, in parent: URL) -> Outcome {
        guard folder else { return create("새 텍스트 문서.txt", containing: Data(), in: parent) }
        return make("새 폴더", in: parent) { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: false) }
    }

    /// A new file, such as a picture from the clipboard.
    public func create(_ name: String, containing data: Data, in parent: URL) -> Outcome {
        make(name, in: parent) { try data.write(to: $0, options: .withoutOverwriting) }
    }

    /// A copy of a file or folder someone keeps as a template.
    public func create(from template: URL, in parent: URL, job: FileJob) -> Outcome {
        attempt(parent) {
            guard !Stage.protects(template) else { throw Stage.unavailable }
            guard try !isInside(parent, template) else { throw Problem("폴더를 그 안으로 복사할 수 없습니다.") }
            let target = freeName(template.lastPathComponent, in: parent, from: 2, isFolder: isPlainFolder(template))
            let outcome = try put(template, at: target, move: false, job: job)
            guard case let .done(_, _, steps, warning) = outcome else { return outcome }
            return .done(parent, to: target, undo: steps, warning: warning)
        }
    }

    private func make(_ name: String, in parent: URL, _ body: (URL) throws -> Void) -> Outcome {
        attempt(parent) {
            try Stage.check(parent)
            let url = freeName(name, in: parent, from: 2)
            try body(url)
            compose(url)
            tidy(url)
            return .done(parent, to: url, undo: [.trash(Mark(url), ifEmpty: isEmptyFolder(url))])
        }
    }

    /// Moves items into a new folder next to them.
    public func group(_ urls: [URL], in parent: URL, job: FileJob) -> [Outcome] {
        guard !job.isCancelled else { return [.cancelled(parent)] }
        let made = create(folder: true, in: parent)
        guard let folder = made.destination else { return [made] }
        return [made] + transfer(urls, to: folder, move: true, job: job, resolve: { _, _ in .keepBoth })
    }

    /// Makes a symbolic link next to each item, which opens the item from wherever the link is taken.
    public func link(_ urls: [URL]) -> [Outcome] {
        each(urls) { _, url in
            guard !Stage.protects(url) else { throw Stage.unavailable }
            guard exists(url) else { throw Problem("원본 항목이 없습니다.") }
            let (name, type) = (url.lastPathComponent, isPlainFolder(url) ? "" : url.lastPathComponent.fileExtension)
            let link = freeName(type.isEmpty ? "\(name) 바로가기" : "\((name as NSString).deletingPathExtension) 바로가기.\(type)",
                                in: url.deletingLastPathComponent(), from: 2, isFolder: type.isEmpty)
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: url.path)
            compose(link)
            return [.done(url, to: link, undo: [.trash(Mark(link))])]
        }
    }

    /// Leaves out items inside another one of them, which go wherever that goes. Search results can hold both.
    static func outermost(_ urls: [URL]) -> [URL] {
        let paths = Set(urls.map(\.path))
        return urls.filter { url in
            var path = (url.path as NSString).deletingLastPathComponent
            while path != "/", !path.isEmpty {
                if paths.contains(path) { return false }
                path = (path as NSString).deletingLastPathComponent
            }
            return true
        }
    }

    /// Goes on after a failure, unless the disk has no Trash. Nothing is ever deleted outright.
    public func trash(_ urls: [URL]) -> [Outcome] {
        let items = Self.outermost(urls)
        let originals = items.map { try? Stat($0.path) }
        return each(items) { index, url in
            guard !Stage.protects(url) else { throw Stage.unavailable }
            guard originals[index]?.identifies(url) == true else { throw Problem("선택한 항목이 바뀌어 휴지통으로 보내지 않았습니다.") }
            do {
                let trashed = try putInTrash(url)
                return [.done(url, to: trashed, undo: [.move(Mark(trashed), back: url)])]
            } catch {
                let lacksTrash = [.featureUnsupported, .fileWriteVolumeReadOnly].contains((error as? CocoaError)?.code)
                let hint = lacksTrash ? "\n이 디스크는 휴지통을 지원하지 않을 수 있습니다."
                    : locked([url]).isEmpty ? "" : "\n잠긴 항목입니다. 정보 보기에서 잠금을 푼 뒤 다시 시도하십시오."
                throw Problem("‘\(url.lastPathComponent)’을(를) 휴지통으로 보내지 못했습니다. 아무것도 지우지 않았습니다. (\(error.localizedDescription))\(hint)", endsAll: lacksTrash)
            }
        }
    }

    /// What emptying the Trash would delete now, each with its identity. Hidden items count; Finder's own .DS_Store does not.
    public func trashedItems() throws -> [Mark] {
        try checkHomeTrash()
        let read = { (folder: URL) in try userNames(in: folder).map { Mark(folder.appendingPathComponent($0)) } }
        return try read(trashFolder) + otherTrashFolders.flatMap { (try? read($0)) ?? [] }
    }

    /// Items of the Trash that someone picked, each with its identity.
    public func trashedItems(_ urls: [URL]) -> [Mark] { urls.map(Mark.init) }

    /// The only place that deletes for good. Takes exactly the items that were listed: something else that has
    /// taken a name since then stays. Goes on after a failure, since the items do not depend on each other.
    public func deleteTrashed(_ items: [Mark], job: FileJob) -> [Outcome] {
        let folders = Set(([trashFolder] + otherTrashFolders).map(\.standardizedFileURL.path))
        return items.enumerated().map { index, item in
            guard !job.isCancelled else { return .unprocessed(item.url) }
            job.start(item.url, item: index, of: items.count)
            return attempt(item.url) {
                let folder = item.url.deletingLastPathComponent()
                guard folders.contains(folder.standardizedFileURL.path), Self.isTrashDirectory(folder) else {
                    throw Problem("휴지통에 있는 항목이 아닙니다.")
                }
                guard exists(item.url) else { return .done(item.url, to: item.url, undo: []) }
                guard item.isCurrent else { throw Problem("같은 항목인지 확인할 수 없어 지우지 않았습니다.") }
                if (try? FileManager.default.removeItem(at: item.url)) == nil {
                    // Someone who empties the Trash means the locked and read-only items in it as well.
                    loosen(item.url)
                    try FileManager.default.removeItem(at: item.url)
                }
                trashOrigins.forget(item.url)
                return .done(item.url, to: item.url, undo: [])
            }
        }
    }

    /// A Trash link must never turn its target into a folder to empty. A disk's layout also includes .Trashes above the user's folder.
    private static func isTrashDirectory(_ folder: URL) -> Bool {
        let parent = folder.deletingLastPathComponent()
        return (try? Stat(folder.path).isDirectory) == true && (parent.lastPathComponent != ".Trashes" || (try? Stat(parent.path).isDirectory) == true)
    }

    private func checkHomeTrash() throws {
        if (try? Stat(trashFolder.path).isLink) == true { throw Problem("휴지통이 심볼릭 링크여서 열지 않았습니다.") }
    }

    private var otherTrashFolders: [URL] {
        var seen = Set([trashFolder.standardizedFileURL.path])
        return otherTrashes().filter { Self.isTrashDirectory($0) && seen.insert($0.standardizedFileURL.path).inserted }
    }

    /// Empty when the name did not change. One that is stored in pieces is put together then.
    public func rename(_ url: URL, to name: String, resolve: Resolve) -> [Outcome] {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if name == url.lastPathComponent, name != trimmed { return [] }
        if let problem = Self.nameProblem(trimmed) { return [.failed(url, Problem(problem))] }
        guard trimmed != url.lastPathComponent else {
            compose(url)
            return []
        }
        return attemptAll(url) {
            guard exists(url) else { throw Problem("원본 항목이 없습니다.") }
            let target = url.deletingLastPathComponent().appendingPathComponent(trimmed)
            return try place(url, at: target, move: true, job: FileJob(), resolve: resolve)
        }
    }

    /// Items their owner protected from changes. They cannot be renamed, moved or trashed until they are unlocked.
    public func locked(_ urls: [URL]) -> [URL] {
        urls.filter { (try? Stat($0.path).isLocked) == true }
    }

    /// Returns whether the lock changed.
    @discardableResult
    public func setLocked(_ url: URL, _ isLocked: Bool) -> Bool {
        guard let info = try? Stat(url.path), info.isLocked != isLocked else { return false }
        return lchflags(url.path, isLocked ? info.raw.st_flags | UInt32(UF_IMMUTABLE) : info.raw.st_flags & ~Stat.locks) == 0
    }

    // MARK: Helpers

    func exists(_ url: URL) -> Bool {
        (try? Stat(url.path)) != nil
    }

    public func isFolder(_ url: URL) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) && folder.boolValue
    }

    /// A folder, but not one that acts as a file, or a link.
    func isPlainFolder(_ url: URL) -> Bool {
        let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isPackage != true && values?.isSymbolicLink != true
    }

    /// `name`, else `stem (n).ext` for the first free n from `first`. A folder has no extension, whatever is after its last dot.
    func freeName(_ name: String, in folder: URL, from first: Int, isFolder: Bool = false) -> URL {
        let ext = isFolder ? "" : name.fileExtension
        let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var candidate = folder.appendingPathComponent(name)
        var number = first
        while exists(candidate) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(stem) (\(number))" : "\(stem) (\(number)).\(ext)")
            number += 1
        }
        return candidate
    }

    /// Goes through items. After a cancellation, or a failure the others would share, the rest stay as they are.
    func each(_ urls: [URL], _ body: (Int, URL) throws -> [Outcome]) -> [Outcome] {
        var stopped = false
        return urls.enumerated().flatMap { index, url -> [Outcome] in
            guard !stopped else { return [.unprocessed(url)] }
            let outcomes = attemptAll(url) { try body(index, url) }
            stopped = outcomes.contains(where: \.stops)
            return outcomes
        }
    }

    func attempt(_ url: URL, _ body: () throws -> Outcome) -> Outcome {
        do { return try body() } catch is Cancelled { return .cancelled(url) } catch { return .failed(url, Problem(error)) }
    }

    func attemptAll(_ url: URL, _ body: () throws -> [Outcome]) -> [Outcome] {
        do { return try body() } catch is Cancelled { return [.cancelled(url)] } catch { return [.failed(url, Problem(error))] }
    }
}

extension Outcome {
    var stops: Bool {
        switch self {
        case .cancelled: true
        case .failed(_, let problem): problem.endsAll
        default: false
        }
    }
}
