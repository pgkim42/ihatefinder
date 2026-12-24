import Foundation
import IHateFinderCore

/// Undoing file operations and doing undone ones again.
extension BrowserWindowController {
    var undoTitle: String? { shared.history.last(.undo)?.title }
    var redoTitle: String? { shared.history.last(.redo)?.title }

    @objc func undoFileOperation() { replay(.undo) }
    @objc func redoFileOperation() { replay(.redo) }

    /// Takes the last entry off its stack. What it did goes on the other one, and steps blocked by an occupied
    /// or missing place go back, to try again.
    private func replay(_ direction: History.Direction) {
        let history = shared.history
        guard let entry = shared.entry(direction) else { return }
        let (steps, ops) = (entry.steps, focused.session.ops)
        let operation = FileOperation("\(direction.title): \(entry.title)", undo: nil) { ops, job, questions in
            questions.mayChange(steps.map(\.item), ops) ? ops.undo(steps, job: job) : []
        }
        let id = operation.id
        // Where they go back to is in use as well.
        (operation.items, operation.changesItems, operation.selectsResults) = (steps.map(\.item) + steps.compactMap(\.origin), true, true)
        // Only between disks does it take long enough to wait for its turn.
        operation.isFast = {
            steps.allSatisfy { step in
                switch step {
                case .trash: true
                case let .move(mark, back): ops.sameVolume(mark.url, back.deletingLastPathComponent())
                case .restore: false
                }
            }
        }
        operation.drop = { history.push(entry, direction: direction) }
        operation.finish = { [weak operation] outcomes in
            // The items are locked and stay so.
            guard !outcomes.isEmpty else { return history.push(entry, direction: direction) }
            let (retry, done) = (outcomes.compactMap(\.retry), outcomes.flatMap(\.undo))
            if !retry.isEmpty { history.push(.init(id: id, title: entry.title, steps: retry.reversed()), direction: direction) }
            // Someone who has settled it by hand needs a way to the operations before this one.
            if !retry.isEmpty { operation?.offer = { _ in ("이 \(direction.title) 기록 버리기", { history.drop(id, direction) }) } }
            if !done.isEmpty { history.push(.init(id: id, title: entry.title, steps: done), direction: direction.opposite) }
        }
        if run(operation) { history.drop(entry.id, direction) }
    }
}
