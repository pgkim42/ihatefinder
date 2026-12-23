import Foundation

extension FileOps {
    /// Settles a name conflict at `target`, then writes there.
    func place(_ source: URL, at target: URL, move: Bool, job: FileJob, resolve: Resolve) throws -> Outcome {
        if move, target.standardizedFileURL == source.standardizedFileURL {
            return .done(source, to: source, undo: [])
        }
        // A case-only rename sees the source itself at the target on case-insensitive volumes.
        let sameItem = move && FileID(source).map { $0 == FileID(target) } == true
        guard exists(target), !sameItem else { return try put(source, at: target, move: move, replace: false, job: job) }
        // An item copied into its own folder, even through a link, can only be a duplicate.
        let folders = [source, target].map { $0.deletingLastPathComponent().resolvingSymlinksInPath().path }
        let choice = !move && folders[0] == folders[1] ? .keepBoth : resolve(source, target)
        try job.check()
        switch choice {
        case .skip:
            return .skipped(source)
        case .replace:
            return try put(source, at: target, move: move, replace: true, job: job)
        case .keepBoth:
            let free = freeName(target.lastPathComponent, in: target.deletingLastPathComponent(), from: 1)
            return try put(source, at: free, move: move, replace: false, job: job)
        }
    }

    /// Copies are staged on the destination volume, so a cancelled or failed copy never touches the target.
    /// A replaced item is moved aside, then trashed once the new one is in place.
    /// A move across volumes trashes the source only after the copy and an unchanged-source check.
    func put(_ source: URL, at target: URL, move: Bool, replace: Bool, job: FileJob) throws -> Outcome {
        let local = sameVolume(source, target.deletingLastPathComponent())
        if move, local, !replace {
            job.phase(.committing)
            try job.check()
            try FileManager.default.moveItem(at: source, to: target)
            return .done(source, to: target, undo: [.move(Mark(target), back: source)])
        }
        let snapshot = move && !local ? try Snapshot(source, job: job) : nil
        let stage = try Stage(beside: target)
        do {
            if !(move && local) { try copy(source, stage.incoming, clone && local, job) }
            job.phase(.committing)
            try job.check()
        } catch {
            try? FileManager.default.removeItem(at: stage.url)
            throw error
        }
        try commit((replace ? [(target, stage.old)] : []) + [(move && local ? source : stage.incoming, target)], stage: stage.url)
        let step = move ? UndoStep.move(Mark(target), back: source) : .trash(Mark(target))
        return settle(source, at: target, step: step, stage: stage, snapshot: snapshot)
    }

    /// The new item is in place, and nothing here may remove it: trash what it replaced, clean up,
    /// and for a move across volumes trash the source if it is unchanged.
    private func settle(_ source: URL, at target: URL, step: UndoStep, stage: Stage, snapshot: Snapshot?) -> Outcome {
        var problems: [Problem] = []
        var steps = [step]
        if exists(stage.old) {
            do {
                steps.insert(.move(Mark(try trash(stage.old)), back: target), at: 0)
            } catch {
                problems.append(Problem("새 대상은 완성되었지만 기존 대상을 휴지통으로 보내지 못했습니다: \(error.localizedDescription)", keep: [stage.old]))
            }
        }
        if problems.isEmpty {
            do {
                try FileManager.default.removeItem(at: stage.url)
            } catch {
                problems.append(Problem("임시 폴더 정리 실패: \(error.localizedDescription)", keep: [stage.url]))
            }
        }
        guard let snapshot else { return .done(source, to: target, undo: steps, warning: Problem(merging: problems)) }
        do {
            guard try Snapshot(source) == snapshot else { throw Problem("복사하는 동안 원본 또는 하위 항목이 변경되었습니다.") }
            _ = try trash(source)
            return .done(source, to: target, undo: steps, warning: Problem(merging: problems))
        } catch {
            problems.append(Problem("원본을 휴지통으로 보내지 않아 양쪽에 완성된 항목이 있습니다: \(error.localizedDescription)", keep: [source, target]))
            return .failed(source, Problem(merging: problems) ?? Problem(error))
        }
    }

    /// Performs renames in order. On failure, reverses the finished ones; whatever cannot be put back is reported.
    private func commit(_ renames: [(URL, URL)], stage: URL) throws {
        var finished: [(URL, URL)] = []
        do {
            for (from, to) in renames {
                try FileManager.default.moveItem(at: from, to: to)
                finished.append((from, to))
            }
        } catch {
            var stuck: [URL] = []
            for (from, to) in finished.reversed() where (try? FileManager.default.moveItem(at: to, to: from)) == nil {
                stuck.append(to)
            }
            guard stuck.isEmpty else { throw Problem("\(error.localizedDescription)\n원래 자리로 되돌리지 못한 항목이 있습니다.", keep: stuck) }
            try? FileManager.default.removeItem(at: stage)
            throw error
        }
    }

    func undo(_ step: UndoStep) -> Outcome {
        let mark = step.mark
        if let reason = changed(mark) { return .skipped(mark.url, reason: reason) }
        guard case let .move(_, back) = step else { return attempt(mark.url) { .done(mark.url, to: try trash(mark.url), undo: []) } }
        if let reason = taken(back, by: mark) { return .blocked(mark.url, reason: reason, retry: step) }
        return attempt(mark.url) { try put(mark.url, at: back, move: true, replace: false, job: FileJob()) }
    }

    /// Why the item at `mark` is no longer the one the operation left there.
    private func changed(_ mark: Mark) -> String? {
        let name = "‘\(mark.url.lastPathComponent)’"
        guard exists(mark.url) else { return "\(name): 항목이 없어 건너뛰었습니다." }
        guard let id = mark.id, let current = FileID(mark.url) else { return "\(name): 같은 항목인지 확인할 수 없어 건너뛰었습니다." }
        return id == current ? nil : "\(name): 그 사이 다른 항목으로 바뀌어 건너뛰었습니다."
    }

    /// Why `place` cannot take an item back. The item itself does not block it (a case-only rename).
    private func taken(_ place: URL, by mark: Mark) -> String? {
        let name = "‘\(place.lastPathComponent)’"
        if exists(place), mark.id == nil || FileID(place) != mark.id { return "\(name): 되돌릴 자리에 다른 항목이 있어 건너뛰었습니다." }
        return isFolder(place.deletingLastPathComponent()) ? nil : "\(name): 되돌릴 폴더가 없어 건너뛰었습니다."
    }
}

/// A hidden folder next to a destination: the incoming copy, and the item it replaces under its own name,
/// which is the name it will have in the Trash.
struct Stage {
    let url: URL
    let incoming: URL
    let old: URL

    init(beside target: URL) throws {
        url = target.deletingLastPathComponent().appendingPathComponent(".ihatefinder-transfer-\(UUID().uuidString)", isDirectory: true)
        incoming = url.appendingPathComponent("new")
        old = url.appendingPathComponent("old", isDirectory: true).appendingPathComponent(target.lastPathComponent)
        try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
}
