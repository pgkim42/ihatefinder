import Foundation

public enum Conflict: Equatable, Sendable {
    case replace, skip, keepBoth
}

/// Asked on the worker thread for `(source, existing item)`. To stop the whole batch, cancel the job.
public typealias Resolve = @Sendable (URL, URL) -> Conflict

/// File system operations. Everything here runs off the main thread and reports per item.
public struct FileOps: Sendable {
    /// Every trip to the Trash goes through this seam. Returns where the item went.
    public var trash: @Sendable (URL) throws -> URL
    public var sameVolume: @Sendable (URL, URL) -> Bool
    /// The user's Trash, and the folders other disks keep their trashed items in.
    public var trashFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
    public var diskTrashes: @Sendable () -> [URL] = FileOps.mountedTrashes
    public var cloudDrive = FileOps.systemCloudDrive
    public var download: @Sendable (URL) throws -> Void = { try FileManager.default.startDownloadingUbiquitousItem(at: $0) }
    public var evict: @Sendable (URL) throws -> Void = { try FileManager.default.evictUbiquitousItem(at: $0) }
    /// Paths matching a Spotlight expression, at most so many.
    public var spotlight: @Sendable (String, Int) throws -> [URL] = FileOps.systemSpotlight
    /// Same-volume copies use an APFS clone when true.
    public var clone: Bool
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

    public static let volumesMatch: @Sendable (URL, URL) -> Bool = { lhs, rhs in
        let ids = [lhs, rhs].map { try? $0.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject }
        return ids[0] != nil && ids[0] == ids[1]
    }

    public static let mountedTrashes: @Sendable () -> [URL] = {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? [])
            .filter { $0.path != "/" }
            .map { $0.appendingPathComponent(".Trashes/\(getuid())", isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// A folder's items. As in Finder, Applications includes the apps macOS keeps apart, and the Trash includes other disks' Trash.
    public func list(_ folder: URL, includeHidden: Bool) throws -> [FileEntry] {
        // Asking every file about iCloud is only worth it where iCloud is.
        let inCloud = (try? folder.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true
        let keys = Array(FileEntry.keys.union(inCloud ? CloudStatus.keys : []))
        let read = { try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: keys) }
        var items = try read(folder)
        if let system = Self.systemApplications(for: folder) {
            let names = Set(items.map(\.lastPathComponent))
            items += try read(system).filter { !names.contains($0.lastPathComponent) }
        }
        if folder.path == trashFolder.path { items += try diskTrashes().flatMap(read) }
        return try items.compactMap { try FileEntry($0, includeHidden: includeHidden, inCloud: inCloud) }
    }

    /// Where macOS keeps its own apps for an applications folder.
    static func systemApplications(for folder: URL) -> URL? {
        guard ["/Applications", "/Applications/Utilities"].contains(folder.path) else { return nil }
        return URL(fileURLWithPath: "/System" + folder.path, isDirectory: true)
    }

    /// Whether an item is a Trash folder or lies in one.
    public func isInTrash(_ url: URL) -> Bool {
        url.path == trashFolder.path || url.path.hasPrefix(trashFolder.path + "/") || url.pathComponents.contains(".Trashes")
    }

    /// `새 폴더` or `새 텍스트 문서.txt`, numbered from (2) when taken.
    public func create(folder: Bool, in parent: URL) -> Outcome {
        let url = freeName(folder ? "새 폴더" : "새 텍스트 문서.txt", in: parent, from: 2)
        return attempt(parent) {
            if folder {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            } else if !FileManager.default.createFile(atPath: url.path, contents: Data()) {
                throw Problem("파일을 만들지 못했습니다.")
            }
            return .done(parent, to: url, undo: [.trash(Mark(url))])
        }
    }

    /// Copies or moves each item into `folder`. Stops at the first failure or cancellation.
    public func transfer(_ urls: [URL], to folder: URL, move: Bool, job: FileJob, resolve: Resolve) -> [Outcome] {
        var stopped = false
        return urls.enumerated().map { index, url in
            guard !stopped else { return .unprocessed(url) }
            job.start(url, item: index, of: urls.count)
            let outcome = attempt(url) {
                try job.check()
                guard exists(url) else { throw Problem("원본 항목이 없습니다.") }
                guard isFolder(folder) else { throw Problem("대상이 폴더가 아닙니다.") }
                guard try !isInside(folder, url) else { throw Problem("폴더를 그 안으로 옮길 수 없습니다.") }
                return try place(url, at: folder.appendingPathComponent(url.lastPathComponent), move: move, job: job, resolve: resolve)
            }
            stopped = outcome.stops
            return outcome
        }
    }

    /// Stops at the first failure; nothing is ever deleted outright.
    public func trash(_ urls: [URL]) -> [Outcome] {
        var stopped = false
        return urls.map { url in
            guard !stopped else { return .unprocessed(url) }
            do {
                let trashed = try trash(url)
                return .done(url, to: trashed, undo: [.move(Mark(trashed), back: url)])
            } catch {
                stopped = true
                let code = (error as? CocoaError)?.code
                let hint = [.featureUnsupported, .fileWriteVolumeReadOnly].contains(code) ? "\n이 디스크는 휴지통을 지원하지 않을 수 있습니다." : ""
                return .failed(url, Problem("‘\(url.lastPathComponent)’을(를) 휴지통으로 보내지 못했습니다. 아무것도 지우지 않았습니다. (\(error.localizedDescription))\(hint)"))
            }
        }
    }

    /// What emptying the Trash would delete now, each with its identity. Hidden items count; Finder's own .DS_Store does not.
    public func trashedItems() throws -> [Mark] {
        try trashFolders.flatMap { try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }
            .filter { $0.lastPathComponent != ".DS_Store" }.map(Mark.init)
    }

    /// The only place that deletes for good. Takes exactly the items that were listed: something else that has
    /// taken a name since then stays. Goes on after a failure, since the items do not depend on each other.
    public func deleteTrashed(_ items: [Mark], job: FileJob) -> [Outcome] {
        let folders = Set(trashFolders.map(\.standardizedFileURL.path))
        return items.enumerated().map { index, item in
            guard !job.isCancelled else { return .unprocessed(item.url) }
            job.start(item.url, item: index, of: items.count)
            return attempt(item.url) {
                guard folders.contains(item.url.deletingLastPathComponent().standardizedFileURL.path) else { throw Problem("휴지통에 있는 항목이 아닙니다.") }
                guard exists(item.url) else { return .done(item.url, to: item.url, undo: []) }
                guard FileID(item.url) == item.id else { throw Problem("그 사이 다른 항목으로 바뀌어 지우지 않았습니다.") }
                try FileManager.default.removeItem(at: item.url)
                return .done(item.url, to: item.url, undo: [])
            }
        }
    }

    private var trashFolders: [URL] { [trashFolder] + diskTrashes() }

    /// Nil when the name did not change.
    public func rename(_ url: URL, to name: String, resolve: Resolve) -> Outcome? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        guard target.standardizedFileURL != url.standardizedFileURL else { return nil }
        return attempt(url) {
            guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { throw Problem("그 이름은 쓸 수 없습니다.") }
            guard exists(url) else { throw Problem("원본 항목이 없습니다.") }
            return try place(url, at: target, move: true, job: FileJob(), resolve: resolve)
        }
    }

    /// Zips one item next to itself as `이름.zip` or `이름 (2).zip`; never overwrites and leaves nothing behind on failure.
    public func compress(_ item: URL, job: FileJob, tool: [String] = ["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent"]) -> Outcome {
        attempt(item) {
            let stage = try Stage(beside: item)
            defer { try? FileManager.default.removeItem(at: stage.url) }
            let zip = stage.url.appendingPathComponent(item.lastPathComponent + ".zip")
            do { try run(tool + [item.path, zip.path], errors: stage.url.appendingPathComponent("errors"), job: job) } catch let problem as Problem {
                throw Problem("‘\(item.lastPathComponent)’을(를) 압축하지 못했습니다.\(problem.message)")
            }
            guard exists(zip) else { throw Problem("‘\(item.lastPathComponent)’을(를) 압축하지 못했습니다. 압축 파일이 만들어지지 않았습니다.") }
            let target = freeName(zip.lastPathComponent, in: item.deletingLastPathComponent(), from: 2)
            try FileManager.default.moveItem(at: zip, to: target)
            return .done(item, to: target, undo: [.trash(Mark(target))])
        }
    }

    /// Undoes the steps last to first.
    public func undo(_ steps: [UndoStep]) -> [Outcome] {
        steps.reversed().map(undo)
    }

    // MARK: Helpers

    func exists(_ url: URL) -> Bool {
        (try? Stat(url.path)) != nil
    }

    func isFolder(_ url: URL) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) && folder.boolValue
    }

    /// `name`, else `stem (n).ext` for the first free n from `first`.
    func freeName(_ name: String, in folder: URL, from first: Int) -> URL {
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name)
        var number = first
        while exists(candidate) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(stem) (\(number))" : "\(stem) (\(number)).\(ext)")
            number += 1
        }
        return candidate
    }

    func attempt(_ url: URL, _ body: () throws -> Outcome) -> Outcome {
        do { return try body() } catch is Cancelled { return .cancelled(url) } catch { return .failed(url, Problem(error)) }
    }

    /// Runs a tool to completion; terminates it when the job is cancelled.
    private func run(_ command: [String], errors: URL, job: FileJob) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        FileManager.default.createFile(atPath: errors.path, contents: nil)
        let errorHandle = try FileHandle(forWritingTo: errors)
        defer { try? errorHandle.close() }
        process.standardError = errorHandle
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        job.phase(.copying(0, of: nil))
        while process.isRunning {
            if job.isCancelled { process.terminate() }
            usleep(20_000)
        }
        try job.check()
        guard process.terminationStatus == 0 else {
            let detail = (try? String(contentsOf: errors, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw Problem(detail.isEmpty ? "" : " (\(detail))")
        }
    }
}

extension Outcome {
    var stops: Bool {
        switch self {
        case .failed, .cancelled: true
        default: false
        }
    }
}
