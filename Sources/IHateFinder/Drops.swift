import AppKit
import IHateFinderCore

/// What one drag carries and may do. AppKit asks on every mouse move, so the answers are kept for the length of the drag.
@MainActor
final class DragReader {
    private var sequence: Int?
    private var urls: [URL] = []
    private var local: [URL: Bool] = [:]

    func files(_ info: NSDraggingInfo) -> [URL] {
        if sequence != info.draggingSequenceNumber {
            sequence = info.draggingSequenceNumber
            local = [:]
            urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        }
        return urls
    }

    /// Empty when `folder` cannot take the files. The Trash only takes moves, and nothing that is already there.
    func operation(_ info: NSDraggingInfo, onto folder: URL, ops: FileOps) -> NSDragOperation {
        let (urls, mask) = (files(info), info.draggingSourceOperationMask)
        guard !urls.isEmpty else { return [] }
        if ops.isInTrash(folder) {
            return mask.isDisjoint(with: [.move, .generic]) || urls.contains(where: ops.isInTrash) ? [] : .move
        }
        let isLocal = local[folder] ?? urls.allSatisfy { ops.sameVolume($0, folder) }
        local[folder] = isLocal
        return Self.operation(mask, local: isLocal)
    }

    /// No modifier: move within a volume, else copy. Option (copy only): copy. Command (generic): move.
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

/// What letting go over the sidebar does.
enum SidebarDrop: Equatable {
    case files([URL], to: URL, move: Bool)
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
        case .files: outlineView.setDropItem(item, dropChildIndex: NSOutlineViewDropOnItemIndex)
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
            let operation = drag.operation(info, onto: folder, ops: ops)
            return operation.isEmpty ? nil : (.files(drag.files(info), to: folder, move: operation == .move), operation)
        }
        let files = drag.files(info)
        guard node === sections.first, let place = favoritePlace(node, index), !files.isEmpty, files.allSatisfy(Self.isFolder),
              let operation = [NSDragOperation.link, .generic, .copy].first(where: info.draggingSourceOperationMask.contains) else { return nil }
        return (.favorites(files, at: place), operation)
    }

    /// The position among the favorites that a drop on the section, between its rows or on one of them means.
    private func favoritePlace(_ node: TreeNode?, _ index: Int) -> Int? {
        guard let section = sections.first else { return nil }
        if node === section { return index == NSOutlineViewDropOnItemIndex ? section.shown.count : index }
        return section.shown.firstIndex { $0 === node }
    }

    private static func isFolder(_ url: URL) -> Bool {
        let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }
}
