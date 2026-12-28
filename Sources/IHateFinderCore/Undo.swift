import Foundation

/// Undoing what operations did. Undoing what this reports does the same things again.
extension FileOps {
    /// Undoes the steps last to first. Steps that changed nothing can be tried again.
    public func undo(_ steps: [UndoStep], job: FileJob = FileJob()) -> [Outcome] {
        steps.reversed().enumerated().map { index, step in
            guard !job.isCancelled else { return .blocked(step.item, reason: "취소해서 그대로 두었습니다.", retry: step) }
            job.start(step.item, item: index, of: steps.count)
            return undo(step, job: job)
        }
    }

    private func undo(_ step: UndoStep, job: FileJob) -> Outcome {
        let mark = step.mark
        if let reason = changed(mark) {
            return isDiskGone(mark.url) ? .blocked(mark.url, reason: "디스크가 연결되어 있지 않습니다.", retry: step) : .skipped(mark.url, reason: reason)
        }
        if case .trash(_, ifEmpty: true, _) = step, !isEmptyFolder(mark.url) {
            return .blocked(mark.url, reason: "‘\(mark.url.lastPathComponent)’: 안에 다른 항목이 있어 그대로 두었습니다.", retry: step)
        }
        if case let .trash(_, _, original?) = step, !matches(mark.url, original, partial: true, job: job) {
            if job.isCancelled { return .blocked(mark.url, reason: "취소해서 그대로 두었습니다.", retry: step) }
            return isDiskGone(original) ? .blocked(mark.url, reason: "원본이 있던 디스크가 연결되어 있지 않습니다.", retry: step)
                : .skipped(mark.url, reason: "‘\(mark.url.lastPathComponent)’: 원본에 같은 내용이 있는지 확인할 수 없어 사본을 남겼습니다.")
        }
        if let place = step.origin, let reason = taken(place, by: mark) { return .blocked(mark.url, reason: reason, retry: step) }
        let outcome = attempt(mark.url) { try carryOut(step, job) }
        switch outcome {
        case .cancelled: return .blocked(mark.url, reason: "취소해서 그대로 두었습니다.", retry: step)
        // Nothing has happened to the item, so it can be tried again.
        case .failed(_, let problem) where problem.keep.isEmpty && changed(mark) == nil:
            return .blocked(mark.url, reason: "되돌리지 못했습니다. \(problem.message)", retry: step)
        default: return outcome
        }
    }

    private func carryOut(_ step: UndoStep, _ job: FileJob) throws -> Outcome {
        switch step {
        case let .trash(mark, _, _):
            let trashed = try putInTrash(mark.url)
            return .done(mark.url, to: trashed, undo: [.move(Mark(trashed), back: mark.url)])
        case let .restore(copy, original, back) where changed(original) == nil && matches(copy.url, original.url, partial: false, job: job):
            // The original comes back with its identity, so whatever was done to it before can be undone as well.
            try moveItem(original.url, to: back)
            do { _ = try putInTrash(copy.url) } catch {
                let warning = Problem("원본은 제자리에 돌아왔지만 옮긴 사본을 휴지통으로 보내지 못했습니다: \(Problem.reason(error))", keep: [copy.url])
                return .done(copy.url, to: back, undo: [], warning: warning)
            }
            return .done(copy.url, to: back, undo: [.move(Mark(back), back: copy.url)])
        case let .move(mark, back), let .restore(mark, _, back):
            if !sameVolume(mark.url, back.deletingLastPathComponent()), let size = try? measure([mark.url], job: job).bytes { job.expect(size) }
            let outcome = try put(mark.url, at: back, move: true, replace: false, job: job)
            // Only the system can put something into the Trash.
            guard isInTrash(mark.url), case let .done(_, _, _, warning) = outcome else { return outcome }
            return .done(mark.url, to: back, undo: [.trash(Mark(back), ifEmpty: isEmptyFolder(back))], warning: warning)
        }
    }

    /// Nobody would miss it: a new folder, or one that a move has emptied.
    func isEmptyFolder(_ url: URL) -> Bool {
        isPlainFolder(url) && (try? names(in: url))?.allSatisfy { $0 == ".DS_Store" } == true
    }

    /// A failed move may have copied only part of the original. Every copied item must still have a counterpart.
    private func matches(_ copy: URL, _ original: URL, partial: Bool, job: FileJob) -> Bool {
        guard !job.isCancelled, let one = try? Stat(copy.path), let other = try? Stat(original.path),
              one.raw.st_mode == other.raw.st_mode, sameAttributes(copy.path, original.path) else { return false }
        if one.isDirectory {
            let names = { (folder: URL) in
                try? names(in: folder).filter { $0 != ".DS_Store" }.map(\.precomposedStringWithCanonicalMapping).sorted()
            }
            guard let inside = names(copy), partial || inside == names(original) else { return false }
            return inside.allSatisfy { matches(copy.appendingPathComponent($0), original.appendingPathComponent($0), partial: partial, job: job) }
        }
        if one.isLink {
            let targets = [copy, original].map { try? FileManager.default.destinationOfSymbolicLink(atPath: $0.path).precomposedStringWithCanonicalMapping }
            return targets[0] != nil && targets[0] == targets[1]
        }
        let (new, old) = (one.raw.st_mtimespec, other.raw.st_mtimespec)
        guard partial || abs(new.tv_sec - old.tv_sec) <= 2 else { return false }
        return (try? sameFile(copy, original, job: job)) != nil
    }

    /// A tag or resource fork can change without touching the data fork or its modification time.
    private func sameAttributes(_ copy: String, _ original: String) -> Bool {
        guard let names = try? Self.attributes(of: copy), names == (try? Self.attributes(of: original)) else { return false }
        return names.allSatisfy { name in
            let size = getxattr(copy, name, nil, 0, 0, XATTR_NOFOLLOW)
            // A resource fork can be as large as a file. Keep the copy rather than loading it all into memory.
            guard size >= 0, size <= 1 << 20, getxattr(original, name, nil, 0, 0, XATTR_NOFOLLOW) == size else { return false }
            var first = Data(count: size)
            var second = Data(count: size)
            return first.withUnsafeMutableBytes { getxattr(copy, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) } == size
                && second.withUnsafeMutableBytes { getxattr(original, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) } == size
                && first == second
        }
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
