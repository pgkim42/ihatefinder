import Foundation

/// Undoing what operations did. Undoing what this reports does the same things again.
extension FileOps {
    private enum MissingItem { case blocked, gone }

    /// Undoes the steps last to first. Steps that changed nothing can be tried again.
    public func undo(_ steps: [UndoStep], job: FileJob = FileJob(), unlock: (([URL]) -> Bool)? = nil) -> [Outcome] {
        if let unlock, !job.isCancelled {
            // Never offer to unlock a replacement, even when the original was locked too.
            let locked = steps.map(\.mark).filter { (try? Stat($0.url.path).isLocked) == true && changed($0) == nil }
            if !locked.isEmpty {
                guard unlock(locked.map(\.url)), !job.isCancelled else { return [] }
                for mark in locked where changed(mark) == nil { setLocked(mark.url, false) }
            }
        }
        // A later step may need a folder, or a temporary name in a rotation, that an earlier one puts back.
        var missing: [String: MissingItem] = [:]
        var restored: [String: (before: FileID, after: FileID)] = [:]
        return steps.reversed().enumerated().map { index, recorded in
            let step = recorded.following(restored)
            guard !job.isCancelled else { return .blocked(step.item, reason: "취소해서 그대로 두었습니다.", retry: step) }
            job.start(step.item, item: index, of: steps.count)
            let result: Outcome
            if let dependency = dependency(of: step, in: missing) {
                let reason = "먼저 되돌려야 하는 항목을 복원하지 못해 그대로 두었습니다."
                result = dependency == .blocked ? .blocked(step.item, reason: reason, retry: step) : .skipped(step.item, reason: reason)
            } else {
                result = undo(step, job: job)
            }
            if result.destination == nil, let place = step.origin {
                missing[place.path] = result.retry == nil ? .gone : .blocked
            } else if let place = result.destination, let before = step.mark.id, let after = result.undo.last?.mark.id,
                      before != after, place == step.origin, isPlainFolder(place) {
                restored[place.path] = (before, after)
            }
            return result
        }
    }

    /// Whether the prerequisite can be retried. Never put children into a different folder occupying the original name.
    private func dependency(of step: UndoStep, in missing: [String: MissingItem]) -> MissingItem? {
        guard !missing.isEmpty else { return nil }
        for url in [step.item, step.origin].compactMap({ $0 }) {
            var path = url.path
            while !path.isEmpty, path != "/" {
                if let item = missing[path] { return item }
                path = (path as NSString).deletingLastPathComponent
            }
        }
        return nil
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
        if let home = step.home, let reason = taken(home, by: mark) { return .blocked(mark.url, reason: reason, retry: step) }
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
        case let .restore(copy, original, home, dates)
            where changed(original) == nil && matches(copy.url, original.url, partial: false, job: job, dates: dates):
            let back = home.url
            // The original comes back with its identity, so whatever was done to it before can be undone as well.
            try moveItem(original.url, to: back)
            do { _ = try putInTrash(copy.url) } catch {
                let warning = Problem("원본은 제자리에 돌아왔지만 옮긴 사본을 휴지통으로 보내지 못했습니다: \(Problem.reason(error))", keep: [copy.url])
                return .done(copy.url, to: back, undo: [], warning: warning)
            }
            return .done(copy.url, to: back, undo: [.move(Mark(back), back: copy.url)])
        case let .move(mark, home), let .restore(mark, _, home, _):
            let back = home.url
            if !sameVolume(mark.url, back.deletingLastPathComponent()), let size = try? measure([mark.url], job: job).bytes { job.expect(size) }
            let parent = mark.url.deletingLastPathComponent()
            let fromTrash = trashOrigins.origin(of: mark) != nil || (isInTrash(parent) && !isInTrash(parent.deletingLastPathComponent()))
            let outcome = try put(mark.url, at: back, move: true, job: job)
            // Only the system can put something into the Trash.
            guard fromTrash, case let .done(_, _, _, warning) = outcome else { return outcome }
            return .done(mark.url, to: back, undo: [.trash(Mark(back), ifEmpty: isEmptyFolder(back))], warning: warning)
        }
    }

    /// Nobody would miss it: a new folder, or one that a move has emptied.
    func isEmptyFolder(_ url: URL) -> Bool {
        isPlainFolder(url) && (try? userNames(in: url))?.isEmpty == true
    }

    /// A failed move may have copied only part of the original. Every copied item must still have a counterpart.
    private func matches(_ copy: URL, _ original: URL, partial: Bool, job: FileJob, dates: UndoStep.CopyDates? = nil) -> Bool {
        guard !job.isCancelled, let one = try? Stat(copy.path), let other = try? Stat(original.path) else { return false }
        let (new, old) = (one.raw.st_mtimespec, other.raw.st_mtimespec)
        if !one.isDirectory && !one.isLink {
            let unchanged = dates?.matches(old, new) ?? (new.tv_sec == old.tv_sec && new.tv_nsec == old.tv_nsec)
            guard partial || unchanged else { return false }
            return (try? sameFile(copy, original, job: job)) != nil
        }
        guard sameAttributes(copy.path, one, original.path, other) else { return false }
        if one.isDirectory {
            guard partial || (new.tv_sec == old.tv_sec && new.tv_nsec == old.tv_nsec) else { return false }
            let names = { (folder: URL) in
                try? userNames(in: folder).map(\.precomposedStringWithCanonicalMapping).sorted()
            }
            guard let inside = names(copy), partial || inside == names(original) else { return false }
            return inside.allSatisfy { matches(copy.appendingPathComponent($0), original.appendingPathComponent($0), partial: partial, job: job) }
        }
        let targets = [copy, original].map { try? FileManager.default.destinationOfSymbolicLink(atPath: $0.path).precomposedStringWithCanonicalMapping }
        return targets[0] != nil && targets[0] == targets[1]
    }

    private static func accessRules(_ path: String) -> Data? {
        guard let rules = acl_get_link_np(path, ACL_TYPE_EXTENDED) else {
            // Darwin also returns ENOENT for an existing file without an ACL.
            return errno == ENOENT && (try? Stat(path)) != nil ? Data() : nil
        }
        defer { acl_free(UnsafeMutableRawPointer(rules)) }
        let size = acl_size(rules)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let copied = data.withUnsafeMutableBytes { acl_copy_ext($0.baseAddress, rules, size) }
        return copied == size ? data : nil
    }

    /// Neither merging nor undoing should discard a file with different permissions, flags, tags or resource forks.
    func sameAttributes(_ copy: String, _ one: Stat, _ original: String, _ other: Stat) -> Bool {
        let differences = one.raw.st_flags ^ other.raw.st_flags
        guard one.raw.st_mode == other.raw.st_mode, differences & ~UInt32(SF_DATALESS | UF_COMPRESSED) == 0,
              let rules = Self.accessRules(copy), rules == Self.accessRules(original),
              let names = try? Self.attributes(of: copy), names == (try? Self.attributes(of: original)) else { return false }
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
    private func taken(_ home: UndoStep.Home, by mark: Mark) -> String? {
        let place = home.url
        let name = "‘\(place.lastPathComponent)’"
        if exists(place), mark.id == nil || FileID(place) != mark.id { return "\(name): 되돌릴 자리에 다른 항목이 있어 건너뛰었습니다." }
        guard isFolder(place.deletingLastPathComponent()) else { return "\(name): 되돌릴 폴더가 없어 건너뛰었습니다." }
        return home.isCurrent ? nil : "\(name): 원래 폴더와 같은 폴더인지 확인할 수 없어 건너뛰었습니다."
    }
}
