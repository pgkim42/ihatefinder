import AppKit
import IHateFinderCore

/// Going somewhere, and selecting there what it was about.
extension FilePaneController {
    /// Items to select as soon as they are listed.
    struct Reveal {
        var urls: [URL]
        /// What to do with them then.
        var act: (() -> Void)?
        /// Someone asked for them by name, so they are shown even when they are hidden.
        var isAskedFor = false
    }

    func navigate(to url: URL) {
        session.navigate(to: url)
    }

    func goUp() {
        let origin = session.destination
        if session.goUp() { pendingReveal = Reveal(urls: [origin]) }
    }

    func reveal(_ url: URL, then act: (() -> Void)? = nil) {
        pendingReveal = Reveal(urls: [url], act: act)
        applyPendingReveal()
    }

    /// Resolve the finished destinations against the post-operation listing, not the old rows.
    func selectAfterReload(_ urls: [URL]) {
        pendingReveal = Reveal(urls: urls)
    }

    @objc func openPathComponent() {
        if let url = pathControl.clickedPathItem?.url { navigatePathComponent(to: url) }
    }

    /// Going up selects the child that leads back to where the pane was.
    func navigatePathComponent(to url: URL) {
        browser?.focus(self)
        view.window?.makeFirstResponder(list)
        let target = url.standardizedFileURL
        var child = session.url
        guard target != child else { return }
        while child.deletingLastPathComponent() != child, child.deletingLastPathComponent() != target {
            child = child.deletingLastPathComponent()
        }
        navigate(to: target)
        if child.deletingLastPathComponent() == target { pendingReveal = Reveal(urls: [child]) }
    }

    func focusPath(_ text: String? = nil) {
        if text != nil { callOff() }
        if pathField.currentEditor() == nil || text != nil { pathField.stringValue = text ?? session.url.path }
        pathField.isHidden = false
        view.layoutSubtreeIfNeeded()
        takeKeysFromPreview()
        view.window?.makeFirstResponder(pathField)
        if text == nil { pathField.currentEditor()?.selectAll(nil) } else { pathField.currentEditor()?.moveToEndOfLine(nil) }
    }

    /// Shows where a search result is, or what a link leads to.
    func revealOriginal() {
        guard let entry = selection.first else { return }
        guard !isSearching else { return show([entry.url]) }
        let asked = ProcessInfo.processInfo.systemUptime
        lookUp({
            let original = try URL(resolvingAliasFileAt: entry.url, options: [.withoutUI, .withoutMounting])
            return (original.path == entry.url.path ? original.resolvingSymlinksInPath() : original).standardizedFileURL
        }, then: { [weak self] (result: Result<URL, Error>) in
            guard case .success(let original) = result, original.path != entry.url.path else {
                self?.browser?.alert("‘\(entry.name)’의 원본을 찾을 수 없습니다.", since: asked)
                return
            }
            self?.show([original])
        })
    }

    /// Goes to the folder of the items and selects them there.
    func show(_ urls: [URL]) {
        guard let folder = urls.first?.deletingLastPathComponent() else { return }
        navigate(to: folder)
        pendingReveal = Reveal(urls: urls, isAskedFor: true)
    }
}
