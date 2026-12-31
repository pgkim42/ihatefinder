import Foundation

/// Finds names matching `query` in `root` and its subfolders, without following links or entering packages.
/// Unreadable places are returned as issues next to the results; an unreadable root throws.
/// `soFar` gets the sorted results from time to time while the search goes on.
public func search(_ root: URL, for query: String, includeHidden: Bool, sort: Sort, job: FileJob,
                   soFar: @escaping @Sendable ([FileEntry]) -> Void = { _ in }) throws -> (entries: [FileEntry], issues: [String]) {
    // The chosen root may itself be a link, such as /tmp.
    let start = root.resolvingSymlinksInPath()
    try Stage.check(start)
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
                if item.name.hasAppleDoublePrefix, isSidecar(url.path) { continue }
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
    var readFolder = false
    var problem: Error?
    for reading in Address.readings(text) {
        do {
            let path = Address.url(for: reading, from: base)
            let urls = try matchingFolders(at: path, whole: reading.hasSuffix("/") || text == "~", includeHidden: includeHidden)
            readFolder = true
            if !urls.isEmpty { return urls }
        } catch {
            problem = error
        }
    }
    if !readFolder, let problem { throw problem }
    return []
}

private func matchingFolders(at path: URL, whole: Bool, includeHidden: Bool) throws -> [URL] {
    let prefix = whole ? "" : path.lastPathComponent
    let folder = Address.follow(whole ? path : path.deletingLastPathComponent())
    let options: FileManager.DirectoryEnumerationOptions = includeHidden || prefix.hasPrefix(".") ? [] : [.skipsHiddenFiles]
    // The last syllable may still be growing: 하 leads to 한글, and 한 to 하늘.
    let units = prefix.plainUnits
    let strokes = Hangul.strokes(units)
    let initials = units.allSatisfy(Hangul.isConsonant)
    return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: options)
        .filter { url in
            let name = url.lastPathComponent
            let matches = prefix.isEmpty || name.range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
                || Hangul.strokes(name.plainUnits).starts(with: strokes)
                || (initials && Hangul.strokes(name.plainUnits.map(Hangul.initial)).starts(with: strokes))
            return matches && leadsToFolder(Address.follow(url))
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

    /// A copy or a move into scope can add results below its destination, not just at that path.
    private func incomingFolder(_ outcome: Outcome, includeHidden: Bool, queryForFolder: (URL) -> String?, entered: (URL) -> Bool) -> URL? {
        let source = outcome.source
        guard let target = outcome.destination, source != target, queryForFolder(target) != nil, isPlainFolder(target) else { return nil }
        // Moving out of a hidden folder or a package exposes descendants a search never saw.
        if outcome.undo.contains(where: { $0.origin == source }), queryForFolder(source) != nil,
           includeHidden || !source.lastPathComponent.hasPrefix("."), source.pathExtension == target.pathExtension,
           entered(source.deletingLastPathComponent()) { return nil }
        return target.standardizedFileURL
    }

    /// An incremental search starts below the original root, so check the folders it would have needed to enter.
    private func canSearch(_ folder: URL, includeHidden: Bool, queryForFolder: (URL) -> String?) -> Bool {
        var place = folder
        while queryForFolder(place) != nil {
            guard isPlainFolder(place) else { return false }
            if !includeHidden, place.lastPathComponent.hasPrefix(".") || (try? place.resourceValues(forKeys: [.isHiddenKey]))?.isHidden == true {
                return false
            }
            let parent = place.deletingLastPathComponent()
            if parent.path == place.path { break }
            place = parent
        }
        return true
    }

    /// Follow existing matches, and search only the new or changed subtrees that may add matches.
    public func update(_ found: [FileEntry], after outcomes: [Outcome], sort: Sort, includeHidden: Bool = false,
                       queryForFolder: (URL) -> String? = { _ in nil }, belongs: (URL) -> Bool)
        -> (entries: [FileEntry], moved: [URL: URL], issues: [String]) {
        var moves = Moves()
        // What leaves the Trash has no way back. Anything else without one was copied, even when it went away after that.
        moves.add(outcomes) { isInTrash($0) && !exists($0) }
        let replaced = Set(outcomes.compactMap(replacedOrRestored))
        let replacedPaths = Set(replaced.map(\.path))
        var visible: [URL: Bool] = [:]
        func entered(_ folder: URL) -> Bool {
            if let known = visible[folder] { return known }
            let result = canSearch(folder, includeHidden: includeHidden, queryForFolder: queryForFolder)
            visible[folder] = result
            return result
        }
        var moved: [URL: URL] = [:]
        var entries = found.compactMap { entry -> FileEntry? in
            guard let place = moves.place(of: entry.url) else { return entry.afterReplacing(replacedPaths, includeHidden: includeHidden) }
            guard !isInTrash(place), entered(place.deletingLastPathComponent()) else { return nil }
            moved[entry.url] = place
            return try? FileEntry(place, includeHidden: includeHidden)
        }
        // A search that ran meanwhile can have found an item both where it was and where it is now.
        var known = Set<String>()
        entries = entries.filter { known.insert($0.url.path).inserted }
        var issues: [String] = []
        let incoming = outcomes.compactMap { incomingFolder($0, includeHidden: includeHidden, queryForFolder: queryForFolder, entered: entered) }
        for folder in replaced.union(incoming) {
            guard let text = queryForFolder(folder), !isInTrash(folder), entered(folder) else { continue }
            do {
                let found = try search(folder, for: text, includeHidden: includeHidden, sort: sort, job: FileJob())
                issues += found.issues
                entries += found.entries.filter { known.insert($0.url.path).inserted }
            } catch {
                issues.append("\(folder.path): \(error.localizedDescription)")
            }
        }
        for place in outcomes.compactMap(\.destination) where !isInTrash(place) && belongs(place) {
            guard known.insert(place.standardizedFileURL.path).inserted, entered(place.deletingLastPathComponent()),
                  let entry = try? FileEntry(place, includeHidden: includeHidden) else { continue }
            entries.append(entry)
        }
        return (entries.sorted(by: sort), moved, issues)
    }
}
