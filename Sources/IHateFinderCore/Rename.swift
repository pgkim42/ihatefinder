import Foundation

// An unchanged name may already have spaces at its ends.
private func batchTarget(_ name: String, original: String) -> String {
    name == original ? original : name.trimmingCharacters(in: .whitespaces)
}

private func caseSensitive(_ folder: URL) -> Bool {
    (try? folder.real.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) == true
}

private func batchKey(_ folder: URL, _ name: String, exact: Bool) -> String {
    let composed = name.precomposedStringWithCanonicalMapping
    return folder.path + "/" + (exact ? composed : composed.folding(options: .caseInsensitive, locale: nil))
}

/// A rule that gives several items new names at once.
public enum BatchName: Equatable, Sendable {
    /// Replaces text wherever it occurs, without regard to case.
    case replace(String, with: String)
    case add(before: String, after: String)
    /// `이름 (1)`, `이름 (2)` in the order shown, or with another number and more digits.
    case number(String, start: Int, digits: Int)

    /// The new names in the same order. Extensions stay as they are; folders have none.
    public func names(for entries: [FileEntry]) -> [String] {
        entries.enumerated().map { index, entry in
            let range = entry.renameRange
            let (stem, type) = ((entry.name as NSString).substring(to: range.length), (entry.name as NSString).substring(from: range.length))
            let proposed: String
            switch self {
            case let .replace(old, new): proposed = old.isEmpty ? entry.name : replaced(stem, old, new) + type
            case let .add(before, after): proposed = before + stem + after + type
            case let .number(name, start, digits):
                let width = max(1, digits)
                // A sequence starting at Int.max can continue in UInt.
                let number = start >= 0
                    ? String(format: "%0\(width)llu", UInt(start) + UInt(index))
                    : String(format: "%0\(width)lld", start + index)
                proposed = (digits > 1 ? "\(name) \(number)" : "\(name) (\(number))") + type
            }
            return batchTarget(proposed, original: entry.name)
        }
    }

    /// What is wrong with new names, by the place of their item. `others` are the names that are taken in the folder.
    public static func problems(_ names: [String], for entries: [FileEntry], others: [String], exact: Bool = false) -> [Int: String] {
        let key = { (folder: URL, name: String) in batchKey(folder, name, exact: exact) }
        let folders = entries.map { $0.url.deletingLastPathComponent() }
        let wanted = Dictionary(grouping: names.indices) { key(folders[$0], names[$0]) }
        let own = Set(entries.map { key($0.url.deletingLastPathComponent(), $0.name) })
        let taken = Set(folders.first.map { folder in others.map { key(folder, $0) } } ?? []).subtracting(own)
        return names.indices.reduce(into: [:]) { problems, index in
            let name = key(folders[index], names[index])
            if names[index] != entries[index].name, let problem = FileOps.nameProblem(names[index]) {
                problems[index] = problem
            } else if names[index].hasPrefix("."), !entries[index].isDirectory, names[index] == "." + entries[index].name.fileExtension {
                problems[index] = "확장자 앞에 이름이 필요합니다."
            } else if wanted[name].map({ $0.count > 1 }) == true {
                problems[index] = "여러 항목의 이름이 같아집니다."
            } else if taken.contains(name) {
                problems[index] = "이미 있는 이름입니다."
            }
        }
    }

    private func replaced(_ stem: String, _ old: String, _ new: String) -> String {
        // The disk may spell Hangul and accents in pieces.
        stem.precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: old.precomposedStringWithCanonicalMapping, with: new, options: .caseInsensitive)
    }
}

extension FileOps {
    /// Reads only the names, including hidden items. The preview needs the same spelling rules as the rename.
    public func namesForRenaming(in folder: URL) throws -> (names: [String], exact: Bool) {
        (try names(in: folder), caseSensitive(folder))
    }

    /// Why a new name cannot be used; nil when it can.
    public static func nameProblem(_ name: String) -> String? {
        if name.isEmpty { return "이름이 비어 있습니다." }
        if name.utf8.contains(UInt8(ascii: "/")) { return "이름에 ‘/’는 쓸 수 없습니다." }
        if name.utf8.contains(0) { return "이름에 널 문자는 쓸 수 없습니다." }
        if name == "." || name == ".." { return "그 이름은 쓸 수 없습니다." }
        if name.rangeOfCharacter(from: .newlines) != nil { return "이름에 줄바꿈은 쓸 수 없습니다." }
        // Foundation decomposes names before the move. Count the spelling it sends, not UTF-8 bytes.
        let spelling = String(cString: FileManager.default.fileSystemRepresentation(withPath: name))
        if spelling.utf16.count > Int(NAME_MAX) { return Problem.text(ENAMETOOLONG) }
        return nil
    }

    private typealias Rename = (source: URL, target: URL, original: Stat)

    /// All of the names have to be free, or be given up by another of the items; otherwise nothing changes.
    public func rename(_ items: [URL], to names: [String], job: FileJob) -> [Outcome] {
        var plan: [Rename] = []
        for (item, proposed) in zip(items, names) {
            let name = batchTarget(proposed, original: item.lastPathComponent)
            if name == item.lastPathComponent { continue }
            // Before making a path: a slash or an empty name would lead somewhere else.
            if let problem = Self.nameProblem(name) { return [.failed(item, Problem("‘\(item.lastPathComponent)’: \(problem) 아무것도 바꾸지 않았습니다."))] }
            if Stage.protects(item) { return [.failed(item, Stage.unavailable)] }
            guard let original = try? Stat(item.path) else { return [.failed(item, Problem("‘\(item.lastPathComponent)’: 원본 항목이 없습니다."))] }
            plan.append((item, item.deletingLastPathComponent().appendingPathComponent(name), original))
        }
        if let failure = renameProblem(plan) { return [failure] }
        // Search results can hold a folder and something inside it, and everything in there has to have its name before the folder goes.
        let depths = Dictionary(grouping: plan) { $0.0.pathComponents.count }.sorted { $0.key > $1.key }.map(\.value)
        var outcomes: [Outcome] = []
        for (index, plan) in depths.enumerated() {
            let done = carryOut(plan, job: job)
            outcomes += done
            guard done.allSatisfy({ $0.destination != nil }) else { return outcomes + depths[(index + 1)...].joined().map { .unprocessed($0.0) } }
        }
        return outcomes
    }

    /// Renames items none of which is inside another one, each as soon as its new name is free.
    private func carryOut(_ plan: [Rename], job: FileJob) -> [Outcome] {
        var (waiting, outcomes, last) = (plan, [Outcome](), 0)
        var rotation: Int?
        while !waiting.isEmpty {
            // Names can go round in a circle; one item steps aside for the others. Numbers mostly go up or down one after the other,
            // so the next to go is beside the last one.
            let index = [[last - 1, last], Array(waiting.indices)].lazy.joined().first { index in
                waiting.indices.contains(index) && (!exists(waiting[index].1) || sameEntry(waiting[index].0, waiting[index].1))
            }
            last = index ?? 0
            let (source, target, original) = waiting.remove(at: last)
            let first = rotation.map { outcomes[$0] }
            let owner = first.flatMap { $0.destination == source ? $0.source : nil }
            let aside = { freeName(source.lastPathComponent, in: source.deletingLastPathComponent(), from: 1, isFolder: isPlainFolder(source)) }
            let place = index == nil ? aside() : target
            let outcome = attempt(owner ?? source) {
                try job.check()
                // A rotation always frees a name. If that name was taken again, another temporary name cannot help.
                if index == nil, first != nil { throw Problem("이름을 바꾸는 동안 다른 항목이 그 이름을 사용했습니다.") }
                guard original.identifies(source) else { throw Problem("이름을 바꾸는 동안 원본 항목이 바뀌어 그대로 두었습니다.") }
                try moveItem(source, to: place)
                return .done(source, to: place, undo: [.move(Mark(place), back: source)])
            }
            guard outcome.destination != nil else {
                return interrupted(plan, outcome, after: outcomes, rotation: rotation ?? outcomes.count)
            }
            if index == nil {
                rotation = outcomes.count
                waiting.append((place, target, original))
            } else if owner != nil { rotation = nil }
            outcomes.append(outcome)
        }
        return outcomes
    }

    /// Only the unfinished rotation needs to be unwound. Independent names were already final.
    private func interrupted(_ plan: [Rename], _ failure: Outcome, after done: [Outcome], rotation: Int) -> [Outcome] {
        var kept = done
        while kept.count > rotation, case let .move(mark, back)? = kept.last?.undo.first, mark.isCurrent,
              back.isCurrent, !exists(back.url), (try? moveItem(mark.url, to: back.url)) != nil {
            kept.removeLast()
        }
        if kept.count > rotation, let place = kept[rotation].destination {
            let warning = Problem("원래 이름을 복구하지 못해 임시 이름으로 남겼습니다.", keep: [place])
            let step = kept[rotation]
            kept[rotation] = .done(step.source, to: place, undo: step.undo, warning: warning)
        }
        let attempted = Set(kept.map(\.source) + [failure.source])
        return kept + [failure] + plan.compactMap { attempted.contains($0.0) ? nil : .unprocessed($0.0) }
    }

    private func renameProblem(_ plan: [Rename]) -> Outcome? {
        let exact = Set(plan.map { $0.source.deletingLastPathComponent() }).filter(caseSensitive)
        let key = { (url: URL) in
            let folder = url.deletingLastPathComponent()
            return batchKey(folder, url.lastPathComponent, exact: exact.contains(folder))
        }
        let given = Dictionary(grouping: plan) { key($0.source) }
        var taken = Set<String>()
        for (source, target, _) in plan {
            if !taken.insert(key(target)).inserted {
                return .failed(source, Problem("‘\(target.lastPathComponent)’: 여러 항목의 이름이 같아집니다. 아무것도 바꾸지 않았습니다."))
            }
            // Check the actual item as well as the spelling.
            if exists(target), given[key(target)]?.contains(where: { $0.original.identifies(target) }) != true {
                return .failed(source, Problem("‘\(target.lastPathComponent)’: 이미 있는 이름입니다. 아무것도 바꾸지 않았습니다."))
            }
        }
        return nil
    }
}
