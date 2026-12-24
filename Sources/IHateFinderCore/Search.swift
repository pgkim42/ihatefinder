import Foundation

/// Finds names containing `query` in `root` and its subfolders, without following links or entering packages.
/// Unreadable places are returned as issues next to the results; an unreadable root throws.
public func search(_ root: URL, for query: String, includeHidden: Bool, sort: Sort,
                   job: FileJob) throws -> (entries: [FileEntry], issues: [String]) {
    // The chosen root may itself be a link, such as /tmp.
    let start = root.resolvingSymlinksInPath()
    let found = try [start, FileOps.systemApplications(for: start)].compactMap { $0 }
        .map { try walk($0, for: query, includeHidden: includeHidden, job: job) }
    return (found.flatMap(\.entries).sorted(by: sort), found.flatMap(\.issues))
}

private func walk(_ start: URL, for query: String, includeHidden: Bool, job: FileJob) throws -> (entries: [FileEntry], issues: [String]) {
    var rootFailure: Error?
    var issues: [String] = []
    let options: FileManager.DirectoryEnumerationOptions = includeHidden ? [.skipsPackageDescendants] : [.skipsPackageDescendants, .skipsHiddenFiles]
    guard FileOps().isFolder(start), let walker = FileManager.default.enumerator(
        at: start, includingPropertiesForKeys: Array(FileEntry.keys), options: options,
        errorHandler: { url, error in
            if url.resolvingSymlinksInPath().path == start.path { rootFailure = error } else { issues.append("\(url.path): \(error.localizedDescription)") }
            return !job.isCancelled
        }) else { throw Problem("폴더를 읽을 수 없습니다: \(start.path)") }
    var entries: [FileEntry] = []
    while !job.isCancelled, let url = walker.nextObject() as? URL {
        guard url.lastPathComponent.localizedStandardContains(query) else { continue }
        if url.lastPathComponent.hasPrefix("._"), isSidecar(url.path) { continue }
        do {
            if let entry = try FileEntry(url, includeHidden: includeHidden) { entries.append(entry) }
        } catch {
            issues.append("\(url.path): \(error.localizedDescription)")
        }
    }
    try job.check()
    if let rootFailure { throw rootFailure }
    return (entries, issues)
}

/// Subfolders of the folder `text` points into whose names start with its last component. `~` is home.
public func folderCompletions(_ text: String, base: URL, includeHidden: Bool) throws -> [URL] {
    let expanded = (text as NSString).expandingTildeInPath
    let path = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : base.appendingPathComponent(expanded)
    let whole = text.hasSuffix("/") || text == "~"
    let prefix = whole ? "" : path.lastPathComponent
    let folder = whole ? path : path.deletingLastPathComponent()
    let options: FileManager.DirectoryEnumerationOptions = includeHidden || prefix.hasPrefix(".") ? [] : [.skipsHiddenFiles]
    return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: options)
        .filter { url in
            prefix.isEmpty || url.lastPathComponent.range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
        }
        .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        .map(\.standardizedFileURL)
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
}
