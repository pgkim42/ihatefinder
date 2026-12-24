import Foundation

extension FileOps {
    /// Settles a name conflict at `target`, then writes there.
    func place(_ source: URL, at target: URL, move: Bool, job: FileJob, resolve: Resolve) throws -> [Outcome] {
        if move, target.standardizedFileURL == source.standardizedFileURL {
            return [.done(source, to: source, undo: [])]
        }
        // A case-only rename sees the source itself at the target on case-insensitive volumes.
        let sameItem = move && FileID(source).map { $0 == FileID(target) } == true
        guard exists(target), !sameItem else { return [try put(source, at: target, move: move, replace: false, job: job)] }
        // An item copied into its own folder, even through a link, can only be a duplicate.
        let folders = [source, target].map { $0.deletingLastPathComponent().resolvingSymlinksInPath().path }
        let choice = !move && folders[0] == folders[1] ? .keepBoth : resolve(source, target)
        try job.check()
        switch choice {
        case .skip:
            return [.skipped(source)]
        case .replace:
            return [try put(source, at: target, move: move, replace: true, job: job)]
        case .keepBoth:
            let free = freeName(target.lastPathComponent, in: target.deletingLastPathComponent(), from: 1, isFolder: isPlainFolder(source))
            return [try put(source, at: free, move: move, replace: false, job: job)]
        }
    }

    /// The size of two files with the same contents. Size and date alone are not enough: files written together often share both.
    func sameFile(_ source: URL, _ target: URL, job: FileJob) throws -> Int64? {
        guard let (a, b) = try? (Stat(source.path).raw, Stat(target.path).raw), a.st_mode & S_IFMT == S_IFREG, b.st_mode & S_IFMT == S_IFREG,
              a.st_size == b.st_size, let one = try? FileHandle(forReadingFrom: source), let other = try? FileHandle(forReadingFrom: target) else { return nil }
        defer { [one, other].forEach { try? $0.close() } }
        var place: Int64 = 0
        while place < a.st_size {
            try job.check()
            let count: Int? = autoreleasepool {
                guard let part = try? one.read(upToCount: 1 << 20), !part.isEmpty, part == (try? other.read(upToCount: 1 << 20)) else { return nil }
                return part.count
            }
            guard let count else { return nil }
            place += Int64(count)
        }
        // Reading can take minutes, and the other file can be another one by then, or gone. One of the two is about to go because of it.
        guard let now = try? Stat(target.path), Stat(raw: b).isSame(as: now) else { return nil }
        return Int64(a.st_size)
    }

    /// Copies are staged on the destination volume, so a cancelled or failed copy never touches the target.
    /// A replaced item is moved aside, then trashed once the new one is in place.
    /// A move across volumes trashes the source only after the copy and an unchanged-source check.
    func put(_ source: URL, at target: URL, move: Bool, replace: Bool, job: FileJob) throws -> Outcome {
        let local = sameVolume(source, target.deletingLastPathComponent())
        if let item = locked((move ? [source] : []) + (replace ? [target] : [])).first {
            throw Problem("‘\(item.lastPathComponent)’은(는) 잠긴 항목입니다. Finder에서 잠금을 푼 뒤 다시 시도하십시오.")
        }
        if move, local, !replace {
            job.phase(.committing)
            try job.check()
            try moveItem(source, to: target)
            return .done(source, to: target, undo: [.move(Mark(target), back: source)])
        }
        if replace, try isInside(source.deletingLastPathComponent(), target) {
            throw Problem("‘\(source.lastPathComponent)’은(는) 바꾸려는 폴더 안에 있습니다. 둘 다 유지를 고르십시오.")
        }
        let snapshot = move && !local ? try Snapshot(source, job: job) : nil
        var stage = try Stage(beside: target, in: stages)
        do {
            if !(move && local) { stage.missing = try copy(source, into: stage, clone: clone && local, job: job) }
            job.phase(.committing)
            try job.check()
        } catch {
            stage.discard()
            throw error
        }
        // What was copied along with the item would keep it from being put in its place.
        let restraints = move && local ? nil : Restraints(takenOff: stage.incoming)
        try commit(source, at: target, isCopied: !(move && local), replace: replace, stage: stage)
        restraints?.putBack(on: stage.beside(target))
        return settle(source, at: target, move: move, stage: stage, snapshot: snapshot)
    }

    /// Copies to the stage and says what is missing there, because it could not be read.
    private func copy(_ source: URL, into stage: Stage, clone: Bool, job: FileJob) throws -> Problem? {
        do {
            try copy(source, stage.incoming, clone, job)
        } catch let error as POSIXError where clone && !Problem.endsAll(error.code.rawValue) {
            // Cloning locks a folder before it is filled; copying does not.
            stage.empty()
            _ = job.takeMissing()
            return try copy(source, into: stage, clone: false, job: job)
        }
        let missing = job.takeMissing().map { (path: String($0.key.dropFirst(source.path.count + 1)), miss: $0.value) }.sorted { $0.path < $1.path }
        if clone, !missing.isEmpty {
            // The same goes for a read-only folder.
            stage.empty()
            return try copy(source, into: stage, clone: false, job: job)
        }
        // Half a file would look like a whole one. Where nothing of it was written there can be another item, with the same name in other letters.
        for (path, miss) in missing where miss.isHalf && !isFolder(stage.incoming.appendingPathComponent(path)) {
            try? FileManager.default.removeItem(at: stage.incoming.appendingPathComponent(path))
        }
        if Volume(stage.place).hasSidecars { dropSidecars(in: stage.incoming, of: source) }
        guard !missing.isEmpty else { return nil }
        let lines = missing.prefix(20).map { "\($0.path): \(Problem.text($0.miss.code))" } + (missing.count > 20 ? ["외 \(missing.count - 20)개"] : [])
        return Problem("읽거나 쓰지 못해 빠진 항목이 \(missing.count)개 있습니다.\n" + lines.joined(separator: "\n"))
    }

    /// The new item is in place, and nothing here may remove it: trash what it replaced, clean up,
    /// and for a move across volumes trash the source if it is unchanged.
    private func settle(_ source: URL, at target: URL, move: Bool, stage: Stage, snapshot: Snapshot?) -> Outcome {
        var problems = [stage.missing].compactMap { $0 }
        var replaced: URL?
        if exists(stage.old) {
            do {
                replaced = try putInTrash(stage.old)
            } catch {
                let kept = keep(stage.old, in: stage.place.deletingLastPathComponent())
                if kept != stage.old { replaced = kept }
                problems.append(Problem("새 대상은 완성되었지만 기존 대상을 휴지통으로 보내지 못해 남겨 두었습니다: \(Problem.reason(error))", keep: [kept]))
            }
        }
        // Another app can have given a folder above them another name by now.
        let target = stage.beside(target)
        var steps = replaced.map { [UndoStep.move(Mark($0), back: target)] } ?? []
        if !stage.discard(), !exists(stage.old) { problems.append(Problem("임시 폴더를 지우지 못했습니다.", keep: [stage.place])) }
        guard let snapshot else {
            steps.append(move ? .move(Mark(target), back: source) : .trash(Mark(target)))
            return .done(source, to: target, undo: steps, warning: Problem(merging: problems))
        }
        do {
            guard stage.missing == nil else { throw Problem("빠진 항목이 있습니다.") }
            guard try snapshot.isSame(as: Snapshot(source)) else { throw Problem("복사하는 동안 원본 또는 하위 항목이 변경되었습니다.") }
            steps.append(.restore(Mark(target), original: Mark(try putInTrash(source)), back: source))
            return .done(source, to: target, undo: steps, warning: Problem(merging: problems))
        } catch {
            let replaced = steps.map(\.item).filter(isInTrash)
            let text = "원본을 휴지통으로 보내지 않아 양쪽에 항목이 있습니다: \(error.localizedDescription)"
            problems.append(Problem(text + (replaced.isEmpty ? "" : "\n바꾼 항목은 휴지통에 있습니다."), keep: [source, target] + replaced))
            var problem = Problem(merging: problems) ?? Problem(error)
            problem.undo = steps + [.trash(Mark(target), whileThere: source)]
            return .failed(source, problem)
        }
    }

    /// Where a disk has no Trash, a replaced item stays in sight under another name.
    func keep(_ old: URL, in folder: URL) -> URL {
        let place = freeName(old.lastPathComponent, in: folder, from: 1, isFolder: isPlainFolder(old))
        return (try? moveItem(old, to: place)) == nil ? old : place
    }

    /// Puts a finished item in its place. What it replaces steps aside first, and comes back when that does not work.
    private func commit(_ source: URL, at target: URL, isCopied: Bool, replace: Bool, stage: Stage) throws {
        var isAside = false
        do {
            if replace {
                try moveItem(target, to: stage.old)
                isAside = true
            }
            try moveItem(isCopied ? stage.incoming : source, to: target)
        } catch {
            let isStuck = isAside && (try? moveItem(stage.old, to: stage.beside(target))) == nil
            let (old, name) = (stage.old, (isCopied || isAside != replace ? target : source).lastPathComponent)
            stage.discard()
            let reason = "‘\(name)’을(를) 옮기지 못했습니다. \(Problem.reason(error))"
            guard !isStuck else { throw Problem("\(reason)\n원래 자리로 되돌리지 못한 항목이 있습니다.", keep: [old]) }
            throw Problem(reason, endsAll: Problem(error).endsAll)
        }
    }
}
