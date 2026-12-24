import AppKit
import IHateFinderCore

/// Typing a place to go, with suggestions.
extension FilePaneController {
    func updateCompletions() {
        completionTicket += 1
        let (ticket, text, base, hidden) = (completionTicket, pathField.stringValue, session.url, session.includeHidden)
        setCandidates([])
        guard !text.isEmpty else { return }
        background({ try folderCompletions(text, base: base, includeHidden: hidden) }, then: { [weak self] result in
            guard let self, ticket == completionTicket else { return }
            setCandidates((try? result.get()) ?? [])
        })
    }

    func dismissCompletions() {
        completionTicket += 1
        setCandidates([])
    }

    func setCandidates(_ urls: [URL]) {
        candidates = urls
        completions.reloadData()
        completionScroll.isHidden = urls.isEmpty
        completionHeight.constant = CGFloat(min(5, urls.count)) * 24
        completionHeight.isActive = true
        if !urls.isEmpty {
            view.layoutSubtreeIfNeeded()
            completions.sizeToFit()
        }
    }

    func acceptCompletion() -> Bool {
        let row = max(0, completions.selectedRow)
        guard candidates.indices.contains(row) else { return false }
        pathField.stringValue = candidates[row].path + "/"
        pathField.currentEditor()?.selectedRange = NSRange(location: pathField.stringValue.utf16.count, length: 0)
        dismissCompletions()
        return true
    }

    @objc func commitCompletion() {
        if acceptCompletion() { commitPath() }
    }

    func addressCommand(_ command: Selector) -> Bool {
        switch command {
        case #selector(moveDown(_:)), #selector(moveUp(_:)):
            guard !candidates.isEmpty else { updateCompletions(); return true }
            let row = max(0, min(candidates.count - 1, completions.selectedRow + (command == #selector(moveDown(_:)) ? 1 : -1)))
            completions.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            completions.scrollRowToVisible(row)
        case #selector(insertTab(_:)):
            if !acceptCompletion() { updateCompletions() }
        case #selector(insertNewline(_:)):
            if completions.selectedRow >= 0 { _ = acceptCompletion() }
            commitPath()
        case #selector(cancelOperation(_:)) where !candidates.isEmpty: dismissCompletions()
        case #selector(cancelOperation(_:)):
            pathField.stringValue = session.url.path
            view.window?.makeFirstResponder(list)
        default: return false
        }
        return true
    }

    func addressEnded() {
        DispatchQueue.main.async { [weak self] in
            guard let self, pathField.currentEditor() == nil else { return }
            pathField.isHidden = true
            dismissCompletions()
        }
    }

    @objc func commitPath() {
        let typed = (pathField.stringValue as NSString).expandingTildeInPath
        dismissCompletions()
        navigate(to: typed.hasPrefix("/") ? URL(fileURLWithPath: typed) : session.url.appendingPathComponent(typed))
        view.window?.makeFirstResponder(list)
    }
}

/// A word about what is wrong, right where it is.
@MainActor
final class Hint {
    private let popover = NSPopover()
    private let label = NSTextField(wrappingLabelWithString: "")

    init() {
        let content = NSViewController()
        content.view = NSView()
        label.preferredMaxLayoutWidth = 320
        content.view.pin(label, inset: 10)
        popover.contentViewController = content
        popover.behavior = .transient
        popover.animates = false
    }

    var text: String? { popover.isShown ? label.stringValue : nil }

    func show(_ text: String, at view: NSView) {
        guard view.window != nil else { return }
        NSSound.beep()
        label.stringValue = text
        popover.contentSize = popover.contentViewController?.view.fittingSize ?? popover.contentSize
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
    }

    func close() { popover.close() }
}
