import Foundation

/// Where the files were meant to go, even if a dialog or another operation holds up the transfer.
package struct TransferFolder: Sendable {
    private let folder: URL
    private let original: Stat?

    package init(_ folder: URL) {
        self.folder = folder
        original = try? Stat(folder.real.path)
    }

    package var problem: Problem? {
        guard let original, original.isDirectory else { return Problem("대상 폴더가 없습니다: \(folder.path)") }
        let resolved = folder.real
        guard original.identifies(resolved) else { return Problem("작업 중 대상 폴더가 바뀌었습니다: \(folder.path)") }
        if Stage.contains(resolved) { return Stage.unavailable }
        return nil
    }
}

extension FileOps {
    /// Copies or moves each item into `folder`. Goes on after a failure, unless nothing else can work either.
    /// Merging folders reports what was in them as well, before the folder itself.
    public func transfer(_ items: [URL], to folder: URL, move: Bool, job: FileJob, resolve: Resolve) -> [Outcome] {
        transferReportingExclusions(items, to: folder, move: move, job: job, resolve: resolve).outcomes
    }

    /// Reports destination entries left out of the request separately from items that were not moved.
    package func transferReportingExclusions(_ items: [URL], to folder: URL, move: Bool, job: FileJob, resolve: Resolve)
        -> (outcomes: [Outcome], excluded: [URL]) {
        // Someone who takes everything in a folder to one of its folders means everything else.
        let destination = folder.resolvingSymlinksInPath()
        let excluded = items.count > 1 ? items.filter { $0.path == folder.path || $0.standardizedFileURL.path == destination.path } : []
        let omitted = Set(excluded)
        let urls = Self.outermost(omitted.isEmpty ? items : items.filter { !omitted.contains($0) })
        let originals = urls.map { try? Stat($0.path) }
        let home = TransferFolder(folder)
        let copies = urls.filter { !move || !sameVolume($0, folder) }
        let isInstant = clone && copies.allSatisfy { sameVolume($0, folder) } && Volume(folder).clones
        // Adding up takes a moment, so only for bytes that have to travel.
        if !isInstant, !copies.isEmpty, let sum = try? measure(copies, job: job) {
            job.expect(sum.bytes)
            if let problem = lackOfRoom(for: sum, copies, in: folder) {
                return (urls.enumerated().map { $0 == 0 ? .failed($1, problem) : .unprocessed($1) }, excluded)
            }
        }
        let outcomes = each(urls) { index, url in
            job.start(url, item: index, of: urls.count)
            try job.check()
            guard let original = originals[index] else { throw Problem("원본 항목이 없습니다.") }
            guard original.identifies(url) else { throw Problem("작업을 기다리는 동안 원본 항목이 바뀌었습니다.") }
            // Only losing the common destination prevents the remaining, unrelated transfers.
            if let problem = home.problem { throw Problem(problem.message, endsAll: true) }
            guard try !isInside(folder, url) else { throw Problem("폴더를 그 안으로 옮길 수 없습니다.") }
            return try place(url, at: folder.appendingPathComponent(url.lastPathComponent), move: move, job: job, resolve: resolve)
        }
        return (outcomes, excluded)
    }

    /// Why the items cannot fit, when that is certain: sparse and iCloud files say little about the room they need,
    /// and what is there already may stay as it is.
    private func lackOfRoom(for sum: Totals, _ items: [URL], in folder: URL) -> Problem? {
        let free = freeSpace(folder)
        guard sum.bytes > free, sum.allocated > sum.bytes / 10 * 9,
              !items.contains(where: { exists(folder.appendingPathComponent($0.lastPathComponent)) }) else { return nil }
        let text = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        return Problem("디스크 공간이 부족해 시작하지 않았습니다. 필요한 공간 \(text(sum.bytes)), 남은 공간 \(text(free))", endsAll: true)
    }

    /// Settles a name conflict at `target`, then writes there.
    func place(_ source: URL, at target: URL, move: Bool, job: FileJob, resolve: Resolve) throws -> [Outcome] {
        guard !Stage.protects(source), !Stage.protects(target) else { throw Stage.unavailable }
        guard let existing = try? Stat(target.path) else {
            return [try put(source, at: target, move: move, job: job)]
        }
        // Resolve the parent, not the item: moving a link must not move what it points to.
        let folders = [source, target].map { $0.deletingLastPathComponent().resolvingSymlinksInPath().path }
        if move, folders[0] == folders[1] {
            if source.lastPathComponent == target.lastPathComponent { return [.done(source, to: source, undo: [])] }
            if sameEntry(source, target) { return [try put(source, at: target, move: true, job: job)] }
        }
        let original = try Stat(source.path)
        let home = TransferFolder(target.deletingLastPathComponent())
        let choice = !move && folders[0] == folders[1] ? .keepBoth : resolve(source, target)
        try job.check()
        if choice != .skip {
            if let problem = home.problem { throw problem }
            try original.checkUnchanged(source)
        }
        switch choice {
        case .skip:
            job.leaveOut((try? measure([source], job: job).bytes) ?? 0)
            return [.skipped(source)]
        case .replace:
            return [try put(source, at: target, move: move, replacing: existing, job: job)]
        case .keepBoth:
            let free = freeName(target.lastPathComponent, in: target.deletingLastPathComponent(), from: 1, isFolder: isPlainFolder(source))
            return [try put(source, at: free, move: move, job: job)]
        case .merge:
            try existing.checkUnchanged(target)
            return try merge(source, into: target, move: move, job: job, resolve: resolve)
        }
    }

    /// Hard links share a file ID, but only a case-only rename refers to the same directory entry.
    func sameEntry(_ source: URL, _ target: URL) -> Bool {
        guard let id = FileID(source), id == FileID(target),
              let name = try? source.resourceValues(forKeys: [.nameKey]).name else { return false }
        return name == (try? target.resourceValues(forKeys: [.nameKey]).name)
    }

    /// Whether what is in one item can be put into the other: both are folders, and neither is a link or a package.
    public func canMerge(_ source: URL, _ target: URL) -> Bool {
        isPlainFolder(source) && isPlainFolder(target)
    }

    /// Puts one item of a merged folder in its place: folders in it merge without another question,
    /// and a file that is there already stays.
    private func placeInside(_ target: URL, _ source: URL, move: Bool, job: FileJob, resolve: Resolve) throws -> [Outcome] {
        if canMerge(source, target) { return try merge(source, into: target, move: move, job: job, resolve: resolve) }
        guard let size = try sameFile(source, target, job: job) else {
            return try place(source, at: target, move: move, job: job, resolve: resolve)
        }
        job.leaveOut(size)
        return [.done(source, to: target, undo: move ? [.move(Mark(try putInTrash(source)), back: source)] : [])]
    }

    /// The size of two files with the same contents. Size and date alone are not enough: files written together often share both.
    func sameFile(_ source: URL, _ target: URL, job: FileJob) throws -> Int64? {
        guard let (a, b) = try? (Stat(source.path), Stat(target.path)), a.raw.st_mode & S_IFMT == S_IFREG,
              a.raw.st_size == b.raw.st_size, sameAttributes(source.path, a, target.path, b),
              let one = try? FileHandle(forReadingFrom: source), let other = try? FileHandle(forReadingFrom: target) else { return nil }
        defer { [one, other].forEach { try? $0.close() } }
        var place: Int64 = 0
        while place < a.raw.st_size {
            try job.check()
            let count: Int? = autoreleasepool {
                guard let part = try? one.read(upToCount: 1 << 20), !part.isEmpty, part == (try? other.read(upToCount: 1 << 20)) else { return nil }
                return part.count
            }
            guard let count else { return nil }
            place += Int64(count)
        }
        // Reading can take minutes, and the other file can be another one by then, or gone. One of the two is about to go because of it.
        try a.checkUnchanged(source)
        try b.checkUnchanged(target)
        return Int64(a.raw.st_size)
    }

    /// Puts what is in a folder into another one, item by item; a name taken there is settled like any other clash.
    /// A folder emptied by a move goes to the Trash last, so that undoing brings it back first.
    private func merge(_ source: URL, into target: URL, move: Bool, job: FileJob, resolve: Resolve) throws -> [Outcome] {
        guard canMerge(source, target) else { throw Problem("폴더끼리만 합칠 수 있습니다.") }
        let original = try Stat(source.path)
        let home = TransferFolder(target)
        func problem() -> Problem? {
            guard original.identifies(source) else { return Problem("합치는 동안 원본 폴더가 바뀌었습니다.") }
            return home.problem
        }
        let children = try userNames(in: source).filter { !Stage.isStage(at: source.path + "/" + $0) }
        let items = children.sorted().map(source.appendingPathComponent)
        let originals = items.map { try? Stat($0.path) }
        let outcomes = each(items) { index, child in
            job.phase(.preparing, file: child)
            try job.check()
            if let issue = problem() { throw issue }
            guard originals[index]?.identifies(child) == true else { throw Problem("합치는 동안 원본 항목이 바뀌었습니다.") }
            return try placeInside(target.appendingPathComponent(child.lastPathComponent), child, move: move, job: job, resolve: resolve)
        }
        guard !outcomes.contains(where: \.stops) else { return outcomes }
        if let issue = problem() { return outcomes + [.failed(source, issue)] }
        guard move else { return outcomes + [.done(source, to: target, undo: [])] }
        // What has been moved by now is still worth telling, and undoing.
        let last = attempt(source) { try finishMerge(source, into: target, problem: problem) }
        return outcomes + [last]
    }

    private func finishMerge(_ source: URL, into target: URL, problem: () -> Problem?) throws -> Outcome {
        guard try userNames(in: source).isEmpty else { return .skipped(source, reason: "옮기지 않은 항목이 있어 원본 폴더를 남겨 두었습니다.") }
        if let issue = problem() { throw issue }
        do {
            return .done(source, to: target, undo: [.move(Mark(try putInTrash(source)), back: source)])
        } catch {
            let warning = Problem("내용은 모두 옮겼지만 빈 원본 폴더를 휴지통으로 보내지 못했습니다: \(error.localizedDescription)", keep: [source])
            return .done(source, to: target, undo: [], warning: warning)
        }
    }
}
