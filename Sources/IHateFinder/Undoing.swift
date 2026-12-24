import Foundation
import IHateFinderCore

/// A file operation that can be undone, with its name in the undo menu.
struct UndoEntry {
    let title: String
    let steps: [UndoStep]
}

/// Undoing file operations.
extension BrowserWindowController {
    var undoTitle: String? { undoStack.last?.title }

    /// Undoes the last file operation. Steps blocked by an occupied or missing place stay on top to try again.
    @objc func undoFileOperation() {
        guard canPerform(#selector(undoFileOperation)), let entry = undoStack.popLast() else { return }
        let operation = FileOperation("실행 취소: \(entry.title)", undo: nil) { ops, job, _ in ops.undo(entry.steps, job: job) }
        (operation.items, operation.changesItems, operation.selectsResults) = (entry.steps.map(\.item), true, true)
        operation.finish = { [weak self] outcomes in
            let retry = outcomes.compactMap(\.retry)
            if !retry.isEmpty { self?.undoStack.append(UndoEntry(title: entry.title, steps: retry.reversed())) }
        }
        if !run(operation) { undoStack.append(entry) }
    }
}
