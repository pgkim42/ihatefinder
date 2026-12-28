import Foundation

/// Finds names matching `query` in `root` and its subfolders, without following links or entering packages.
/// Unreadable places are returned as issues next to the results; an unreadable root throws.
/// `soFar` gets the sorted results from time to time while the search goes on.
public func search(_ root: URL, for query: String, includeHidden: Bool, sort: Sort, job: FileJob,
                   soFar: @escaping @Sendable ([FileEntry]) -> Void = { _ in }) throws -> (entries: [FileEntry], issues: [String]) {
    // The chosen root may itself be a link, such as /tmp.
    let start = root.resolvingSymlinksInPath()
    let pattern = NamePattern(query)
    let findings = Findings(sort: sort, soFar: soFar)
    for place in [start, FileOps.systemApplications(for: start)].compactMap({ $0 }) {
        guard FileOps().isFolder(place) else { throw Problem("폴더를 읽을 수 없습니다: \(place.path)") }
        _ = try FolderWalk.read(place.path)
        FolderWalk(includeHidden: includeHidden, entersPackages: false, job: job).run(place.path, visit: { folder, items in
            let parent = URL(fileURLWithPath: folder, isDirectory: true)
            // Apps and standard folders go by the name they are shown with, too.
            for item in items where pattern.matches(item.name)
                || (item.isFolder && translatedName(parent.appendingPathComponent(item.name)).map(pattern.matches) == true) {
                let url = parent.appendingPathComponent(item.name, isDirectory: item.isFolder)
                if item.name.hasPrefix("._"), isSidecar(url.path) { continue }
                findings.add(Result { try FileEntry(url, includeHidden: includeHidden) }, at: url)
            }
        }, failed: { folder, error in
            findings.add(.failure(error), at: URL(fileURLWithPath: folder, isDirectory: true))
        })
    }
    try job.check()
    return findings.all
}

/// Results that several threads add to.
private final class Findings: @unchecked Sendable {
    private let lock = NSLock()
    private let sort: Sort
    private let soFar: @Sendable ([FileEntry]) -> Void
    private var entries: [FileEntry] = []
    private var issues: [String] = []
    private var lastShown = ProcessInfo.processInfo.systemUptime
    private var isShowing = false

    init(sort: Sort, soFar: @escaping @Sendable ([FileEntry]) -> Void) {
        self.sort = sort
        self.soFar = soFar
    }

    var all: (entries: [FileEntry], issues: [String]) {
        lock.withLock { (entries.sorted(by: sort), issues.sorted()) }
    }

    func add(_ result: Result<FileEntry?, Error>, at url: URL) {
        lock.lock()
        switch result {
        case .success(let entry): entry.map { entries.append($0) }
        case .failure(let error): issues.append("\(url.path): \(error.localizedDescription)")
        }
        let isDue = !isShowing && ProcessInfo.processInfo.systemUptime - lastShown > 0.2
        let found = isDue ? entries : []
        isShowing = isShowing || isDue
        lock.unlock()
        guard isDue else { return }
        // Sorting outside the lock lets the other threads go on.
        soFar(found.sorted(by: sort))
        lock.withLock { (isShowing, lastShown) = (false, ProcessInfo.processInfo.systemUptime) }
    }
}

/// Subfolders of the folder `text` points into whose names start with its last component. `~` is home.
public func folderCompletions(_ text: String, base: URL, includeHidden: Bool) throws -> [URL] {
    let expanded = (text as NSString).expandingTildeInPath
    let path = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : base.appendingPathComponent(expanded)
    let whole = text.hasSuffix("/") || text == "~"
    let prefix = whole ? "" : path.lastPathComponent
    let folder = whole ? path : path.deletingLastPathComponent()
    let options: FileManager.DirectoryEnumerationOptions = includeHidden || prefix.hasPrefix(".") ? [] : [.skipsHiddenFiles]
    // The last syllable may still be growing: 하 leads to 한글, and 한 to 하늘.
    let strokes = Hangul.strokes(prefix.plainUnits)
    return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: options)
        .filter { url in
            let name = url.lastPathComponent
            return prefix.isEmpty || name.range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
                || Hangul.strokes(name.plainUnits).starts(with: strokes)
        }
        .filter { url in
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            return values?.isDirectory == true && values?.isPackage != true
        }
        .map(\.standardizedFileURL)
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
}

private extension FileEntry {
    /// Read a replacement afresh. Its children will come from the new folder scan.
    func afterReplacing(_ paths: Set<String>, includeHidden: Bool) -> FileEntry? {
        guard !paths.isEmpty else { return self }
        let path = url.path
        if paths.contains(path) {
            return try? FileEntry(URL(fileURLWithPath: path), includeHidden: includeHidden)
        }
        for slash in path.utf8.indices where path.utf8[slash] == UInt8(ascii: "/") && paths.contains(String(path[..<slash])) {
            return nil
        }
        return self
    }
}

extension FileOps {
    /// A replacement records where to put the displaced item back.
    private func replacedOrRestored(_ outcome: Outcome) -> URL? {
        guard let target = outcome.destination,
              outcome.undo.contains(where: { $0.origin?.path == target.path }) || isInTrash(outcome.source) else { return nil }
        return target.standardizedFileURL
    }

    /// Only a replaced or restored folder needs another search. Moves keep following the items already found.
    public func update(_ found: [FileEntry], after outcomes: [Outcome], sort: Sort, includeHidden: Bool = false,
                       queryForFolder: (URL) -> String? = { _ in nil }, belongs: (URL) -> Bool)
        -> (entries: [FileEntry], moved: [URL: URL], issues: [String]) {
        var moves = Moves()
        // What leaves the Trash has no way back. Anything else without one was copied, even when it went away after that.
        moves.add(outcomes) { isInTrash($0) && !exists($0) }
        let replaced = Set(outcomes.compactMap(replacedOrRestored))
        let replacedPaths = Set(replaced.map(\.path))
        var moved: [URL: URL] = [:]
        var entries = found.compactMap { entry -> FileEntry? in
            guard let place = moves.place(of: entry.url) else { return entry.afterReplacing(replacedPaths, includeHidden: includeHidden) }
            guard !isInTrash(place) else { return nil }
            moved[entry.url] = place
            return try? FileEntry(place, includeHidden: includeHidden)
        }
        // A search that ran meanwhile can have found an item both where it was and where it is now.
        var known = Set<String>()
        entries = entries.filter { known.insert($0.url.path).inserted }
        var issues: [String] = []
        for folder in replaced {
            guard let text = queryForFolder(folder), !isInTrash(folder), isPlainFolder(folder) else { continue }
            do {
                guard try FileEntry(folder, includeHidden: includeHidden) != nil else { continue }
                let found = try search(folder, for: text, includeHidden: includeHidden, sort: sort, job: FileJob())
                issues += found.issues
                entries += found.entries.filter { known.insert($0.url.path).inserted }
            } catch {
                issues.append("\(folder.path): \(error.localizedDescription)")
            }
        }
        for place in outcomes.compactMap(\.destination) where !isInTrash(place) && belongs(place) && known.insert(place.standardizedFileURL.path).inserted {
            if let entry = try? FileEntry(place, includeHidden: includeHidden) { entries.append(entry) }
        }
        return (entries.sorted(by: sort), moved, issues)
    }
}
