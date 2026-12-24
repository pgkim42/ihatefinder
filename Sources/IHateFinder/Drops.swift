import AppKit
import IHateFinderCore

/// What letting go on an item means.
enum Landing: Equatable {
    /// The item is a folder, or a link to one.
    case inside(URL)
    /// The folder that shows the item.
    case beside
    /// Where the link leads is not known yet.
    case unknown
}

/// What one drag carries and may do. AppKit asks on every mouse move, so the answers are kept for the length of the drag.
@MainActor
final class DragReader {
    /// Files, and those that a mail or a web page only makes when they are dropped.
    static let types: [NSPasteboard.PasteboardType] = [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    private var sequence: Int?
    private var urls: [URL] = []
    private var paths = Set<String>()
    private var promised: [NSFilePromiseReceiver] = []
    private var local: [URL: Bool] = [:]
    private var links: [URL: Landing] = [:]
    private var keys: NSEvent.ModifierFlags = []
    private var hasLearned = false

    func files(_ info: NSDraggingInfo) -> [URL] {
        read(info)
        return urls
    }

    func promises(_ info: NSDraggingInfo) -> [NSFilePromiseReceiver] {
        read(info)
        return promised
    }

    private func read(_ info: NSDraggingInfo) {
        guard sequence != info.draggingSequenceNumber else { return }
        sequence = info.draggingSequenceNumber
        (local, links) = ([:], [:])
        let board = info.draggingPasteboard
        urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        paths = Set(urls.map(\.standardizedFileURL.path))
        promised = urls.isEmpty ? board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? [] : []
    }

    /// Whether an item is one of those under way.
    func carries(_ url: URL, _ info: NSDraggingInfo) -> Bool {
        read(info)
        return paths.contains(url.standardizedFileURL.path)
    }

    /// A link to a folder counts as one, like the link to the applications that comes with an app.
    func landing(on entry: FileEntry, _ info: NSDraggingInfo) -> Landing {
        guard !entry.isDirectory else { return .inside(entry.url) }
        guard entry.isLink else { return .beside }
        read(info)
        if let known = links[entry.url] { return known }
        links[entry.url] = .unknown
        let drag = sequence
        // It may lead to a server that does not answer.
        background({ entry.followed }, then: { [weak self] result in
            guard let self, drag == sequence, case .success(let target) = result else { return }
            links[entry.url] = target.isDirectory ? .inside(target.url) : .beside
            hasLearned = true
        })
        return .unknown
    }

    /// Whether the answer may be another one although the pointer rests: a key went down or up, or it is known now where a link leads.
    /// AppKit asks again only when the pointer reaches something else.
    func hasNews(_ keys: NSEvent.ModifierFlags = NSEvent.modifierFlags) -> Bool {
        let keys = keys.intersection([.control, .option, .shift, .command])
        defer { (self.keys, hasLearned) = (keys, false) }
        return keys != self.keys || hasLearned
    }

    /// Empty when `folder` cannot take the files. The Trash only takes moves, and nothing that is already there.
    func operation(_ info: NSDraggingInfo, onto folder: URL, ops: FileOps, keys: NSEvent.ModifierFlags = NSEvent.modifierFlags) -> NSDragOperation {
        let urls = files(info)
        guard !urls.isEmpty else {
            return promised.isEmpty || ops.isInTrash(folder) ? [] : [.copy, .generic, .link].first(where: info.draggingSourceOperationMask.contains) ?? []
        }
        let mask = Self.mask(of: info, keys: keys)
        if ops.isInTrash(folder) {
            return mask.isDisjoint(with: [.move, .generic]) || urls.contains(where: ops.isInTrash) ? [] : .move
        }
        let isLocal = local[folder] ?? urls.allSatisfy { ops.sameVolume($0, folder) }
        local[folder] = isLocal
        let operation = Self.operation(mask, local: isLocal)
        // Letting go where the files already are changes nothing.
        return operation == .move && urls.allSatisfy { $0.deletingLastPathComponent().path == folder.path } ? [] : operation
    }

    /// What is allowed with these keys. AppKit has already told a drag from another app what they mean, but Control is a link there and Shift nothing.
    private static func mask(of info: NSDraggingInfo, keys: NSEvent.ModifierFlags) -> NSDragOperation {
        let mask = info.draggingSourceOperationMask
        guard info.draggingSource == nil else { return Self.mask(mask, keys: keys) }
        guard mask != .link else { return .copy }
        let moving = Self.mask(mask, keys: keys.intersection(.shift))
        return moving.isEmpty ? mask : moving
    }

    /// Control or Option copies, Shift or Command moves.
    static func mask(_ mask: NSDragOperation, keys: NSEvent.ModifierFlags) -> NSDragOperation {
        if !keys.isDisjoint(with: [.control, .option]) { return mask.intersection(.copy) }
        if !keys.isDisjoint(with: [.shift, .command]) { return mask.intersection([.move, .generic]) }
        return mask
    }

    /// Move within a volume, else copy, unless only one of them is allowed.
    static func operation(_ mask: NSDragOperation, local: Bool) -> NSDragOperation {
        let canMove = !mask.isDisjoint(with: [.move, .generic])
        switch (mask.contains(.copy), canMove) {
        case (true, true): return local ? .move : .copy
        case (true, false): return .copy
        case (false, true): return .move
        case (false, false): return []
        }
    }
}

extension BrowserWindowController {
    /// Takes a drop. Files travel; what another app only promised is written by that app first.
    func receive(_ info: NSDraggingInfo, _ drag: DragReader, into folder: URL, move: Bool) {
        let urls = drag.files(info)
        guard urls.isEmpty else { return transfer(urls, to: folder, move: move) }
        collect(drag.promises(info), into: folder)
    }

    /// The other app writes into a hidden folder, so that a name in use is noticed and asked about like in any copy.
    func collect(_ promises: [NSFilePromiseReceiver], into folder: URL) {
        let stage: URL
        do {
            stage = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
        } catch {
            return alert("‘\(focused.session.ops.name(of: folder))’에 받을 자리를 만들지 못했습니다.\n\(error.localizedDescription)")
        }
        let (arrival, queue) = (Arrival(), OperationQueue())
        for promise in promises {
            promise.receivePromisedFiles(atDestination: stage, options: [:], operationQueue: queue) { @Sendable in arrival.add($0, $1) }
        }
        // Some apps say each type once, however many files of it they write. The names are there only now.
        let count = promises.map { max(1, $0.fileTypes.count, $0.fileNames.count) }.reduce(0, +)
        arrival.expect(count)
        let operation = FileOperation("항목 \(count)개 받기 → \(focused.session.ops.name(of: folder))", undo: "받기") { ops, job, questions in
            let (urls, failures) = arrival.wait(for: job)
            let outcomes = ops.transfer(urls, to: folder, move: false, job: job, resolve: questions.resolve)
            loosen(stage)
            try? FileManager.default.removeItem(at: stage)
            return outcomes + failures
        }
        (operation.destination, operation.selectsResults) = (folder, true)
        run(operation)
    }
}

/// Files that another app is still writing.
private final class Arrival: @unchecked Sendable {
    private let changed = NSCondition()
    private var expected = 0
    private var urls: [URL] = []
    private var failures: [Outcome] = []

    /// How many there will be. To be said before anyone waits for them.
    func expect(_ count: Int) { changed.withLock { expected = count } }

    func add(_ url: URL, _ error: Error?) {
        changed.withLock {
            if let error { failures.append(.failed(url, Problem(error))) } else { urls.append(url) }
            changed.broadcast()
        }
    }

    /// Waits for all of them, or until someone cancels. A download can take as long as it likes.
    func wait(for job: FileJob) -> ([URL], [Outcome]) {
        changed.withLock {
            while !job.isCancelled, urls.count + failures.count < expected { changed.wait(until: Date(timeIntervalSinceNow: 0.2)) }
            return (urls.sorted { $0.path < $1.path }, failures)
        }
    }
}

/// What letting go over the sidebar does.
enum SidebarDrop {
    case files([URL], to: URL, move: Bool)
    /// What another app has yet to write.
    case promises(NSDraggingInfo, to: URL)
    case favorites([URL], at: Int)
}

/// Files dropped on a folder go into it. Folders dropped on or between favorites join them, and a dragged favorite changes place.
extension FolderTreeController {
    /// A dragged favorite is not a file, so no list or folder can mistake reordering for moving the folder itself.
    static let favoriteType = NSPasteboard.PasteboardType("study.ihatefinder.favorite")

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard case .folder(let url, _, .favorite, _)? = (item as? TreeNode)?.kind else { return nil }
        let entry = NSPasteboardItem()
        entry.setString(url.path, forType: Self.favoriteType)
        return entry
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        guard let (drop, operation) = plan(info, on: item as? TreeNode, at: index) else { return [] }
        switch drop {
        case .files, .promises: outlineView.setDropItem(item, dropChildIndex: NSOutlineViewDropOnItemIndex)
        case .favorites(_, let place): outlineView.setDropItem(sections.first, dropChildIndex: place)
        }
        return operation
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let (drop, _) = plan(info, on: item as? TreeNode, at: index) else { return false }
        onDrop?(drop)
        return true
    }

    private func plan(_ info: NSDraggingInfo, on node: TreeNode?, at index: Int) -> (SidebarDrop, NSDragOperation)? {
        let dragged = info.draggingPasteboard.pasteboardItems?.compactMap { $0.string(forType: Self.favoriteType) } ?? []
        guard dragged.isEmpty else {
            let folders = dragged.map { URL(fileURLWithPath: $0, isDirectory: true) }
            return favoritePlace(node, index).map { (.favorites(folders, at: $0), .generic) }
        }
        if let folder = node?.url {
            // Between the folders inside it would mean itself. Refused, AppKit offers the one under the pointer.
            guard index == NSOutlineViewDropOnItemIndex else { return nil }
            let operation = drag.operation(info, onto: folder, ops: ops)
            guard !operation.isEmpty else { return nil }
            let files = drag.files(info)
            return (files.isEmpty ? .promises(info, to: folder) : .files(files, to: folder, move: operation == .move), operation)
        }
        let files = drag.files(info)
        guard node === sections.first, let place = favoritePlace(node, index), !files.isEmpty, files.allSatisfy(leadsToFolder),
              let operation = [NSDragOperation.link, .generic, .copy].first(where: info.draggingSourceOperationMask.contains) else { return nil }
        return (.favorites(files, at: place), operation)
    }

    /// The position among the favorites that a drop on the section, between its rows or on one of them means.
    private func favoritePlace(_ node: TreeNode?, _ index: Int) -> Int? {
        guard let section = sections.first else { return nil }
        if node === section { return index == NSOutlineViewDropOnItemIndex ? section.shown.count : index }
        return section.shown.firstIndex { $0 === node }
    }
}
