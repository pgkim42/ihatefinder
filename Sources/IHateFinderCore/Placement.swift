import Foundation

extension FileOps {
    /// Copies are staged on the destination volume, so a cancelled or failed copy never touches the target.
    /// A replaced item is moved aside, then trashed once the new one is in place.
    /// A move across volumes trashes the source only after the copy and an unchanged-source check.
    func put(_ source: URL, at target: URL, move: Bool, replacing: Stat? = nil, job: FileJob) throws -> Outcome {
        let local = sameVolume(source, target.deletingLastPathComponent())
        let replace = replacing != nil
        if let item = locked((move ? [source] : []) + (replace ? [target] : [])).first {
            throw Problem("‘\(item.lastPathComponent)’은(는) 잠긴 항목입니다. 정보 보기에서 잠금을 푼 뒤 다시 시도하십시오.")
        }
        let origin = move ? UndoStep.Home(source) : nil
        if let origin, local, !replace {
            let original = try Stat(source.path)
            let home = TransferFolder(target.deletingLastPathComponent())
            job.phase(.committing)
            try job.check()
            if let problem = home.problem { throw problem }
            try original.checkUnchanged(source)
            try moveItem(source, to: target)
            return .done(source, to: target, undo: [.move(Mark(target), to: origin)])
        }
        if replace, try isInside(source.deletingLastPathComponent(), target) {
            throw Problem("‘\(source.lastPathComponent)’은(는) 바꾸려는 폴더 안에 있습니다. 합치기나 둘 다 유지를 고르십시오.")
        }
        let snapshot = move && !local ? try Snapshot(source, job: job) : nil
        let original = move && local ? try Stat(source.path) : nil
        let displaced = replace ? Address.listed(target, in: target.deletingLastPathComponent()) : target
        var stage = try Stage(beside: displaced, in: stages)
        do {
            if !(move && local) { stage.missing = try copy(source, into: stage, clone: clone && local, job: job) }
            job.phase(.committing)
            try job.check()
            try stage.checkHome()
            try original?.checkUnchanged(source)
            try replacing?.checkUnchanged(target)
        } catch {
            stage.discard()
            throw error
        }
        // What was copied along with the item would keep it from being put in its place.
        let restraints = move && local ? nil : Restraints(takenOff: stage.incoming)
        try commit(source, at: target, isCopied: !(move && local), replace: replace, stage: stage)
        restraints?.putBack(on: stage.beside(target))
        return settle(source, at: target, origin: origin, stage: stage, snapshot: snapshot)
    }

    /// Copies to the stage and says what is missing there, because it could not be read.
    private func copy(_ source: URL, into stage: Stage, clone: Bool, job: FileJob) throws -> Problem? {
        do {
            try copy(source, stage.incoming, clone, job)
            try stage.checkHome()
        } catch {
            _ = job.takeMissing()
            guard clone, let failure = error as? POSIXError, !Problem.endsAll(failure.code.rawValue) else { throw error }
            // Cloning locks a folder before it is filled; copying does not.
            try stage.empty()
            return try copy(source, into: stage, clone: false, job: job)
        }
        let missing = try job.takeMissing().map {
            guard let path = $0.key.pathBelow(source.path) else { throw Problem("복사하지 못한 항목의 위치를 확인할 수 없습니다.") }
            return (path: path, miss: $0.value)
        }.sorted { $0.path < $1.path }
        if clone, !missing.isEmpty {
            // The same goes for a read-only folder.
            try stage.empty()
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
    private func settle(_ source: URL, at target: URL, origin: UndoStep.Home?, stage: Stage, snapshot: Snapshot?) -> Outcome {
        let dates = snapshot == nil ? nil : UndoStep.CopyDates(source, stage.beside(target))
        var problems = [stage.missing].compactMap { $0 }
        var replaced: URL?
        if exists(stage.old) {
            do {
                replaced = try putInTrash(stage.old, from: stage.original)
            } catch {
                let kept = keep(stage.old, in: stage.place.deletingLastPathComponent())
                if kept != stage.old { replaced = kept }
                problems.append(Problem("새 대상은 완성되었지만 기존 대상을 휴지통으로 보내지 못해 남겨 두었습니다: \(Problem.reason(error))", keep: [kept]))
            }
        }
        // Another app can have given a folder above them another name by now.
        let target = stage.beside(target)
        var steps = replaced.map { [UndoStep.move(Mark($0), back: stage.original)] } ?? []
        if !stage.discard(), !exists(stage.old) { problems.append(Problem("임시 폴더를 지우지 못했습니다.", keep: [stage.place])) }
        guard let snapshot, let origin else {
            steps.append(origin.map { .move(Mark(target), to: $0) } ?? .trash(Mark(target)))
            return .done(source, to: target, undo: steps, warning: Problem(merging: problems))
        }
        do {
            guard stage.missing == nil else { throw Problem("빠진 항목이 있습니다.") }
            guard try snapshot.isSame(as: Snapshot(source)) else { throw Problem("복사하는 동안 원본 또는 하위 항목이 변경되었습니다.") }
            steps.append(.restore(Mark(target), original: Mark(try putInTrash(source)), to: origin, dates: dates))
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
        let move = moveAtCommit ?? moveItem
        var isAside = false
        do {
            if replace {
                try move(target, stage.old)
                isAside = true
            }
            try move(isCopied ? stage.incoming : source, target)
        } catch {
            let isStuck = isAside && (try? move(stage.old, stage.original)) == nil
            let (old, name) = (stage.old, (isCopied || isAside != replace ? target : source).lastPathComponent)
            stage.discard()
            let reason = "‘\(name)’을(를) 옮기지 못했습니다. \(Problem.reason(error))"
            guard !isStuck else { throw Problem("\(reason)\n원래 자리로 되돌리지 못한 항목이 있습니다.", keep: [old]) }
            throw Problem(reason, endsAll: Problem(error).endsAll)
        }
    }
}
